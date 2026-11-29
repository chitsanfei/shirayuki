import XCTest
@testable import Shirayuki

/// Verifies that recommendation batches advance the server page for each
/// eligible tag instead of re-requesting page 1, keep pagination open while
/// eligible tags remain unprobed, stage cursors across cancellations, and
/// bind favorite seeds to the originating session.
@MainActor
final class HomeRecommendationPaginationTests: XCTestCase {
    private func comic(_ id: String, tags: [String] = []) -> ComicSummary {
        ComicSummary(id: id, title: "Comic \(id)", tags: tags)
    }

    private func makeDefaults(_ name: String) -> (UserDefaults, String) {
        let suiteName = "\(name)-\(UUID().uuidString)"
        return (UserDefaults(suiteName: suiteName)!, suiteName)
    }

    func testUnseenPageIsKeptAndAdvancesToTheNextPage() {
        let step = HomeViewModel.recommendedBatchStep(
            fetched: [comic("1"), comic("2")],
            resultPage: 1,
            totalPages: 3,
            seenIDs: []
        )

        XCTAssertEqual(step.fresh.map(\.id), ["1", "2"])
        XCTAssertEqual(step.nextPage, 2)
        XCTAssertTrue(step.shouldProbeAgain)
    }

    func testAlreadySeenPageAdvancesInsteadOfRepeatingPageOne() {
        let step = HomeViewModel.recommendedBatchStep(
            fetched: [comic("1"), comic("2")],
            resultPage: 1,
            totalPages: 3,
            seenIDs: ["1", "2"]
        )

        XCTAssertTrue(step.fresh.isEmpty)
        XCTAssertEqual(step.nextPage, 2, "A fully consumed page must move the per-tag cursor forward")
        XCTAssertTrue(step.shouldProbeAgain)
    }

    func testLastPageWrapsBackToPageOneAndStopsProbing() {
        let step = HomeViewModel.recommendedBatchStep(
            fetched: [comic("1")],
            resultPage: 3,
            totalPages: 3,
            seenIDs: ["1"]
        )

        XCTAssertTrue(step.fresh.isEmpty)
        XCTAssertEqual(step.nextPage, 1)
        XCTAssertFalse(step.shouldProbeAgain)
    }

    func testSinglePageTagDoesNotProbeAgain() {
        let step = HomeViewModel.recommendedBatchStep(
            fetched: [comic("7")],
            resultPage: 1,
            totalPages: 1,
            seenIDs: ["7"]
        )

        XCTAssertTrue(step.fresh.isEmpty)
        XCTAssertEqual(step.nextPage, 1)
        XCTAssertFalse(step.shouldProbeAgain)
    }

    func testEmptyPageStopsProbing() {
        let step = HomeViewModel.recommendedBatchStep(
            fetched: [],
            resultPage: 2,
            totalPages: 5,
            seenIDs: []
        )

        XCTAssertTrue(step.fresh.isEmpty)
        XCTAssertEqual(step.nextPage, 3)
        XCTAssertFalse(step.shouldProbeAgain)
    }

    func testDuplicateAndSeenIDsAreDroppedFromOnePage() {
        let step = HomeViewModel.recommendedBatchStep(
            fetched: [comic("1"), comic("1"), comic("2"), comic("3")],
            resultPage: 2,
            totalPages: 4,
            seenIDs: ["2"]
        )

        XCTAssertEqual(step.fresh.map(\.id), ["1", "3"])
    }

    func testSingleEligibleTagIsSelectedOncePerBatchAndSkippedWhenExhausted() {
        let selected = HomeViewModel.selectRecommendedBatchTags(
            candidates: ["治愈", " 治愈 "],
            exhaustedKeys: [],
            lastTag: "治愈",
            maxCount: 3
        )
        XCTAssertEqual(selected, ["治愈"])

        let afterExhaustion = HomeViewModel.selectRecommendedBatchTags(
            candidates: ["治愈", "日常"],
            exhaustedKeys: [FeedMemoryBias.normalize("治愈")],
            lastTag: "日常",
            maxCount: 3
        )
        XCTAssertEqual(afterExhaustion, ["日常"])

        let noneLeft = HomeViewModel.selectRecommendedBatchTags(
            candidates: ["治愈"],
            exhaustedKeys: [FeedMemoryBias.normalize("治愈")],
            lastTag: nil,
            maxCount: 1
        )
        XCTAssertTrue(noneLeft.isEmpty)
    }

