import Foundation
import Combine

/// Loads home discovery, ranking, and category content.
@MainActor
final class HomeViewModel: ObservableViewModel {
    @Published var comics: [ComicSummary] = []
    @Published var isLoading = false
    @Published var errorMessage: String?
    @Published var currentPage = 1
    @Published var totalPages = 1
    @Published var selectedMode: HomeDisplayMode = .recommended
    @Published private(set) var lastLoadedPageIDs: [String] = []
    @Published private(set) var lastEvaluatedBlockedRevision: UInt64 = 0

    private var seenComicIDs: Set<String> = []
    private var didSeedPreferences = false
    private var loadToken = UUID()
    private var lastRecommendedTag: String?
    private let maximumRecommendedBatches = 24

    var navigationTitle: String {
        selectedMode.displayName
    }

    func loadHome() async {
        await loadComics(reset: true)
    }

    func refresh() async {
        await loadComics(reset: true)
    }

    func loadComics(reset: Bool = false) async {
        let token = UUID()
        loadToken = token
        let mode = selectedMode

        if reset {
            currentPage = 1
            comics = []
            seenComicIDs = []
        }

        isLoading = true
        errorMessage = nil
        defer {
            if loadToken == token {
                isLoading = false
            }
        }
        seedPreferencesIfNeeded()

        do {
            var incoming: [ComicSummary] = []
            var resolvedPage = currentPage
            var resolvedPages = totalPages
            switch mode {
            case .recommended:
                let batch = await loadRecommendedBatch(reset: reset)
                incoming = batch.docs
                resolvedPage = batch.page
                resolvedPages = batch.pages
            case .latest:
                let pool = try await loadLatestPages(
                    startingAt: currentPage,
                    count: 1
                )
                incoming = pool.docs
                resolvedPage = pool.page
                resolvedPages = pool.pages
            case .daily:
                let result = try await PicaAPIService.shared.fetchComicRank(type: .daily)
                incoming = result.docs
                resolvedPage = result.page
                resolvedPages = result.pages
            case .weekly:
                let result = try await PicaAPIService.shared.fetchComicRank(type: .weekly)
                incoming = result.docs
                resolvedPage = result.page
                resolvedPages = result.pages
            case .monthly:
                let result = try await PicaAPIService.shared.fetchComicRank(type: .monthly)
                incoming = result.docs
                resolvedPage = result.page
                resolvedPages = result.pages
            }

            guard loadToken == token else { return }
            currentPage = resolvedPage
            totalPages = resolvedPages
            let fresh = incoming.filter { seenComicIDs.insert($0.id).inserted }
            if reset {
                comics = fresh
            } else {
                comics.append(contentsOf: fresh)
            }
            lastLoadedPageIDs = fresh.map(\.id)
        } catch {
            guard loadToken == token else { return }
            handleError(error)
        }
    }

    /// Loads consecutive latest pages. The recommended feed uses a small pool
    /// so the random lead has a latest stream behind it.
    private func loadLatestPages(startingAt startPage: Int, count: Int) async throws
        -> (docs: [ComicSummary], page: Int, pages: Int) {
        var collected: [ComicSummary] = []
        var lastPage = startPage
        var lastTotalPages = totalPages
        var didLoadAnyPage = false

        for offset in 0..<max(count, 1) {
            let targetPage = startPage + offset
            do {
                let result = try await PicaAPIService.shared.fetchComics(
                    payload: makePayload(page: targetPage)
                )
                didLoadAnyPage = true
                collected.append(contentsOf: result.docs)
                lastPage = result.page
                lastTotalPages = result.pages
                if result.page >= result.pages {
                    break
                }
            } catch {
                // Only the first page is mandatory; extra pool pages are best effort.
                if !didLoadAnyPage {
                    throw error
                }
                break
            }
        }

        return (collected, lastPage, lastTotalPages)
    }

    /// Recommended comics come from the user's liked tags, never from the
    /// latest stream. A random tag is sampled per batch and the results are
    /// shuffled, so neither the first card nor the rest follows upload time.
    private func loadRecommendedBatch(reset: Bool) async
        -> (docs: [ComicSummary], page: Int, pages: Int) {
        var selectedTags: [String] = []
        let tagCount = reset ? 3 : 1
        for _ in 0..<tagCount {
            if let tag = randomRecommendedTag(avoiding: selectedTags.last ?? lastRecommendedTag) {
                selectedTags.append(tag)
            }
        }

        var collected: [ComicSummary] = []
        for tag in selectedTags {
            let payload = ComicsPayload(
                page: 1,
                c: nil,
                s: .ld,
                t: tag,
                a: nil,
                ct: nil,
                ca: nil
            )
            if let result = try? await PicaAPIService.shared.fetchComics(payload: payload) {
                collected.append(contentsOf: result.docs)
            }
        }

        if !selectedTags.isEmpty {
            lastRecommendedTag = selectedTags.last
        }

        if collected.isEmpty {
            return await randomRankBatch()
        }

        var seen = Set<String>()
        let unique = collected.filter { seen.insert($0.id).inserted }
        let nextPage = min(max(currentPage, 1) + 1, maximumRecommendedBatches)
        return (unique.shuffled(), max(currentPage, 1), nextPage)
    }

