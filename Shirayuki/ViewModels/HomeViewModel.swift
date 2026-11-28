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
    @Published var selectedMode: HomeDisplayMode = .latest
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
            case .latest:
                let pool = try await loadPersonalizedPool(reset: reset)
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
            let ordered = FeedPreferenceStore.shared.ranked(
                fresh,
                memory: UserMemoryStore.shared.bias
            )
            if reset {
                comics = ordered
            } else {
                comics.append(contentsOf: ordered)
            }
            lastLoadedPageIDs = fresh.map(\.id)
        } catch {
            guard loadToken == token else { return }
            handleError(error)
        }
    }

    /// Loads a small pool on the first request so personalization has enough
    /// candidates to reorder, then falls back to single-page pagination.
    private func loadPersonalizedPool(reset: Bool) async throws
        -> (docs: [ComicSummary], page: Int, pages: Int) {
        let pagesToLoad = reset ? 3 : 1
        var collected: [ComicSummary] = []
        var lastPage = currentPage
        var lastTotalPages = totalPages
        var didLoadAnyPage = false

        for offset in 0..<pagesToLoad {
            let targetPage = currentPage + offset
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
        guard selectedMode == .latest else { return }
        currentPage += 1
        await loadComics()
    }

    func visibleComics(for snapshot: BlockedWordSnapshot) -> [ComicSummary] {
        PicaAgentAdapters.visibleComics(comics, snapshot: snapshot)
    }

    func shouldLoadFilteredPage(for snapshot: BlockedWordSnapshot) -> Bool {
        guard !isLoading, selectedMode == .latest, currentPage < totalPages else { return false }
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
    case latest
    case daily
    case weekly
    case monthly

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .latest: return AppLocalization.text("home.recommended")
        case .daily: return AppLocalization.text("rank.daily")
        case .weekly: return AppLocalization.text("rank.weekly")
        case .monthly: return AppLocalization.text("rank.monthly")
        }
    }

    var systemImage: String {
        switch self {
        case .latest: return "sparkles"
        case .daily: return "sun.max.fill"
        case .weekly: return "calendar"
        case .monthly: return "moon.stars.fill"
        }
    }
}