    func testStaleSessionFavoriteSeedIsDiscardedAndNextSessionSeedsItsOwnFavorites() async throws {
        let (defaults, suiteName) = makeDefaults("home-seed-session")
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let feed = FeedPreferenceStore(defaults: defaults)
        let memory = UserMemoryStore(defaults: defaults, preferences: feed)

        actor ProfileRouter {
            var currentID = "account-a"
            func setID(_ id: String) { currentID = id }
            func profile() -> UserProfileResponse {
                UserProfileResponse(user: UserProfile(id: currentID, name: currentID))
            }
        }
        let router = ProfileRouter()

        let appState = AppState(
            forTestingWithInitialToken: "token-a",
            memoryStore: memory,
            preferenceStore: feed,
            login: { username, _ in
                await router.setID(username)
                return "token-\(username)"
            },
            fetchProfile: { await router.profile() }
        )
        await appState.loadUserProfile()

        try await withSuspendedCallGate { (seedGate: SuspendedCallGate<UInt64, ComicsList>) in
            let viewModel = HomeViewModel(
                appState: appState,
                preferenceStore: feed,
                memoryStore: memory,
                favoritesSeeder: { generation in
                    try await seedGate.suspend(input: generation)
                }
            )

            // Account A starts seeding favorites.
            let seedATask = Task { await viewModel.performFavoriteSeedIfNeeded() }
            guard let seedACall = await seedGate.nextCall(description: "favorite seed request for Account A") else {
                seedATask.cancel()
                return
            }

            // Before A's favorites return, user switches to Account B.
            try await appState.login(username: "account-b", password: "pw")
            XCTAssertEqual(appState.userProfile?.user.id, "account-b")

            // Resume A's delayed favorite list; it must not pollute B's scope.
            seedACall.continuation.resume(returning: ComicsList(
                docs: [comic("a-fav", tags: ["猎奇"])],
                limit: 20,
                page: 1,
                pages: 1,
                total: 1
            ))
            await seedATask.value

            XCTAssertFalse(feed.isFavorited("a-fav"))
            XCTAssertTrue(feed.tagWeights.isEmpty)

            // Account B can still seed its own favorites cleanly.
            let seedBTask = Task { await viewModel.performFavoriteSeedIfNeeded() }
            guard let seedBCall = await seedGate.nextCall(description: "favorite seed request for Account B") else {
                seedBTask.cancel()
                return
            }
            seedBCall.continuation.resume(returning: ComicsList(
                docs: [comic("b-fav", tags: ["治愈"])],
                limit: 20,
                page: 1,
                pages: 1,
                total: 1
            ))
            await seedBTask.value

            XCTAssertTrue(feed.isFavorited("b-fav"))
            XCTAssertGreaterThan(feed.tagWeights["治愈"] ?? 0, 0)
            XCTAssertNil(feed.tagWeights["猎奇"])
        }
    }

    func testStaleRecommendationBatchDoesNotOverwriteRefreshedTagCursors() async {
        let (defaults, suiteName) = makeDefaults("home-stale-cursor")
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let feed = FeedPreferenceStore(defaults: defaults)
        let memory = UserMemoryStore(defaults: defaults, preferences: feed)
        memory.applyAccountScope("account-cursor")
        memory.saveManual(summary: "喜欢治愈", likedTags: ["治愈"], dislikedTags: [])

        await withSuspendedCallGate { (fetchGate: SuspendedCallGate<ComicsPayload, ComicsList>) in
            let viewModel = HomeViewModel(
                preferenceStore: feed,
                memoryStore: memory,
                comicsFetcher: { payload in
                    try await fetchGate.suspend(input: payload)
                },
                rankFetcher: { _ in ComicsList(docs: [], limit: 20, page: 1, pages: 1, total: 0) }
            )

            // Batch 1 is in flight and will attempt to set cursor to page 4 when resumed.
            let staleTask = Task { await viewModel.loadComics(reset: true) }
            guard let staleCall = await fetchGate.nextCall(description: "initial stale request") else {
                staleTask.cancel()
                return
            }

            // User refreshes before batch 1 completes: fresh batch gets page 1 -> cursor becomes 2.
            let refreshTask = Task { await viewModel.refresh() }
            guard let refreshCall = await fetchGate.nextCall(description: "refresh request") else {
                staleCall.continuation.resume(throwing: CancellationError())
                staleTask.cancel()
                refreshTask.cancel()
                return
            }
            refreshCall.continuation.resume(returning: ComicsList(
                docs: [comic("fresh-1")],
                limit: 20,
                page: 1,
                pages: 5,
                total: 100
            ))
            // Bound the wait: if a regression makes the probe loop ask for yet
            // another page, the gate would suspend it forever.
            let refreshSettled = await withTaskGroup(of: Bool.self) { group -> Bool in
                group.addTask {
                    await refreshTask.value
                    return true
                }
                group.addTask {
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                    return false
                }
                let winner = await group.next() ?? false
                group.cancelAll()
                return winner
            }
            if !refreshSettled { refreshTask.cancel() }
            XCTAssertTrue(refreshSettled, "Refresh must finish without waiting on an unexpected extra page")

            XCTAssertEqual(viewModel.comics.map(\.id), ["fresh-1"])
            XCTAssertEqual(viewModel.recommendedCursorForTesting(tag: "治愈"), 2)

            // Stale request resumes returning page 3 (which wants cursor = 4); both its
            // comics and its cursor must be discarded.
            staleCall.continuation.resume(returning: ComicsList(
                docs: [comic("stale-3")],
                limit: 20,
                page: 3,
                pages: 5,
                total: 100
            ))
            await staleTask.value

            XCTAssertEqual(viewModel.comics.map(\.id), ["fresh-1"])
            XCTAssertEqual(viewModel.recommendedCursorForTesting(tag: "治愈"), 2)
        }
    }

