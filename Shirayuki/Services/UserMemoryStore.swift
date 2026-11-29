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

nonisolated enum MemoryGenerationOutcome: Equatable, Sendable {
    case committed
    case discarded
    case failed
}

nonisolated enum MemoryTagAddOutcome: Equatable, Sendable {
    case added
    case empty
    case tooLong(maxLength: Int)
    case limitReached(maxCount: Int)
}

/// Owns the "Memory" feature: the LLM-generated portrait plus manual edits.
@MainActor
final class UserMemoryStore: ObservableObject {
    static let shared = UserMemoryStore()

    nonisolated static let maximumTagLength = 24
    nonisolated static let maximumTagsPerGroup = 12
    private static let profileKey = "memory.profile.v1"
    private static let strengthKey = "memory.recommendation.strength.v1"
    private static let autoRefreshKey = "memory.autoRefresh.enabled.v1"
    private static let lastGeneratedKey = "memory.lastGeneratedAt.v1"
    private static let lastAttemptKey = "memory.autoRefresh.lastAttempt.v1"
    static let defaultStrength: Double = 0.7
    static let autoRefreshInterval: TimeInterval = 24 * 60 * 60
    static let autoRefreshRetryInterval: TimeInterval = 60 * 60

    @Published private(set) var profile: StoredMemoryProfile?
    /// Advances whenever the profile changes outside a generation, so an
    /// in-flight generation response cannot overwrite a manual edit, a reset,
    /// or another account's profile.
    @Published private(set) var profileRevision: UInt64 = 0
    @Published private(set) var isGenerating = false
    @Published private(set) var lastErrorCode: String?
    @Published private(set) var lastGeneratedAt: Date?
    private var lastAutoAttemptAt: Date?
    @Published var autoRefreshEnabled: Bool = false {
        didSet {
            guard autoRefreshEnabled != oldValue else { return }
            guard let key = scopedKey(Self.autoRefreshKey) else { return }
            defaults.set(autoRefreshEnabled, forKey: key)
        }
    }

    @Published var recommendationStrength: Double = UserMemoryStore.defaultStrength {
        didSet {
            let clamped = min(max(recommendationStrength, 0), 1)
            if clamped != recommendationStrength {
                recommendationStrength = clamped
                return
            }
            guard recommendationStrength != oldValue else { return }
            guard let key = scopedKey(Self.strengthKey) else { return }
            defaults.set(recommendationStrength, forKey: key)
        }
    }

    private let defaults: UserDefaults
    private let preferences: FeedPreferenceStore
    private var accountID: String?
    private var activeGenerationID: UUID?

    init(
        defaults: UserDefaults = .standard,
        preferences: FeedPreferenceStore? = nil
    ) {
        self.defaults = defaults
        self.preferences = preferences ?? .shared
        reload()
    }

    // MARK: - Account scope

    /// Memory is account-private. Every persisted value is keyed by the
    /// signed-in account id and rebinding reloads that account's portrait, so
    /// the next account can never read the previous account's memory. Signing
    /// out (`nil`) releases the in-memory portrait, which also empties
    /// `promptContext` for the Agent.
    func applyAccountScope(_ accountID: String?) {
        let trimmed = accountID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let next = (trimmed?.isEmpty == false) ? trimmed : nil
        if next == self.accountID {
            if next == nil {
                // Signing out with no account ever bound still has to detach a
                // generation that started in that state, or its late response
                // would be committed and stay readable through `profile`.
                activeGenerationID = nil
                isGenerating = false
                if profile != nil || lastErrorCode != nil || autoRefreshEnabled || recommendationStrength != Self.defaultStrength {
                    reload()
                }
            }
            return
        }
        self.accountID = next
        if next != nil {
            discardLegacyDeviceWideData()
        }
        reload()
    }

