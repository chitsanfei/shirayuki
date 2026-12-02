import Foundation
import Combine
#if DEBUG
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
#endif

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

    private struct ModeFeedState {
        var comics: [ComicSummary] = []
        var isLoading = false
        var errorMessage: String?
        var currentPage = 1
        var totalPages = 1
        var lastLoadedPageIDs: [String] = []
        var seenComicIDs: Set<String> = []
        var hasCompletedLoadInCurrentCycle = false
        var lastBatchMadeProgress = false
        var recommendedTagPages: [String: Int] = [:]
        var exhaustedRecommendedTags: Set<String> = []
        var triedRecommendedRanks: Set<ComicRankType> = []
        var lastRecommendedTag: String?
    }

    private var modeStates: [HomeDisplayMode: ModeFeedState] = [:]
    private var seededSessionGeneration: UInt64?
    private var inFlightSeedGeneration: UInt64?
    private var observedSessionGeneration: UInt64
    private var loadToken = UUID()
    private var activeLoadTask: Task<Void, Never>?
    private var activeLoadTaskToken: UUID?
    private let maximumRecommendedBatches = 24
    private static let recommendedRankPool: [ComicRankType] = [.daily, .weekly, .monthly]
    private var hasStartedAnyLoad = false
    private var pendingSessionReload = false
    private var lastLoadedScope: AppState.AccountScope?
    /// How many server pages of one tag a single batch may walk while looking
    /// for comics that are not on screen yet.
    private static let maximumRecommendedPageProbes = 3

    private let appState: AppState
    private let preferenceStore: FeedPreferenceStore
    private let memoryStore: UserMemoryStore
    private let comicsFetcher: @Sendable (ComicsPayload) async throws -> ComicsList
    private let rankFetcher: @Sendable (ComicRankType) async throws -> ComicsList
    private let favoritesSeeder: @Sendable (UInt64) async throws -> ComicsList
    private var sessionCancellable: AnyCancellable?
    private var profileCancellable: AnyCancellable?

    private struct RecommendedBatchResult {
        let docs: [ComicSummary]
        let page: Int
        let pages: Int
        let tagPageUpdates: [String: Int]
        let newlyExhaustedTags: Set<String>
        let newlyTriedRanks: Set<ComicRankType>
        let lastSelectedTag: String?
    }

    init(
        appState: AppState? = nil,
        preferenceStore: FeedPreferenceStore? = nil,
        memoryStore: UserMemoryStore? = nil,
        comicsFetcher: @escaping @Sendable (ComicsPayload) async throws -> ComicsList = { payload in
            try await PicaAPIService.shared.fetchComics(payload: payload)
        },
        rankFetcher: @escaping @Sendable (ComicRankType) async throws -> ComicsList = { type in
            try await PicaAPIService.shared.fetchComicRank(type: type)
        },
        favoritesSeeder: @escaping @Sendable (UInt64) async throws -> ComicsList = { generation in
            try await PicaAPIService.shared.fetchFavoriteComics(page: 1, sort: .dd, generation: generation)
        }
    ) {
        let appState = appState ?? .shared
        let preferenceStore = preferenceStore ?? .shared
        let memoryStore = memoryStore ?? .shared
        self.appState = appState
        self.preferenceStore = preferenceStore
        self.memoryStore = memoryStore
        self.comicsFetcher = comicsFetcher
        self.rankFetcher = rankFetcher
        self.favoritesSeeder = favoritesSeeder
        self.observedSessionGeneration = appState.sessionGeneration
        self.sessionCancellable = appState.$sessionGeneration
            .sink { [weak self] generation in
                guard let self, self.observedSessionGeneration != generation else { return }
                self.observedSessionGeneration = generation
                self.resetForSessionChange()
            }
        self.profileCancellable = appState.$userProfile
            .dropFirst()
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    await self?.reloadForActiveScopeIfNeeded()
                }
            }
        #if DEBUG
        if ScreenshotMockMode.isEnabled {
            let items = ScreenshotMockFixtures.comics(for: .recommended)
            let initial = ModeFeedState(
                comics: items,
                currentPage: 1,
                totalPages: 1,
                lastLoadedPageIDs: items.map(\.id),
                seenComicIDs: Set(items.map(\.id)),
                hasCompletedLoadInCurrentCycle: true
            )
            self.modeStates[.recommended] = initial
            self.projectModeState(initial)
            self.lastLoadedScope = appState.accountScope
        }
        #endif
    }

    // Match ReaderViewModel's nonisolated deinit so releasing HomeViewModel from
    // synchronous XCTest methods does not invoke Swift 6.2's back-deployed
    // MainActor deinit runtime helper under XCTest's task-local scope.
    nonisolated deinit {}

    private func modeState(for mode: HomeDisplayMode) -> ModeFeedState {
        modeStates[mode] ?? ModeFeedState()
    }

    private func mutateModeState(for mode: HomeDisplayMode, _ mutate: (inout ModeFeedState) -> Void) {
        var current = modeStates[mode] ?? ModeFeedState()
        mutate(&current)
        modeStates[mode] = current
        if selectedMode == mode {
            projectModeState(current)
        }
    }

    private func projectModeState(_ state: ModeFeedState) {
        let comicsChanged = comics.count != state.comics.count
            || zip(comics, state.comics).contains(where: { $0.id != $1.id })
        if comicsChanged {
            comics = state.comics
        }
        if isLoading != state.isLoading {
            isLoading = state.isLoading
        }
        if errorMessage != state.errorMessage {
            errorMessage = state.errorMessage
        }
        if currentPage != state.currentPage {
            currentPage = state.currentPage
        }
        if totalPages != state.totalPages {
            totalPages = state.totalPages
        }
        if lastLoadedPageIDs != state.lastLoadedPageIDs {
            lastLoadedPageIDs = state.lastLoadedPageIDs
        }
    }

    private func resetForSessionChange() {
        activeLoadTask?.cancel()
        activeLoadTask = nil
        activeLoadTaskToken = nil
        loadToken = UUID()
        modeStates.removeAll()
        projectModeState(ModeFeedState())
        seededSessionGeneration = nil
        inFlightSeedGeneration = nil
        lastLoadedScope = nil
        pendingSessionReload = hasStartedAnyLoad
    }

    /// Reloads the home feed once after a session/account change binds a new
    /// authenticated scope while `HomeView` stays mounted.
    func reloadForActiveScopeIfNeeded(ensureLoadedIfMounted: Bool = false) async {
        if ensureLoadedIfMounted {
            hasStartedAnyLoad = true
        }
        guard hasStartedAnyLoad else { return }
        seedPreferencesIfNeeded()
        guard let scope = appState.accountScope,
              pendingSessionReload || lastLoadedScope != scope else {
            return
        }
        pendingSessionReload = false
        lastLoadedScope = scope
        await loadHome()
    }

    #if DEBUG
    func recommendedCursorForTesting(tag: String) -> Int? {
        modeState(for: selectedMode).recommendedTagPages[FeedMemoryBias.normalize(tag)]
    }

    func isRecommendedTagExhaustedForTesting(tag: String) -> Bool {
        modeState(for: selectedMode).exhaustedRecommendedTags.contains(FeedMemoryBias.normalize(tag))
    }
    #endif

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
        hasStartedAnyLoad = true
        activeLoadTask?.cancel()
        activeLoadTask = nil
        activeLoadTaskToken = nil

        let token = UUID()
        loadToken = token
        let capturedSession = appState.sessionGeneration
        let mode = selectedMode

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performLoadComics(
                reset: reset,
                token: token,
                capturedSession: capturedSession,
                mode: mode
            )
        }
        activeLoadTask = task
        activeLoadTaskToken = token

        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, self.activeLoadTaskToken == token else { return }
                task.cancel()
            }
        }

        if activeLoadTaskToken == token {
            activeLoadTask = nil
            activeLoadTaskToken = nil
        }
    }

    private func performLoadComics(
        reset: Bool,
        token: UUID,
        capturedSession: UInt64,
        mode: HomeDisplayMode
    ) async {
        #if DEBUG
        if ScreenshotMockMode.isEnabled {
            let items = ScreenshotMockFixtures.comics(for: mode)
            mutateModeState(for: mode) { state in
                state.comics = items
                state.currentPage = 1
                state.totalPages = 1
                state.lastLoadedPageIDs = items.map(\.id)
                state.seenComicIDs = Set(items.map(\.id))
                state.hasCompletedLoadInCurrentCycle = true
                state.lastBatchMadeProgress = !items.isEmpty
                state.errorMessage = nil
                state.isLoading = false
            }
            pendingSessionReload = false
            lastLoadedScope = appState.accountScope
            return
        }
        #endif

        if reset {
            mutateModeState(for: mode) { state in
                state = ModeFeedState()
            }
            pendingSessionReload = false
            lastLoadedScope = appState.accountScope
        }

        let initialState = modeState(for: mode)
        let basePage = max(initialState.currentPage, 1)
        mutateModeState(for: mode) { state in
            state.isLoading = true
            state.errorMessage = nil
        }
        defer {
            if loadToken == token, appState.sessionGeneration == capturedSession {
                mutateModeState(for: mode) { $0.isLoading = false }
            }
            if activeLoadTaskToken == token {
                activeLoadTask = nil
                activeLoadTaskToken = nil
            }
        }
        #if DEBUG
        if HomeUITestFixtures.isEnabled {
            await HomeUITestFixtures.ensureImagesSeeded()
            guard !Task.isCancelled, loadToken == token, appState.sessionGeneration == capturedSession else { return }
            let items = HomeUITestFixtures.comics
            mutateModeState(for: mode) { state in
                state.comics = items
                state.currentPage = 1
                state.totalPages = 1
                state.lastLoadedPageIDs = items.map(\.id)
                state.hasCompletedLoadInCurrentCycle = true
                state.lastBatchMadeProgress = !items.isEmpty
            }
            return
        }
        #endif
        seedPreferencesIfNeeded()

        do {
            var incoming: [ComicSummary] = []
            var resolvedPage = basePage
            var resolvedPages = initialState.totalPages
            var stagedRecommendedBatch: RecommendedBatchResult?
            switch mode {
            case .recommended:
                let batch = try await loadRecommendedBatch(reset: reset, basePage: basePage, state: initialState)
                stagedRecommendedBatch = batch
                incoming = batch.docs
                resolvedPage = batch.page
                resolvedPages = batch.pages
            case .latest:
                let pool = try await loadLatestPages(
                    startingAt: basePage,
                    count: 1,
                    initialTotalPages: initialState.totalPages
                )
                incoming = pool.docs
                resolvedPage = pool.page
                resolvedPages = pool.pages
            case .daily:
                let result = try await rankFetcher(.daily)
                incoming = result.docs
                resolvedPage = result.page
                resolvedPages = result.pages
            case .weekly:
                let result = try await rankFetcher(.weekly)
                incoming = result.docs
                resolvedPage = result.page
                resolvedPages = result.pages
            case .monthly:
                let result = try await rankFetcher(.monthly)
                incoming = result.docs
                resolvedPage = result.page
                resolvedPages = result.pages
            }

            guard !Task.isCancelled, loadToken == token, appState.sessionGeneration == capturedSession else { return }
            mutateModeState(for: mode) { state in
                var batchProgressed = false
                if let stagedRecommendedBatch {
                    for (key, nextPage) in stagedRecommendedBatch.tagPageUpdates {
                        if state.recommendedTagPages[key] != nextPage {
                            batchProgressed = true
                        }
                        state.recommendedTagPages[key] = nextPage
                    }
                    for key in stagedRecommendedBatch.newlyExhaustedTags {
                        if !state.exhaustedRecommendedTags.contains(key) {
                            batchProgressed = true
                        }
                        state.exhaustedRecommendedTags.insert(key)
                        state.recommendedTagPages.removeValue(forKey: key)
                    }
                    if !stagedRecommendedBatch.newlyTriedRanks.subtracting(state.triedRecommendedRanks).isEmpty {
                        batchProgressed = true
                    }
                    state.triedRecommendedRanks.formUnion(stagedRecommendedBatch.newlyTriedRanks)
                    if let lastSelectedTag = stagedRecommendedBatch.lastSelectedTag {
                        state.lastRecommendedTag = lastSelectedTag
                    }
                } else if mode == .latest, resolvedPage < resolvedPages {
                    batchProgressed = true
                }
                state.currentPage = resolvedPage
                state.totalPages = resolvedPages
                let fresh = incoming.filter { state.seenComicIDs.insert($0.id).inserted }
                if !fresh.isEmpty {
                    batchProgressed = true
                }
                if reset {
                    state.comics = fresh
                } else {
                    state.comics.append(contentsOf: fresh)
                }
                state.lastLoadedPageIDs = fresh.map(\.id)
                state.hasCompletedLoadInCurrentCycle = true
                state.lastBatchMadeProgress = batchProgressed
            }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, loadToken == token, appState.sessionGeneration == capturedSession else { return }
            mutateModeState(for: mode) { state in
                state.errorMessage = error.localizedDescription
            }
        }
    }

    /// Loads consecutive latest pages. The recommended feed uses a small pool
    /// so the random lead has a latest stream behind it.
    private func loadLatestPages(startingAt startPage: Int, count: Int, initialTotalPages: Int) async throws
        -> (docs: [ComicSummary], page: Int, pages: Int) {
        var collected: [ComicSummary] = []
        var lastPage = startPage
        var lastTotalPages = initialTotalPages
        var didLoadAnyPage = false

        for offset in 0..<max(count, 1) {
            let targetPage = startPage + offset
            do {
                let result = try await comicsFetcher(makePayload(page: targetPage))
                didLoadAnyPage = true
                collected.append(contentsOf: result.docs)
                lastPage = result.page
                lastTotalPages = result.pages
                if result.page >= result.pages {
                    break
                }
            } catch is CancellationError {
                throw CancellationError()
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
    /// latest stream. Distinct eligible tags are sampled per batch and the
    /// results are shuffled, so neither the first card nor the rest follows
    /// upload time. Cursor changes are staged until `loadComics` confirms this
    /// request still owns `loadToken` and the originating session.
    private func loadRecommendedBatch(reset: Bool, basePage: Int, state: ModeFeedState) async throws -> RecommendedBatchResult {
        let candidates = recommendationTags()
        let selectedTags = Self.selectRecommendedBatchTags(
            candidates: candidates,
            exhaustedKeys: state.exhaustedRecommendedTags,
            lastTag: state.lastRecommendedTag,
            maxCount: reset ? 3 : 1
        )

        var knownIDs = state.seenComicIDs
        var collected: [ComicSummary] = []
        var tagPageUpdates: [String: Int] = [:]
        var newlyExhaustedTags: Set<String> = []
        var newlyTriedRanks: Set<ComicRankType> = []
        let snapshotTagPages = state.recommendedTagPages
        var didAnySourceSucceed = false
        var lastRequestError: Error?

        for tag in selectedTags {
            let key = FeedMemoryBias.normalize(tag)
            var page = snapshotTagPages[key] ?? 1
            var exhaustedTag = false
            var didAdvanceTagPage = false
            for _ in 0..<Self.maximumRecommendedPageProbes {
                let payload = ComicsPayload(
                    page: page,
                    c: nil,
                    s: .ld,
                    t: tag,
                    a: nil,
                    ct: nil,
                    ca: nil
                )
                let result: ComicsList
                do {
                    result = try await comicsFetcher(payload)
                    didAnySourceSucceed = true
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    lastRequestError = error
                    break
                }
                let step = Self.recommendedBatchStep(
                    fetched: result.docs,
                    resultPage: result.page,
                    totalPages: result.pages,
                    seenIDs: knownIDs
                )
                page = step.nextPage
                didAdvanceTagPage = true
                if !step.fresh.isEmpty {
                    collected.append(contentsOf: step.fresh)
                    knownIDs.formUnion(step.fresh.map(\.id))
                    break
                }
                guard step.shouldProbeAgain else {
                    exhaustedTag = true
                    break
                }
            }
            if exhaustedTag {
                newlyExhaustedTags.insert(key)
            } else if didAdvanceTagPage {
                tagPageUpdates[key] = page
            }
        }

        let effectiveExhausted = state.exhaustedRecommendedTags.union(newlyExhaustedTags)
        let hasUnprobedEligibleTags = !Self.selectRecommendedBatchTags(
            candidates: candidates,
            exhaustedKeys: effectiveExhausted,
            lastTag: nil,
            maxCount: 1
        ).isEmpty

        if collected.isEmpty {
            let untriedCharts = Self.recommendedRankPool
                .filter { !state.triedRecommendedRanks.contains($0) && !newlyTriedRanks.contains($0) }
                .shuffled()
            var rankDocs: [ComicSummary] = []
            for chartType in untriedCharts {
                do {
                    let result = try await rankFetcher(chartType)
                    didAnySourceSucceed = true
                    newlyTriedRanks.insert(chartType)
                    let unseen = result.docs.filter { !knownIDs.contains($0.id) }
                    if !unseen.isEmpty {
                        rankDocs = unseen
                        break
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    lastRequestError = error
                }
            }
            if !didAnySourceSucceed, let lastRequestError {
                throw lastRequestError
            }
            let effectiveTriedRanks = state.triedRecommendedRanks.union(newlyTriedRanks)
            let hasUntriedCharts = Self.recommendedRankPool.contains { !effectiveTriedRanks.contains($0) }
            let nextPage = min(basePage + 1, maximumRecommendedBatches)
            let canContinue = (hasUnprobedEligibleTags || hasUntriedCharts)
                && basePage < maximumRecommendedBatches
            return RecommendedBatchResult(
                docs: rankDocs.shuffled(),
                page: basePage,
                pages: canContinue ? nextPage : basePage,
                tagPageUpdates: tagPageUpdates,
                newlyExhaustedTags: newlyExhaustedTags,
                newlyTriedRanks: newlyTriedRanks,
                lastSelectedTag: selectedTags.last
            )
        }

        var seen = Set<String>()
        let unique = collected.filter { seen.insert($0.id).inserted }
        let nextPage = min(basePage + 1, maximumRecommendedBatches)
        return RecommendedBatchResult(
            docs: unique.shuffled(),
            page: basePage,
            pages: nextPage,
            tagPageUpdates: tagPageUpdates,
            newlyExhaustedTags: newlyExhaustedTags,
            newlyTriedRanks: newlyTriedRanks,
            lastSelectedTag: selectedTags.last
        )
    }

    /// Selects up to `maxCount` distinct non-exhausted recommendation tags for
    /// a batch without duplicating the same single eligible tag.
    nonisolated static func selectRecommendedBatchTags(
        candidates: [String],
        exhaustedKeys: Set<String>,
        lastTag: String?,
        maxCount: Int
    ) -> [String] {
        guard maxCount > 0 else { return [] }
        var seen = Set<String>()
        var available: [String] = []
        for tag in candidates {
            let key = FeedMemoryBias.normalize(tag)
            guard !key.isEmpty,
                  !exhaustedKeys.contains(key),
                  seen.insert(key).inserted else { continue }
            available.append(tag)
        }
        guard !available.isEmpty else { return [] }

        let avoided = lastTag.map(FeedMemoryBias.normalize)
        var nonAvoided = available.filter { FeedMemoryBias.normalize($0) != avoided }.shuffled()
        let avoidedTags = available.filter { FeedMemoryBias.normalize($0) == avoided }
        var pool = nonAvoided
        pool.append(contentsOf: avoidedTags)
        nonAvoided.removeAll(keepingCapacity: false)
        return Array(pool.prefix(maxCount))
    }

    /// One recommendation tag page. Keeps only comics that are not already on
    /// screen and returns the page the next batch should request for this tag,
    /// wrapping to page 1 once the tag's last page is reached so newly uploaded
    /// matches can still surface. ID de-duplication is preserved across batches.
    nonisolated static func recommendedBatchStep(
        fetched: [ComicSummary],
        resultPage: Int,
        totalPages: Int,
        seenIDs: Set<String>
    ) -> (fresh: [ComicSummary], nextPage: Int, shouldProbeAgain: Bool) {
        var batchSeen = Set<String>()
        let fresh = fetched.filter { comic in
            !seenIDs.contains(comic.id) && batchSeen.insert(comic.id).inserted
        }
        let hasMorePages = resultPage < totalPages
        return (
            fresh,
            hasMorePages ? max(resultPage, 1) + 1 : 1,
            hasMorePages && !fetched.isEmpty
        )
    }

    private func recommendationTags() -> [String] {
        guard preferenceStore.isPersonalizationEnabled else { return [] }
        let profile = memoryStore.profile
        let disliked = Set((profile?.dislikedTags ?? []).map(FeedMemoryBias.normalize))
        let learned = preferenceStore.topTags(limit: 16).map(\.tag)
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

    func seedPreferencesIfNeeded() {
        #if DEBUG
        if HomeUITestFixtures.isEnabled || ScreenshotMockMode.isEnabled { return }
        #endif
        guard appState.isLoggedIn,
              appState.userProfile != nil,
              seededSessionGeneration != appState.sessionGeneration,
              inFlightSeedGeneration != appState.sessionGeneration else { return }
        Task { @MainActor [weak self] in
            await self?.performFavoriteSeedIfNeeded()
        }
    }

    /// Seeds initial favorite IDs and tag weights only if the originating
    /// session still owns the active account scope when the request completes.
    func performFavoriteSeedIfNeeded() async {
        guard appState.isLoggedIn,
              let expectedAccountID = appState.userProfile?.user.id else { return }
        let generation = appState.sessionGeneration
        guard seededSessionGeneration != generation,
              inFlightSeedGeneration != generation else { return }
        inFlightSeedGeneration = generation
        defer {
            if inFlightSeedGeneration == generation {
                inFlightSeedGeneration = nil
            }
        }
        guard let favorites = try? await favoritesSeeder(generation) else { return }
        guard appState.isCurrentAuthenticatedSession(generation),
              appState.userProfile?.user.id == expectedAccountID else { return }
        seededSessionGeneration = generation
        preferenceStore.seed(from: favorites.docs)
    }

    @discardableResult
    func switchModeSynchronously(_ mode: HomeDisplayMode) -> Bool {
        if selectedMode != mode {
            let previousMode = selectedMode
            activeLoadTask?.cancel()
            activeLoadTask = nil
            activeLoadTaskToken = nil
            mutateModeState(for: previousMode) { $0.isLoading = false }
            selectedMode = mode
        }
        let targetState = modeState(for: mode)
        projectModeState(targetState)
        return !targetState.hasCompletedLoadInCurrentCycle
            || (targetState.comics.isEmpty && targetState.errorMessage != nil)
    }

    func selectMode(_ mode: HomeDisplayMode) async {
        guard selectedMode != mode else { return }
        if switchModeSynchronously(mode) {
            await loadComics(reset: true)
        }
    }

    func loadNextPage() async {
        let mode = selectedMode
        let current = modeState(for: mode)
        guard !current.isLoading, current.currentPage < current.totalPages else { return }
        guard mode == .latest || mode == .recommended else { return }
        let previousPage = current.currentPage
        mutateModeState(for: mode) { $0.currentPage += 1 }
        await loadComics()
        // A batch that failed must not consume the page: otherwise the counter
        // reaches `totalPages` and no later attempt can load it.
        let updated = modeState(for: mode)
        if updated.errorMessage != nil, updated.currentPage == previousPage + 1 {
            mutateModeState(for: mode) { $0.currentPage = previousPage }
        }
    }

    func visibleComics(for snapshot: BlockedWordSnapshot) -> [ComicSummary] {
        PicaAgentAdapters.visibleComics(comics, snapshot: snapshot)
    }

    func shouldLoadFilteredPage(for snapshot: BlockedWordSnapshot) -> Bool {
        let active = modeState(for: selectedMode)
        guard !active.isLoading,
              active.errorMessage == nil,
              active.hasCompletedLoadInCurrentCycle,
              selectedMode == .latest || selectedMode == .recommended,
              active.currentPage < active.totalPages else { return false }
        if visibleComics(for: snapshot).isEmpty {
            return active.lastBatchMadeProgress || !active.comics.isEmpty
        }
        let latestIDs = Set(active.lastLoadedPageIDs)
        let latest = active.comics.filter { latestIDs.contains($0.id) }
        if !latest.isEmpty {
            return PicaAgentAdapters.visibleComics(latest, snapshot: snapshot).isEmpty
        }
        return active.lastBatchMadeProgress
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

#if DEBUG
/// Deterministic local comics, categories, preview pages, and synthetic PNGs
/// used by UI layout verification without network dependencies.
@MainActor
enum HomeUITestFixtures {
    static let portraitURL = "https://fixture.local/static/portrait.png"
    static let landscapeURL = "https://fixture.local/static/landscape.png"
    static let squareURL = "https://fixture.local/static/square.png"

    private static var didSeedImages = false

    static var isEnabled: Bool {
        ProcessInfo.processInfo.arguments.contains("--ui-test-home-layout")
    }

    static var isPreviewLoadingMode: Bool {
        ProcessInfo.processInfo.arguments.contains("--ui-test-preview-loading")
    }

    static let comics: [ComicSummary] = [
        ComicSummary(
            id: "fixture-comic-1",
            title: "短标题",
            author: "",
            thumb: ImageDetail(fileServer: "https://fixture.local", path: "portrait.png", originalName: "portrait.png"),
            totalViews: 56_000,
            likesCount: 1_200,
            pagesCount: 24,
            epsCount: 1,
            finished: true,
            categories: [],
            tags: []
        ),
        ComicSummary(
            id: "fixture-comic-2",
            title: "这是一个用来验证两行标题与三标签卡片严格等高对齐的长标题测试漫画",
            author: "测试作者B",
            thumb: ImageDetail(fileServer: "https://fixture.local", path: "landscape.png", originalName: "landscape.png"),
            totalViews: 420_000,
            likesCount: 99_000,
            pagesCount: 209,
            epsCount: 12,
            finished: false,
            categories: ["同人", "纯爱", "全彩"],
            tags: ["标签A", "标签B", "标签C"]
        ),
        ComicSummary(
            id: "fixture-comic-3",
            title: "第三本测试漫画 · 方形封面",
            author: "测试作者C",
            thumb: ImageDetail(fileServer: "https://fixture.local", path: "square.png", originalName: "square.png"),
            totalViews: 19_000,
            likesCount: 4_500,
            pagesCount: 64,
            epsCount: 3,
            finished: true,
            categories: ["短篇"],
            tags: ["奇幻"]
        ),
        ComicSummary(
            id: "fixture-comic-4",
            title: "第四本测试漫画",
            author: "作者D",
            thumb: ImageDetail(fileServer: "https://fixture.local", path: "portrait.png", originalName: "portrait.png"),
            totalViews: 33_000,
            likesCount: 8_900,
            pagesCount: 112,
            epsCount: 5,
            finished: false,
            categories: ["日常"],
            tags: ["日常", "治愈"]
        )
    ]

    static let categories: [PicaCategory] = [
        PicaCategory(rawId: "cat-1", thumb: ImageDetail(fileServer: "https://fixture.local", path: "portrait.png", originalName: "portrait.png"), title: "短名"),
        PicaCategory(rawId: "cat-2", thumb: ImageDetail(fileServer: "https://fixture.local", path: "landscape.png", originalName: "landscape.png"), title: "超长分类名称测试一行截断对齐"),
        PicaCategory(rawId: "cat-3", thumb: ImageDetail(fileServer: "https://fixture.local", path: "square.png", originalName: "square.png"), title: "纯爱"),
        PicaCategory(rawId: "cat-4", thumb: ImageDetail(fileServer: "https://fixture.local", path: "portrait.png", originalName: "portrait.png"), title: "单行本"),
        PicaCategory(rawId: "cat-5", thumb: ImageDetail(fileServer: "https://fixture.local", path: "landscape.png", originalName: "landscape.png"), title: "短篇"),
        PicaCategory(rawId: "cat-6", thumb: ImageDetail(fileServer: "https://fixture.local", path: "square.png", originalName: "square.png"), title: "全彩")
    ]

    static let previewImages: [ChapterImage] = [
        ChapterImage(uid: "fixture-preview-1", id: "fixture-preview-1", offlineURL: landscapeURL),
        ChapterImage(uid: "fixture-preview-2", id: "fixture-preview-2", offlineURL: portraitURL),
        ChapterImage(uid: "fixture-preview-3", id: "fixture-preview-3", offlineURL: squareURL)
    ]

    static let userProfile = UserProfileResponse(
        user: UserProfile(
            id: "fixture-user-1",
            name: "白雪测试员",
            slogan: "漫画与清爽透明玻璃",
            title: "骑士",
            exp: 4_860,
            level: 12,
            avatar: ImageDetail(fileServer: "https://fixture.local", path: "square.png", originalName: "square.png"),
            comicsUploaded: 3
        )
    )

    static func ensureImagesSeeded() async {
        guard !didSeedImages else { return }
        didSeedImages = true
        let entries: [(url: String, data: Data)] = [
            (portraitURL, makeTestPNGData(width: 600, height: 900, topRGB: (45, 160, 125), bottomRGB: (88, 56, 145))),
            (landscapeURL, makeTestPNGData(width: 1_200, height: 800, topRGB: (64, 118, 210), bottomRGB: (218, 102, 134))),
            (squareURL, makeTestPNGData(width: 800, height: 800, topRGB: (235, 155, 72), bottomRGB: (52, 86, 118)))
        ]
        await ImageLoader.shared.seedMemoryImages(entries)
    }

    nonisolated static func makeTestPNGData(
        width: Int,
        height: Int,
        topRGB: (UInt8, UInt8, UInt8) = (45, 160, 125),
        bottomRGB: (UInt8, UInt8, UInt8) = (88, 56, 145)
    ) -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return Data()
        }

        let colors = [
            CGColor(
                colorSpace: colorSpace,
                components: [CGFloat(topRGB.0) / 255, CGFloat(topRGB.1) / 255, CGFloat(topRGB.2) / 255, 1]
            )!,
            CGColor(
                colorSpace: colorSpace,
                components: [CGFloat(bottomRGB.0) / 255, CGFloat(bottomRGB.1) / 255, CGFloat(bottomRGB.2) / 255, 1]
            )!
        ] as CFArray

        if let gradient = CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0, 1]) {
            context.drawLinearGradient(
                gradient,
                start: CGPoint(x: 0, y: CGFloat(height)),
                end: CGPoint(x: CGFloat(width), y: 0),
                options: []
            )
        }

        // Draw crisp inner framing bars so cropping or bleed is easy to spot visually.
        context.setStrokeColor(red: 1, green: 1, blue: 1, alpha: 0.45)
        context.setLineWidth(8)
        context.stroke(CGRect(x: 16, y: 16, width: width - 32, height: height - 32))

        guard let cgImage = context.makeImage() else { return Data() }
        let mutableData = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            mutableData,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            return Data()
        }
        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination) else { return Data() }
        return mutableData as Data
    }
}
#endif