    func testBoundedThreePageProbeWithUnprobedTagPagesKeepsPaginationOpenForPageFour() async {
        let (defaults, suiteName) = makeDefaults("home-unprobed-open")
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let feed = FeedPreferenceStore(defaults: defaults)
        let memory = UserMemoryStore(defaults: defaults, preferences: feed)
        memory.applyAccountScope("account-open")
        memory.saveManual(summary: "单标签分页测试", likedTags: ["治愈"], dislikedTags: [])

        actor MockPageServer {
            var requestedPages: [Int] = []
            func fetch(page: Int) -> ComicsList {
                requestedPages.append(page)
                switch page {
                case 5:
                    return ComicsList(
                        docs: [ComicSummary(id: "new-on-page-5", title: "Page 5 Comic")],
                        limit: 20,
                        page: 5,
                        pages: 5,
                        total: 100
                    )
                default:
                    return ComicsList(
                        docs: [ComicSummary(id: "seen-1", title: "Already Seen")],
                        limit: 20,
                        page: page,
                        pages: 5,
                        total: 100
                    )
                }
            }
            func history() -> [Int] { requestedPages }
        }
        let server = MockPageServer()

        let viewModel = HomeViewModel(
            preferenceStore: feed,
            memoryStore: memory,
            comicsFetcher: { payload in await server.fetch(page: payload.page ?? 1) },
            rankFetcher: { _ in ComicsList(docs: [], limit: 20, page: 1, pages: 1, total: 0) }
        )

        // Batch 1 loads page 1 and advances cursor to 2.
        await viewModel.loadComics(reset: true)
        XCTAssertEqual(viewModel.comics.map(\.id), ["seen-1"])
        XCTAssertEqual(viewModel.recommendedCursorForTesting(tag: "治愈"), 2)
        XCTAssertLessThan(viewModel.currentPage, viewModel.totalPages)

        // Batch 2 probes pages 2, 3, and 4 (the 3-probe cap), all seen-only,
        // and random rank returns empty — pagination must remain open for page 5.
        await viewModel.loadNextPage()
        XCTAssertEqual(viewModel.recommendedCursorForTesting(tag: "治愈"), 5)
        XCTAssertFalse(viewModel.isRecommendedTagExhaustedForTesting(tag: "治愈"))
        XCTAssertLessThan(
            viewModel.currentPage,
            viewModel.totalPages,
            "Pagination must stay open while the tag still has unprobed page 5"
        )

        // Batch 3 picks up cursor 5 and loads the new comic from page 5.
        await viewModel.loadNextPage()
        XCTAssertEqual(viewModel.comics.map(\.id), ["seen-1", "new-on-page-5"])
        let requested = await server.history()
        XCTAssertEqual(requested, [1, 2, 3, 4, 5])

        // When no unprobed tag pages remain (all seen through the last page),
        // pagination closes cleanly.
        memory.saveManual(summary: "已耗尽", likedTags: ["单页"], dislikedTags: [])
        let closedVM = HomeViewModel(
            preferenceStore: feed,
            memoryStore: memory,
            comicsFetcher: { payload in
                ComicsList(
                    docs: [ComicSummary(id: "only-comic", title: "Only")],
                    limit: 20,
                    page: 1,
                    pages: 1,
                    total: 1
                )
            },
            rankFetcher: { _ in ComicsList(docs: [], limit: 20, page: 1, pages: 1, total: 0) }
        )
        await closedVM.loadComics(reset: true)
        await closedVM.loadNextPage()
        XCTAssertTrue(closedVM.isRecommendedTagExhaustedForTesting(tag: "单页"))
        XCTAssertEqual(closedVM.currentPage, closedVM.totalPages)
    }