    /// Keys written before memory was account-scoped belong to whichever
    /// account used the device last, so they are dropped instead of being
    /// adopted by the next account.
    private func discardLegacyDeviceWideData() {
        for legacyKey in [
            Self.profileKey,
            Self.strengthKey,
            Self.autoRefreshKey,
            Self.lastGeneratedKey,
            Self.lastAttemptKey
        ] {
            defaults.removeObject(forKey: legacyKey)
            defaults.removeObject(forKey: "\(legacyKey).signedOut")
        }
    }

    private func scopedKey(_ baseKey: String) -> String? {
        guard let accountID else { return nil }
        return "\(baseKey).\(accountID)"
    }

    private func reload() {
        // Detach any prior account's in-flight generation so switching accounts
        // never blocks the incoming account from generating its own portrait.
        activeGenerationID = nil
        isGenerating = false
        guard let profileKey = scopedKey(Self.profileKey),
              let strengthKey = scopedKey(Self.strengthKey),
              let autoRefreshKey = scopedKey(Self.autoRefreshKey),
              let lastGeneratedKey = scopedKey(Self.lastGeneratedKey),
              let lastAttemptKey = scopedKey(Self.lastAttemptKey) else {
            profile = nil
            recommendationStrength = Self.defaultStrength
            autoRefreshEnabled = false
            lastGeneratedAt = nil
            lastAutoAttemptAt = nil
            lastErrorCode = nil
            profileRevision &+= 1
            return
        }

        if let data = defaults.data(forKey: profileKey),
           let decoded = try? JSONDecoder().decode(StoredMemoryProfile.self, from: data) {
            profile = decoded
        } else {
            profile = nil
        }
        if defaults.object(forKey: strengthKey) == nil {
            recommendationStrength = Self.defaultStrength
        } else {
            recommendationStrength = min(max(defaults.double(forKey: strengthKey), 0), 1)
        }
        autoRefreshEnabled = defaults.bool(forKey: autoRefreshKey)
        lastGeneratedAt = defaults.object(forKey: lastGeneratedKey) as? Date
        lastAutoAttemptAt = defaults.object(forKey: lastAttemptKey) as? Date
        lastErrorCode = nil
        // A generation started for the previous account must not commit here.
        profileRevision &+= 1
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
        guard accountID != nil, let profile, hasProfile else { return "" }
        let learned = preferences.topTags(limit: 8)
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
        profileRevision &+= 1
    }

    func reset() {
        profile = nil
        lastErrorCode = nil
        if let key = scopedKey(Self.profileKey) {
            defaults.removeObject(forKey: key)
        }
        profileRevision &+= 1
    }

    // MARK: - LLM generation

    /// Sends the behavior digest to the configured model and stores the
    /// resulting portrait. Only the digest is sent — never credentials.
    @discardableResult
    func generate(
        behaviorDigest: String,
        languageName: String,
        llmSettings: LLMSettingsStore,
        transportOverride: (any AgentLLMTransport)? = nil
    ) async -> MemoryGenerationOutcome {
        guard !isGenerating else { return .discarded }
        guard let configuration = llmSettings.configuration,
              let apiKey = llmSettings.readAPIKey(),
              !apiKey.isEmpty else {
            lastErrorCode = "configuration_required"
            return .failed
        }

        let generationID = UUID()
        activeGenerationID = generationID
        isGenerating = true
        lastErrorCode = nil
        defer {
            if activeGenerationID == generationID {
                activeGenerationID = nil
                isGenerating = false
            }
        }
        // Saving or resetting the profile while this request is in flight must
        // win over the response, so remember which revision it was built from.
        let capturedRevision = profileRevision

        let transport: any AgentLLMTransport
        if let transportOverride {
            transport = transportOverride
        } else {
            let transportConfiguration = AgentLLMTransportConfiguration(
                endpoint: configuration.requestURL,
                model: configuration.model,
                apiKey: apiKey
            )
            transport = switch configuration.provider {
            case .openAICompatible:
                OpenAIAgentTransport(configuration: transportConfiguration)
            case .anthropicCompatible:
                AnthropicAgentTransport(configuration: transportConfiguration)
            }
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
            guard activeGenerationID == generationID,
                  capturedRevision == profileRevision else { return .discarded }
            let learnedLikes = preferences.topLikedTags(limit: 8)
            let fallbackLikes = (profile?.likedTags.isEmpty == false ? profile?.likedTags : learnedLikes) ?? []
            guard let text = envelope.text,
                  let decoded = Self.decodeProfile(
                      from: text,
                      model: configuration.model,
                      fallbackLikes: fallbackLikes,
                      fallbackDislikes: profile?.dislikedTags ?? []
                  ) else {
                guard activeGenerationID == generationID,
                      capturedRevision == profileRevision else { return .discarded }
                lastErrorCode = "generation_failed"
                return .failed
            }
            return commitGeneratedProfile(decoded, capturedRevision: capturedRevision)
                ? .committed
                : .discarded
        } catch let error as OpenAITransportError {
            guard activeGenerationID == generationID,
                  capturedRevision == profileRevision else { return .discarded }
            lastErrorCode = error.code == .configurationRequired
                ? "configuration_required"
                : "generation_failed"
            return .failed
        } catch {
            guard activeGenerationID == generationID,
                  capturedRevision == profileRevision else { return .discarded }
            lastErrorCode = "generation_failed"
            return .failed
        }
    }

