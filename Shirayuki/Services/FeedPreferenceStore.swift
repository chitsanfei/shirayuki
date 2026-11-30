import Foundation
import Combine

/// The bias supplied by the LLM-authored memory profile.
nonisolated struct FeedMemoryBias: Equatable, Sendable {
    var likedTags: Set<String> = []
    var dislikedTags: Set<String> = []
    var strength: Double = 0

    static let none = FeedMemoryBias()

    static func normalize(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    func containsLiked(_ tag: String) -> Bool {
        likedTags.contains(Self.normalize(tag))
    }

    func containsDisliked(_ tag: String) -> Bool {
        dislikedTags.contains(Self.normalize(tag))
    }
}

/// One recent, human-readable reinforcement event used by the memory prompt.
nonisolated struct FeedSignalRecord: Codable, Equatable, Sendable, Identifiable {
    let comicID: String
    let title: String
    let tags: [String]
    let action: String
    let timestamp: Date

    var id: String {
        "\(comicID)|\(action)|\(timestamp.timeIntervalSince1970)"
    }
}

nonisolated enum FeedSignalAction: String, Codable, CaseIterable, Sendable {
    case impression
    case skip
    case open
    case favorite
    case unfavorite
    case like
    case read
    case searchOpen
}

/// Learns on-device taste signals from the discovery feed.
///
/// This is the reinforcement-learning half of the memory system: interactions
/// add or remove weight from tags, weights decay over time, and ranking blends
/// those learned weights with the LLM-authored profile and popularity. No
/// signal ever leaves the device unless the user explicitly asks the LLM to
/// summarize them into a profile.
@MainActor
final class FeedPreferenceStore: ObservableObject {
    static let shared = FeedPreferenceStore()

    private static let weightsKey = "feed.tag.affinity.v2"
    private static let favoritesKey = "feed.favorited.ids.v1"
    private static let personalizationKey = "feed.personalization.enabled"
    private static let countersKey = "feed.signal.counters.v2"
    private static let recentsKey = "feed.signal.recents.v2"
    private static let decayKey = "feed.affinity.lastDecay.v2"
    private static let maximumWeight: Double = 40
    private static let maximumRecents = 60

    @Published private(set) var favoritedComicIDs: Set<String> = []
    @Published private(set) var tagWeights: [String: Double] = [:]
    @Published private(set) var signalCounts: [String: Int] = [:]
    @Published private(set) var recentSignals: [FeedSignalRecord] = []
    @Published var isPersonalizationEnabled: Bool = true {
        didSet {
            guard isPersonalizationEnabled != oldValue else { return }
            guard let key = scopedKey(Self.personalizationKey) else { return }
            defaults.set(isPersonalizationEnabled, forKey: key)
        }
    }

    private let defaults: UserDefaults
    private var accountID: String?
    private var locallyUnfavoritedComicIDs: Set<String> = []

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        reload()
    }

    // MARK: - Account scope

    /// Reading signals are account-private. Rebinding reloads the signed-in
    /// account's learned weights and favourites, and signing out (`nil`)
    /// releases them so the next account starts from its own history.
    func applyAccountScope(_ accountID: String?) {
        let trimmed = accountID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let next = (trimmed?.isEmpty == false) ? trimmed : nil
        if next == self.accountID {
            if next == nil && (hasSignals || !signalCounts.isEmpty || !recentSignals.isEmpty || !isPersonalizationEnabled) {
                reload()
            }
            return
        }
        self.accountID = next
        if next != nil {
            discardLegacyDeviceWideData()
        }
        reload()
    }

    /// Device-wide keys written before signals were account-scoped belong to
    /// whichever account used the device last, so they are dropped.
    private func discardLegacyDeviceWideData() {
        for legacyKey in [
            Self.weightsKey,
            Self.favoritesKey,
            Self.personalizationKey,
            Self.countersKey,
            Self.recentsKey,
            Self.decayKey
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
        locallyUnfavoritedComicIDs.removeAll()
        guard let weightsKey = scopedKey(Self.weightsKey),
              let favoritesKey = scopedKey(Self.favoritesKey),
              let countersKey = scopedKey(Self.countersKey),
              let recentsKey = scopedKey(Self.recentsKey),
              let personalizationKey = scopedKey(Self.personalizationKey) else {
            tagWeights = [:]
            favoritedComicIDs = []
            signalCounts = [:]
            recentSignals = []
            isPersonalizationEnabled = true
            return
        }

        if let data = defaults.data(forKey: weightsKey),
           let decoded = try? JSONDecoder().decode([String: Double].self, from: data) {
            tagWeights = decoded
        } else {
            tagWeights = [:]
        }
        if let ids = defaults.stringArray(forKey: favoritesKey) {
            favoritedComicIDs = Set(ids)
        } else {
            favoritedComicIDs = []
        }
        let rawCounts = defaults.dictionary(forKey: countersKey) ?? [:]
        signalCounts = rawCounts.compactMapValues { ($0 as? NSNumber)?.intValue }
        if let data = defaults.data(forKey: recentsKey),
           let decoded = try? JSONDecoder().decode([FeedSignalRecord].self, from: data) {
            recentSignals = decoded
        } else {
            recentSignals = []
        }
        if defaults.object(forKey: personalizationKey) == nil {
            isPersonalizationEnabled = true
        } else {
            isPersonalizationEnabled = defaults.bool(forKey: personalizationKey)
        }
        applyTimeDecay()
    }

    // MARK: - Queries

    var hasSignals: Bool {
        !tagWeights.isEmpty || !favoritedComicIDs.isEmpty
    }

    func isFavorited(_ comicID: String) -> Bool {
        favoritedComicIDs.contains(comicID)
    }

    func interactionCount(_ action: FeedSignalAction) -> Int {
        signalCounts[action.rawValue] ?? 0
    }

    var totalInteractionCount: Int {
        FeedSignalAction.allCases.reduce(0) { $0 + interactionCount($1) }
    }

    /// Highest-affinity tags, used by the memory UI and the LLM summary.
    func topTags(limit: Int = 12) -> [(tag: String, weight: Double)] {
        tagWeights
            .sorted { lhs, rhs in
                if abs(lhs.value - rhs.value) > 0.000_001 {
                    return lhs.value > rhs.value
                }
                return lhs.key < rhs.key
            }
            .prefix(limit)
            .map { (tag: $0.key, weight: $0.value) }
    }

    func topLikedTags(limit: Int = 12) -> [String] {
        topTags(limit: limit).map(\.tag)
    }

    // MARK: - Reinforcement signals

    func record(_ action: FeedSignalAction, comic: ComicSummary) {
        switch action {
        case .impression:
            record(tags: comic.tags + comic.categories, weight: 0.12)
        case .skip:
            record(tags: comic.tags + comic.categories, weight: -0.10)
        case .open:
            record(tags: comic.tags + comic.categories, weight: 1.4)
        case .favorite:
            locallyUnfavoritedComicIDs.remove(comic.id)
            favoritedComicIDs.insert(comic.id)
            persistFavorites()
            record(tags: comic.tags + comic.categories, weight: 3)
        case .unfavorite:
            locallyUnfavoritedComicIDs.insert(comic.id)
            favoritedComicIDs.remove(comic.id)
            persistFavorites()
            record(tags: comic.tags + comic.categories, weight: -1)
        case .like:
            record(tags: comic.tags + comic.categories, weight: 2)
        case .read:
            record(tags: comic.tags + comic.categories, weight: 2.2)
        case .searchOpen:
            record(tags: comic.tags + comic.categories, weight: 1.8)
        }
        incrementCounter(action)
        appendRecent(action, comic: comic)
    }

    /// Records tag-level feedback when only a detail snapshot is available.
    func recordTags(_ tags: [String], weight: Double) {
        record(tags: tags, weight: weight)
    }

    /// Records a typed signal without a feed card (detail, reader, search) and
    /// optionally counts it for the Memory stats.
    func recordTagSignal(
        _ action: FeedSignalAction,
        tags: [String],
        weight: Double,
        count: Bool = true
    ) {
        record(tags: tags, weight: weight)
        if count {
            incrementCounter(action)
        }
    }

    /// Mirrors a favorite mutation made outside the feed (for example the
    /// detail screen) without needing a full `ComicSummary`.
    func markFavorite(comicID: String, tags: [String]) {
        locallyUnfavoritedComicIDs.remove(comicID)
        favoritedComicIDs.insert(comicID)
        persistFavorites()
        record(tags: tags, weight: 3)
        incrementCounter(.favorite)
    }

    func markUnfavorite(comicID: String, tags: [String]) {
        locallyUnfavoritedComicIDs.insert(comicID)
        favoritedComicIDs.remove(comicID)
        persistFavorites()
        record(tags: tags, weight: -1)
    }

    /// Aligns the local favourite set with the server for one comic. The set is
    /// only seeded from the first page of `users/favourite` and never pruned, so
    /// it must not be trusted for the toggle direction until it is reconciled.
    func reconcileFavorite(comicID: String, isFavorited: Bool) {
        if isFavorited {
            locallyUnfavoritedComicIDs.remove(comicID)
            favoritedComicIDs.insert(comicID)
        } else {
            locallyUnfavoritedComicIDs.insert(comicID)
            favoritedComicIDs.remove(comicID)
        }
        persistFavorites()
    }

    /// Seeds affinity from the account's existing favorites without flooding
    /// the weights when the app is launched repeatedly or reviving items the
    /// user explicitly unfavorited before the seed finished.
    func seed(from favorites: [ComicSummary]) {
        let eligible = favorites.filter {
            !favoritedComicIDs.contains($0.id) && !locallyUnfavoritedComicIDs.contains($0.id)
        }
        guard !eligible.isEmpty else { return }
        for comic in eligible {
            // A favorites page can list the same comic twice; only the first
            // insert may record affinity, otherwise its tags get doubled weight.
            guard favoritedComicIDs.insert(comic.id).inserted else { continue }
            record(tags: comic.tags + comic.categories, weight: 2)
        }
        persistFavorites()
    }

    // MARK: - Ranking

    func score(for comic: ComicSummary, memory: FeedMemoryBias) -> Double {
        var taste = 0.0
        for tag in comic.tags + comic.categories {
            let key = FeedMemoryBias.normalize(tag)
            taste += tagWeights[key] ?? 0
            if memory.likedTags.contains(key) {
                taste += 3
            }
            if memory.dislikedTags.contains(key) {
                taste -= 5
            }
        }
        taste = min(max(taste, -8), 10)
        let popularity = log10(Double(max(comic.likesCount, 0)) + 1) * 0.8
            + log10(Double(max(comic.totalViews, 0)) + 1) * 0.2
        let strength = min(max(memory.strength, 0), 1)
        return taste * strength + popularity * (1 - strength)
    }

    /// Stable personalization: equal scores keep the server-provided order.
    func ranked(_ comics: [ComicSummary], memory: FeedMemoryBias = .none) -> [ComicSummary] {
        guard isPersonalizationEnabled, memory.strength > 0.01 else { return comics }
        return comics.enumerated()
            .sorted { lhs, rhs in
                let left = score(for: lhs.element, memory: memory)
                let right = score(for: rhs.element, memory: memory)
                if abs(left - right) > 0.000_001 {
                    return left > right
                }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }

    /// A compact, user-readable behavior summary handed to the LLM.
    func behaviorDigest(languageName: String) -> String {
        let top = topTags(limit: 18)
            .map { "\($0.tag)=\(String(format: "%.1f", $0.weight))" }
            .joined(separator: ", ")
        let counts = FeedSignalAction.allCases
            .map { "\($0.rawValue)=\(interactionCount($0))" }
            .joined(separator: ", ")
        let recent = recentSignals
            .suffix(18)
            .map { "- \($0.action): \($0.title) [\($0.tags.prefix(6).joined(separator: ", "))]" }
            .joined(separator: "\n")
        return """
        Language: \(languageName)
        Interaction counts: \(counts)
        Learned tag weights: \(top.isEmpty ? "none" : top)
        Favorited comics: \(favoritedComicIDs.count)
        Recent events:
        \(recent.isEmpty ? "none" : recent)
        """
    }

    /// Clears the learned behavior while keeping the user's saved comics.
    func resetLearnedSignals() {
        tagWeights = [:]
        signalCounts = [:]
        recentSignals = []
        if let key = scopedKey(Self.weightsKey) { defaults.removeObject(forKey: key) }
        if let key = scopedKey(Self.countersKey) { defaults.removeObject(forKey: key) }
        if let key = scopedKey(Self.recentsKey) { defaults.removeObject(forKey: key) }
        if let key = scopedKey(Self.decayKey) {
            defaults.set(Date().timeIntervalSince1970, forKey: key)
        }
    }

    func resetAll() {
        resetLearnedSignals()
        favoritedComicIDs = []
        locallyUnfavoritedComicIDs.removeAll()
        if let key = scopedKey(Self.favoritesKey) {
            defaults.removeObject(forKey: key)
        }
    }

    // MARK: - Persistence

    private func record(tags: [String], weight: Double) {
        guard abs(weight) > 0.000_001, !tags.isEmpty else { return }
        for tag in tags {
            let key = FeedMemoryBias.normalize(tag)
            guard !key.isEmpty else { continue }
            let next = (tagWeights[key] ?? 0) + weight
            if next < 0.05 {
                tagWeights.removeValue(forKey: key)
            } else {
                tagWeights[key] = min(Self.maximumWeight, next)
            }
        }
        persistWeights()
    }

    private func incrementCounter(_ action: FeedSignalAction) {
        signalCounts[action.rawValue, default: 0] += 1
        guard let key = scopedKey(Self.countersKey) else { return }
        defaults.set(signalCounts, forKey: key)
    }

    private func appendRecent(_ action: FeedSignalAction, comic: ComicSummary) {
        let record = FeedSignalRecord(
            comicID: comic.id,
            title: comic.title,
            tags: Array((comic.tags + comic.categories).prefix(8)),
            action: action.rawValue,
            timestamp: Date()
        )
        recentSignals.append(record)
        if recentSignals.count > Self.maximumRecents {
            recentSignals.removeFirst(recentSignals.count - Self.maximumRecents)
        }
        guard let key = scopedKey(Self.recentsKey) else { return }
        if let data = try? JSONEncoder().encode(recentSignals) {
            defaults.set(data, forKey: key)
        }
    }

    private func persistWeights() {
        guard let key = scopedKey(Self.weightsKey) else { return }
        guard let data = try? JSONEncoder().encode(tagWeights) else { return }
        defaults.set(data, forKey: key)
    }

    private func persistFavorites() {
        guard let key = scopedKey(Self.favoritesKey) else { return }
        defaults.set(Array(favoritedComicIDs), forKey: key)
    }

    /// Taste drifts. Weights fade with a 45-day half-life so old habits do not
    /// permanently lock the feed.
    private func applyTimeDecay() {
        guard let decayKey = scopedKey(Self.decayKey) else { return }
        let now = Date()
        let last = defaults.object(forKey: decayKey) as? Date ?? now
        let days = now.timeIntervalSince(last) / 86_400
        guard days > 0.5, !tagWeights.isEmpty else {
            if defaults.object(forKey: decayKey) == nil {
                defaults.set(now, forKey: decayKey)
            }
            return
        }
        let factor = pow(0.5, days / 45.0)
        var decayed: [String: Double] = [:]
        for (key, value) in tagWeights {
            let next = value * factor
            if next >= 0.05 {
                decayed[key] = next
            }
        }
        tagWeights = decayed
        persistWeights()
        defaults.set(now, forKey: decayKey)
    }
}