    func testHomeViewModelReloadsOnceWhenAccountScopeBindsAndSkipsWhileLoggedOut() async throws {
        let (defaults, suiteName) = makeDefaults("home-scope-reload")
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let feed = FeedPreferenceStore(defaults: defaults)
        let memory = UserMemoryStore(defaults: defaults, preferences: feed)
        memory.applyAccountScope("account-a")
        memory.saveManual(summary: "A", likedTags: ["治愈"], dislikedTags: [])
        memory.applyAccountScope("account-b")
        memory.saveManual(summary: "B", likedTags: ["科幻"], dislikedTags: [])
        memory.applyAccountScope(nil)

        actor ProfileRouter {
            var currentID = "account-a"
            func setID(_ next: String) { currentID = next }
            func profile() -> UserProfileResponse {
                UserProfileResponse(user: UserProfile(id: currentID, name: currentID))
            }
        }
        let router = ProfileRouter()

        let appState = AppState(
            forTestingWithInitialToken: "token-a",
            memoryStore: memory,
            preferenceStore: feed,
            login: { username, _ in
                await router.setID(username)
                return "token-\(username)"
            },
            fetchProfile: { await router.profile() }
        )
        await appState.loadUserProfile()

        actor FetchRecorder {
            var tags: [String] = []
            func record(_ tag: String) { tags.append(tag) }
            func allTags() -> [String] { tags }
        }
        let recorder = FetchRecorder()

        let viewModel = HomeViewModel(
            appState: appState,
            preferenceStore: feed,
            memoryStore: memory,
            comicsFetcher: { payload in
                let tag = payload.t ?? ""
                await recorder.record(tag)
                return ComicsList(
                    docs: [ComicSummary(id: "comic-\(tag)", title: "Comic \(tag)")],
                    limit: 20,
                    page: 1,
                    pages: 1,
                    total: 1
                )
            },
            rankFetcher: { _ in ComicsList(docs: [], limit: 20, page: 1, pages: 1, total: 0) },
            favoritesSeeder: { _ in ComicsList(docs: [], limit: 20, page: 1, pages: 1, total: 0) }
        )

        await viewModel.loadHome()
        XCTAssertEqual(viewModel.comics.map(\.id), ["comic-治愈"])

        // Logging out must clear comics without firing a signed-out fetch.
        appState.logout()
        await viewModel.reloadForActiveScopeIfNeeded()
        XCTAssertTrue(viewModel.comics.isEmpty)
        let tagsWhileLoggedOut = await recorder.allTags()
        XCTAssertEqual(tagsWhileLoggedOut, ["治愈"])

        // Signing in as account-b reloads once with B's memory scope.
        try await appState.login(username: "account-b", password: "pw")
        await waitUntil(description: "HomeViewModel reloads for account B") {
            viewModel.comics.map(\.id) == ["comic-科幻"]
        }
        await viewModel.reloadForActiveScopeIfNeeded()
        let finalTags = await recorder.allTags()
        XCTAssertEqual(finalTags, ["治愈", "科幻"])
    }