    private func randomRecommendedTag(avoiding: String?) -> String? {
        let tags = recommendationTags()
        guard !tags.isEmpty else { return nil }
        let avoided = avoiding.map(FeedMemoryBias.normalize)
        let fresh = tags.filter { FeedMemoryBias.normalize($0) != avoided }
        return (fresh.isEmpty ? tags : fresh).randomElement()
    }

    private func recommendationTags() -> [String] {
        guard FeedPreferenceStore.shared.isPersonalizationEnabled else { return [] }
        let profile = UserMemoryStore.shared.profile
        let disliked = Set((profile?.dislikedTags ?? []).map(FeedMemoryBias.normalize))
        let learned = FeedPreferenceStore.shared.topTags(limit: 16).map(\.tag)
        let candidates = (profile?.likedTags ?? []) + learned
        var seen = Set<String>()
        var result: [String] = []
        for tag in candidates {
            let display = tag.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = FeedMemoryBias.normalize(display)
            guard !key.isEmpty,
                  !disliked.contains(key),
                  seen.insert(key).inserted else { continue }
            result.append(display)
        }
        return result
    }

    /// Fallback when no tag preference exists yet: a shuffled random chart,
    /// never the latest stream.
    private func randomRankBatch() async -> (docs: [ComicSummary], page: Int, pages: Int) {
        let rankTypes: [ComicRankType] = [.daily, .weekly, .monthly]
        guard let type = rankTypes.randomElement(),
              let result = try? await PicaAPIService.shared.fetchComicRank(type: type),
              !result.docs.isEmpty else {
            return ([], max(currentPage, 1), max(currentPage, 1))
        }
        let nextPage = min(max(currentPage, 1) + 1, maximumRecommendedBatches)
        return (result.docs.shuffled(), max(currentPage, 1), nextPage)
    }

    private func seedPreferencesIfNeeded() {
        guard !didSeedPreferences else { return }
        didSeedPreferences = true
        Task { @MainActor in
            guard let favorites = try? await PicaAPIService.shared.fetchFavoriteComics(
                page: 1,
                sort: .dd
            ) else { return }
            FeedPreferenceStore.shared.seed(from: favorites.docs)
        }
    }

    func selectMode(_ mode: HomeDisplayMode) async {
        guard selectedMode != mode else { return }
        selectedMode = mode
        await loadComics(reset: true)
    }

    func loadNextPage() async {
        guard !isLoading, currentPage < totalPages else { return }
        guard selectedMode == .latest || selectedMode == .recommended else { return }
        currentPage += 1
        await loadComics()
    }

    func visibleComics(for snapshot: BlockedWordSnapshot) -> [ComicSummary] {
        PicaAgentAdapters.visibleComics(comics, snapshot: snapshot)
    }

    func shouldLoadFilteredPage(for snapshot: BlockedWordSnapshot) -> Bool {
        guard !isLoading,
              selectedMode == .latest || selectedMode == .recommended,
              currentPage < totalPages else { return false }
        let latestIDs = Set(lastLoadedPageIDs)
        let latest = comics.filter { latestIDs.contains($0.id) }
        return !latest.isEmpty && PicaAgentAdapters.visibleComics(latest, snapshot: snapshot).isEmpty
    }

    func resultsHiddenAtTerminal(for snapshot: BlockedWordSnapshot) -> Bool {
        !comics.isEmpty && currentPage >= totalPages && visibleComics(for: snapshot).isEmpty
    }

    func recordBlockedRevision(_ revision: UInt64) {
        lastEvaluatedBlockedRevision = revision
    }

    private func makePayload(page: Int) -> ComicsPayload {
        ComicsPayload(
            page: page,
            c: nil,
            s: .dd,
            t: nil,
            a: nil,
            ct: nil,
            ca: nil
        )
    }
}

/// Discovery feed selected on the home screen.
enum HomeDisplayMode: String, CaseIterable, Identifiable {
    case recommended
    case latest
    case daily
    case weekly
    case monthly

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .recommended: return AppLocalization.text("home.recommended")
        case .latest: return AppLocalization.text("home.mode.latest")
        case .daily: return AppLocalization.text("rank.daily")
        case .weekly: return AppLocalization.text("rank.weekly")
        case .monthly: return AppLocalization.text("rank.monthly")
        }
    }

    var systemImage: String {
        switch self {
        case .recommended: return "sparkles"
        case .latest: return "clock.arrow.circlepath"
        case .daily: return "sun.max.fill"
        case .weekly: return "calendar"
        case .monthly: return "moon.stars.fill"
        }
    }
}