    /// Commits a generated portrait unless the user saved or reset the profile
    /// while the request was in flight. Returns whether it was committed.
    @discardableResult
    func commitGeneratedProfile(
        _ generated: StoredMemoryProfile,
        capturedRevision: UInt64
    ) -> Bool {
        guard capturedRevision == profileRevision else { return false }
        profile = generated
        persist(generated)
        lastGeneratedAt = Date()
        if let lastGeneratedAt, let key = scopedKey(Self.lastGeneratedKey) {
            defaults.set(lastGeneratedAt, forKey: key)
        }
        lastErrorCode = nil
        profileRevision &+= 1
        return true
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
        guard preferences.hasSignals else { return }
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
        if let key = scopedKey(Self.lastAttemptKey) {
            defaults.set(now, forKey: key)
        }
        _ = await generate(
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

    nonisolated static func addDraftTag(
        _ draft: inout String,
        to targetList: inout [String],
        removingFrom oppositeList: inout [String]
    ) -> MemoryTagAddOutcome {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .empty }
        guard trimmed.count <= maximumTagLength else {
            return .tooLong(maxLength: maximumTagLength)
        }
        let key = FeedMemoryBias.normalize(trimmed)
        guard !key.isEmpty else { return .empty }

        let alreadyInTarget = targetList.contains { FeedMemoryBias.normalize($0) == key }
        if !alreadyInTarget {
            var distinctTargetKeys: Set<String> = []
            for existing in targetList {
                let normalized = FeedMemoryBias.normalize(existing)
                if !normalized.isEmpty {
                    distinctTargetKeys.insert(normalized)
                }
            }
            if distinctTargetKeys.count >= maximumTagsPerGroup {
                return .limitReached(maxCount: maximumTagsPerGroup)
            }
        }

        oppositeList.removeAll { FeedMemoryBias.normalize($0) == key }
        if !alreadyInTarget {
            targetList.append(trimmed)
        }
        draft = ""
        return .added
    }

    nonisolated static func sanitizedTags(_ tags: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for tag in tags {
            let trimmed = tag.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.count <= maximumTagLength else { continue }
            let key = FeedMemoryBias.normalize(trimmed)
            guard !key.isEmpty, !seen.contains(key) else { continue }
            seen.insert(key)
            result.append(trimmed)
            if result.count >= maximumTagsPerGroup { break }
        }
        return result
    }

    private func persist(_ profile: StoredMemoryProfile) {
        guard let key = scopedKey(Self.profileKey),
              let data = try? JSONEncoder().encode(profile) else { return }
        defaults.set(data, forKey: key)
    }
}