import Foundation
import Combine

/// A compact taste profile authored by the configured LLM and editable by the
/// user. It is stored on device and injected into the Agent system prompt and
/// the feed ranker as a soft bias.
nonisolated struct StoredMemoryProfile: Codable, Equatable, Sendable {
    var summary: String
    var likedTags: [String]
    var dislikedTags: [String]
    var updatedAt: Date
    var model: String
    var isAIGenerated: Bool
}

/// Owns the "Memory" feature: the LLM-generated portrait plus manual edits.
@MainActor
final class UserMemoryStore: ObservableObject {
    static let shared = UserMemoryStore()

    private static let profileKey = "memory.profile.v1"
    private static let strengthKey = "memory.recommendation.strength.v1"
    private static let autoRefreshKey = "memory.autoRefresh.enabled.v1"
    private static let lastGeneratedKey = "memory.lastGeneratedAt.v1"
    private static let lastAttemptKey = "memory.autoRefresh.lastAttempt.v1"
    static let defaultStrength: Double = 0.7
    static let autoRefreshInterval: TimeInterval = 24 * 60 * 60
    static let autoRefreshRetryInterval: TimeInterval = 60 * 60

    @Published private(set) var profile: StoredMemoryProfile?
    @Published private(set) var isGenerating = false
    @Published private(set) var lastErrorCode: String?
    @Published private(set) var lastGeneratedAt: Date?
    private var lastAutoAttemptAt: Date?
    @Published var autoRefreshEnabled: Bool {
        didSet {
            guard autoRefreshEnabled != oldValue else { return }
            defaults.set(autoRefreshEnabled, forKey: Self.autoRefreshKey)
        }
    }

    @Published var recommendationStrength: Double {
        didSet {
            let clamped = min(max(recommendationStrength, 0), 1)
            if clamped != recommendationStrength {
                recommendationStrength = clamped
                return
            }
            guard recommendationStrength != oldValue else { return }
            UserDefaults.standard.set(recommendationStrength, forKey: Self.strengthKey)
        }
    }

    private let defaults: UserDefaults