    func testEmptyInitialTagsOrFilteredBatchesKeepPaginationContinuing() async {
        let (defaults, suiteName) = makeDefaults("home-empty-first-tags")
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let feed = FeedPreferenceStore(defaults: defaults)
        let memory = UserMemoryStore(defaults: defaults, preferences: feed)
        memory.applyAccountScope("account-4tags")
        memory.saveManual(summary: "4 tags", likedTags: ["t1", "t2", "t3", "t4"], dislikedTags: [])

        actor FetchedTagCounter {
            private var seen: Set<String> = []
            func record(_ tag: String) -> Int {
                seen.insert(tag)
                return seen.count
            }
        }
        let fetchedTags = FetchedTagCounter()

        let viewModel = HomeViewModel(
            preferenceStore: feed,
            memoryStore: memory,
            comicsFetcher: { payload in
                // Tags are shuffled, so key the stub off how many distinct tags
                // were probed: the first three are empty, the fourth has a hit.
                let probed = await fetchedTags.record(payload.t ?? "")
                guard probed > 3 else {
                    return ComicsList(docs: [], limit: 20, page: 1, pages: 1, total: 0)
                }
                return ComicsList(
                    docs: [ComicSummary(id: "found-in-fourth-tag", title: "Fourth Tag Comic")],
                    limit: 20,
                    page: 1,
                    pages: 2,
                    total: 2
                )
            },
            rankFetcher: { _ in ComicsList(docs: [], limit: 20, page: 1, pages: 1, total: 0) }
        )

        // Batch 1 hits 3 empty tags, leaving the 4th eligible tag unprobed.
        await viewModel.loadComics(reset: true)
        XCTAssertTrue(viewModel.comics.isEmpty, "First batch must be empty so continuation is actually exercised")
        XCTAssertTrue(
            viewModel.shouldLoadFilteredPage(for: BlockedWordSnapshot(revision: 0, rules: [])),
            "Empty initial batch must trigger continuation while the 4th tag remains"
        )
        await viewModel.loadNextPage()
        XCTAssertEqual(viewModel.comics.map(\.id), ["found-in-fourth-tag"])
    }

    func testRecommendedBatchPropagatesErrorWhenAllSourcesFailButNotOnEmptySuccess() async {
        let (defaults, suiteName) = makeDefaults("home-rec-error")
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let feed = FeedPreferenceStore(defaults: defaults)
        let memory = UserMemoryStore(defaults: defaults, preferences: feed)
        feed.applyAccountScope("account-err")
        feed.isPersonalizationEnabled = false

        let failingVM = HomeViewModel(
            preferenceStore: feed,
            memoryStore: memory,
            comicsFetcher: { _ in ComicsList(docs: [], limit: 20, page: 1, pages: 1, total: 0) },
            rankFetcher: { _ in throw APIError.networkError(URLError(.timedOut)) }
        )
        await failingVM.loadComics(reset: true)
        XCTAssertNotNil(failingVM.errorMessage)

        let emptySuccessVM = HomeViewModel(
            preferenceStore: feed,
            memoryStore: memory,
            comicsFetcher: { _ in ComicsList(docs: [], limit: 20, page: 1, pages: 1, total: 0) },
            rankFetcher: { _ in ComicsList(docs: [], limit: 20, page: 1, pages: 1, total: 0) }
        )
        await emptySuccessVM.loadComics(reset: true)
        XCTAssertNil(emptySuccessVM.errorMessage)
        XCTAssertEqual(emptySuccessVM.currentPage, emptySuccessVM.totalPages)
    }

    func testPersonalizationDisabledAdvancesAcrossUntriedChartsAndStopsWithoutLooping() async {
        let (defaults, suiteName) = makeDefaults("home-rank-fallback-stop")
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let feed = FeedPreferenceStore(defaults: defaults)
        let memory = UserMemoryStore(defaults: defaults, preferences: feed)
        feed.applyAccountScope("account-ranks")
        feed.isPersonalizationEnabled = false

        actor RankServer {
            var calls: [ComicRankType] = []
            func fetch(_ type: ComicRankType) -> ComicsList {
                calls.append(type)
                // Every chart returns only "dup-1", forcing fallback to advance across untried charts.
                return ComicsList(
                    docs: [ComicSummary(id: "dup-1", title: "Dup")],
                    limit: 20,
                    page: 1,
                    pages: 1,
                    total: 1
                )
            }
            func requested() -> [ComicRankType] { calls }
        }
        let server = RankServer()

        let viewModel = HomeViewModel(
            preferenceStore: feed,
            memoryStore: memory,
            comicsFetcher: { _ in ComicsList(docs: [], limit: 20, page: 1, pages: 1, total: 0) },
            rankFetcher: { type in await server.fetch(type) }
        )

        // Batch 1 takes the first untried chart, gets dup-1, and leaves 2 charts untried.
        await viewModel.loadComics(reset: true)
        XCTAssertEqual(viewModel.comics.map(\.id), ["dup-1"])
        XCTAssertLessThan(viewModel.currentPage, viewModel.totalPages)

        // Batch 2 walks remaining untried charts, sees all duplicates, and stops cleanly.
        await viewModel.loadNextPage()
        let called = await server.requested()
        XCTAssertEqual(Set(called), Set(ComicRankType.allCases))
        XCTAssertEqual(called.count, 3)
        XCTAssertEqual(viewModel.currentPage, viewModel.totalPages)
    }
}
