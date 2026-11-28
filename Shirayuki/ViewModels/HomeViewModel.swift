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
                let pool = try await loadLatestPages(
                    startingAt: currentPage,
                    count: reset ? 3 : 1
                )
                var poolDocs = pool.docs
                if reset, let lead = await randomDiscoveryLead() {
                    if let leadIndex = poolDocs.firstIndex(where: { $0.id == lead.id }) {
                        poolDocs.remove(at: leadIndex)
                    }
                    poolDocs.insert(lead, at: 0)
                }
                incoming = poolDocs
                resolvedPage = pool.page
                resolvedPages = pool.pages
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

    /// The recommended feed starts with one random comic from a rank, not the
    /// newest item. Memory softly weights the random draw without making it
    /// deterministic.
    private func randomDiscoveryLead() async -> ComicSummary? {
        let rankTypes: [ComicRankType] = [.daily, .weekly, .monthly]
        guard let type = rankTypes.randomElement(),
              let result = try? await PicaAPIService.shared.fetchComicRank(type: type),
              !result.docs.isEmpty else {
            return nil
        }
        guard FeedPreferenceStore.shared.isPersonalizationEnabled else {
            return result.docs.randomElement()
        }
        let memory = UserMemoryStore.shared.bias
        let weights = result.docs.map { comic in
            max(0.25, 1 + FeedPreferenceStore.shared.score(for: comic, memory: memory) * 0.12)
        }
        let total = weights.reduce(0, +)
        guard total > 0 else { return result.docs.randomElement() }
        var cursor = Double.random(in: 0..<total)
        for (index, weight) in weights.enumerated() {
            cursor -= weight
            if cursor <= 0 {
                return result.docs[index]
            }
        }
        return result.docs.last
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