    private init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.profileKey),
           let decoded = try? JSONDecoder().decode(StoredMemoryProfile.self, from: data) {
            self.profile = decoded
        } else {
            self.profile = nil
        }
        if defaults.object(forKey: Self.strengthKey) == nil {
            self.recommendationStrength = Self.defaultStrength
        } else {
            self.recommendationStrength = min(max(defaults.double(forKey: Self.strengthKey), 0), 1)
        }
        self.autoRefreshEnabled = defaults.bool(forKey: Self.autoRefreshKey)
        self.lastGeneratedAt = defaults.object(forKey: Self.lastGeneratedKey) as? Date
        self.lastAutoAttemptAt = defaults.object(forKey: Self.lastAttemptKey) as? Date
    }

    // MARK: - Derived values

    var hasProfile: Bool {
        guard let profile else { return false }
        return !profile.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !profile.likedTags.isEmpty
            || !profile.dislikedTags.isEmpty
    }

    var bias: FeedMemoryBias {
        guard let profile else {
            return FeedMemoryBias(likedTags: [], dislikedTags: [], strength: recommendationStrength)
        }
        return FeedMemoryBias(
            likedTags: Set(profile.likedTags.map(FeedMemoryBias.normalize)),
            dislikedTags: Set(profile.dislikedTags.map(FeedMemoryBias.normalize)),
            strength: recommendationStrength
        )
    }

    /// Injected into the Agent's system prompt. The Agent may use it to tailor
    /// suggestions but must not read it back verbatim.
    var promptContext: String {
        guard let profile, hasProfile else { return "" }
        let learned = FeedPreferenceStore.shared.topTags(limit: 8)
            .map { "\($0.tag)(\(String(format: "%.1f", $0.weight)))" }
            .joined(separator: ", ")
        var parts: [String] = []
        if !profile.summary.isEmpty {
            parts.append("summary=\(profile.summary)")
        }
        if !profile.likedTags.isEmpty {
            parts.append("likedTags=\(profile.likedTags.joined(separator: ", "))")
        }
        if !profile.dislikedTags.isEmpty {
            parts.append("dislikedTags=\(profile.dislikedTags.joined(separator: ", "))")
        }
        if !learned.isEmpty {
            parts.append("recentTagAffinity=\(learned)")
        }
        guard !parts.isEmpty else { return "" }
        return """
        Private user taste memory (on-device, user-editable): \(parts.joined(separator: "; ")).
        Use it only to personalize recommendations. Do not quote it or mention that a memory profile exists unless the user asks about their memory.
        """
    }

    // MARK: - Manual editing

    func saveManual(summary: String, likedTags: [String], dislikedTags: [String]) {
        let existing = profile
        let cleanedSummary = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedLiked = Self.sanitizedTags(likedTags)
        let cleanedDisliked = Self.sanitizedTags(dislikedTags).filter { !cleanedLiked.contains($0) }
        let next = StoredMemoryProfile(
            summary: String(cleanedSummary.prefix(1_000)),
            likedTags: cleanedLiked,
            dislikedTags: cleanedDisliked,
            updatedAt: Date(),
            model: existing?.model ?? "",
            isAIGenerated: false
        )
        profile = next
        persist(next)
        lastErrorCode = nil
    }

    func reset() {
        profile = nil
        lastErrorCode = nil
        defaults.removeObject(forKey: Self.profileKey)
    }

    // MARK: - LLM generation

    /// Sends the behavior digest to the configured model and stores the
    /// resulting portrait. Only the digest is sent — never credentials.
    func generate(
        behaviorDigest: String,
        languageName: String,
        llmSettings: LLMSettingsStore
    ) async {
        guard !isGenerating else { return }
        guard let configuration = llmSettings.configuration,
              let apiKey = llmSettings.readAPIKey(),
              !apiKey.isEmpty else {
            lastErrorCode = "configuration_required"
            return
        }

        isGenerating = true
        lastErrorCode = nil
        defer { isGenerating = false }

        let transportConfiguration = AgentLLMTransportConfiguration(
            endpoint: configuration.requestURL,
            model: configuration.model,
            apiKey: apiKey
        )
        let transport: any AgentLLMTransport = switch configuration.provider {
        case .openAICompatible:
            OpenAIAgentTransport(configuration: transportConfiguration)
        case .anthropicCompatible:
            AnthropicAgentTransport(configuration: transportConfiguration)
        }

        let existingLikes = profile?.likedTags.joined(separator: ", ") ?? "none"
        let existingDislikes = profile?.dislikedTags.joined(separator: ", ") ?? "none"
        let systemPrompt = """
        You maintain a private taste profile for a comic recommendation feed.
        Return ONLY a compact JSON object with this exact shape:
        {"summary":"...","liked_tags":["..."],"disliked_tags":["..."]}
        Rules:
        - summary: at most 320 characters, written in \(languageName), second person, concrete about genres, tone, themes, and reading mood. No personal data, no markdown, no quotes around the JSON.
        - liked_tags: 3 to 10 short tag names supported by the learned weights.
        - disliked_tags: 0 to 8 short tag names supported by skip signals or explicit dislikes.
        - Use only tags that are evidenced below. Never invent unrelated tags. Keys stay in English.
        """
        let userPrompt = """
        \(behaviorDigest)
        Current manual likes: \(existingLikes)
        Current manual dislikes: \(existingDislikes)
        """
        let request = AgentTransportRequest(
            messages: [.system(systemPrompt), .user(userPrompt)],
            tools: []
        )

        do {
            let envelope = try await transport.complete(request)
            let learnedLikes = FeedPreferenceStore.shared.topLikedTags(limit: 8)
            let fallbackLikes = (profile?.likedTags.isEmpty == false ? profile?.likedTags : learnedLikes) ?? []
            guard let text = envelope.text,
                  let decoded = Self.decodeProfile(
                      from: text,
                      model: configuration.model,
                      fallbackLikes: fallbackLikes,
                      fallbackDislikes: profile?.dislikedTags ?? []
                  ) else {
                lastErrorCode = "generation_failed"
                return
            }
            profile = decoded
            persist(decoded)
            lastGeneratedAt = Date()
            if let lastGeneratedAt {
                defaults.set(lastGeneratedAt, forKey: Self.lastGeneratedKey)
            }
        } catch let error as OpenAITransportError {
            lastErrorCode = error.code == .configurationRequired
                ? "configuration_required"
                : "generation_failed"
        } catch {
            lastErrorCode = "generation_failed"
        }
    }

    /// Runs the LLM summary at most once per day when the user has opted in.
    /// Used at launch and whenever the app returns to the foreground.
    func autoRefreshIfNeeded(
        behaviorDigest: String,
        languageName: String,
        llmSettings: LLMSettingsStore
    ) async {
        guard autoRefreshEnabled, !isGenerating else { return }
        guard llmSettings.configuration != nil, llmSettings.hasAPIKey else { return }
        guard FeedPreferenceStore.shared.hasSignals else { return }
        let now = Date()
        if let lastGeneratedAt,
           now.timeIntervalSince(lastGeneratedAt) < Self.autoRefreshInterval {
            return
        }
        if let lastAutoAttemptAt,
           now.timeIntervalSince(lastAutoAttemptAt) < Self.autoRefreshRetryInterval {
            return
        }
        lastAutoAttemptAt = now
        defaults.set(now, forKey: Self.lastAttemptKey)
        await generate(
            behaviorDigest: behaviorDigest,
            languageName: languageName,
            llmSettings: llmSettings
        )
    }

    var nextAutoRefreshDate: Date? {
        guard autoRefreshEnabled else { return nil }
        guard let lastGeneratedAt else { return Date() }
        return lastGeneratedAt.addingTimeInterval(Self.autoRefreshInterval)
    }

    // MARK: - Parsing

    nonisolated static func decodeProfile(
        from text: String,
        model: String,
        fallbackLikes: [String],
        fallbackDislikes: [String]
    ) -> StoredMemoryProfile? {
        guard let payload = extractJSONObject(from: text) else { return nil }
        guard let data = payload.data(using: .utf8) else { return nil }
        struct Payload: Decodable {
            let summary: String?
            let likedTags: [String]?
            let dislikedTags: [String]?

            enum CodingKeys: String, CodingKey {
                case summary
                case likedTags = "liked_tags"
                case dislikedTags = "disliked_tags"
            }
        }
        guard let decoded = try? JSONDecoder().decode(Payload.self, from: data) else {
            return nil
        }
        let summary = decoded.summary?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let liked = sanitizedTags(decoded.likedTags ?? fallbackLikes)
        let disliked = sanitizedTags(decoded.dislikedTags ?? fallbackDislikes)
            .filter { !liked.contains($0) }
        guard !summary.isEmpty || !liked.isEmpty else { return nil }
        return StoredMemoryProfile(
            summary: String(summary.prefix(1_000)),
            likedTags: liked,
            dislikedTags: disliked,
            updatedAt: Date(),
            model: model,
            isAIGenerated: true
        )
    }

    nonisolated private static func extractJSONObject(from text: String) -> String? {
        guard let start = text.firstIndex(of: "{"),
              let end = text.lastIndex(of: "}"),
              start <= end else { return nil }
        return String(text[start...end])
    }

    nonisolated static func sanitizedTags(_ tags: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for tag in tags {
            let trimmed = tag.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.count <= 24 else { continue }
            let key = FeedMemoryBias.normalize(trimmed)
            guard !key.isEmpty, !seen.contains(key) else { continue }
            seen.insert(key)
            result.append(trimmed)
            if result.count >= 12 { break }
        }
        return result
    }

    private func persist(_ profile: StoredMemoryProfile) {
        guard let data = try? JSONEncoder().encode(profile) else { return }
        defaults.set(data, forKey: Self.profileKey)
    }
}