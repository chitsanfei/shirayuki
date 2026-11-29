import XCTest
import CoreGraphics
import ImageIO
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
@testable import Shirayuki

/// Covers the memory profile parser, the three-tab shell, and the chat routing
/// additions introduced by the v0.1.0 refactor.
@MainActor
final class MemoryAndFeedTests: XCTestCase {
    func testMemoryProfileParsesFencedJSONAndSanitizesTags() {
        let text = """
        Here you go:
        ```json
        {"summary":"喜欢慢节奏的日常与细腻画风。","liked_tags":["日常","治愈","日常","  "],"disliked_tags":["血腥"]}
        ```
        """
        let profile = UserMemoryStore.decodeProfile(
            from: text,
            model: "deepseek-chat",
            fallbackLikes: [],
            fallbackDislikes: []
        )

        XCTAssertEqual(profile?.summary, "喜欢慢节奏的日常与细腻画风。")
        XCTAssertEqual(profile?.likedTags, ["日常", "治愈"])
        XCTAssertEqual(profile?.dislikedTags, ["血腥"])
        XCTAssertEqual(profile?.model, "deepseek-chat")
        XCTAssertTrue(profile?.isAIGenerated == true)
    }

    func testMemoryProfileRejectsUnusablePayload() {
        XCTAssertNil(
            UserMemoryStore.decodeProfile(
                from: "not a profile",
                model: "m",
                fallbackLikes: [],
                fallbackDislikes: []
            )
        )
    }

    func testMemoryProfileFallsBackToExistingLikesWhenKeysAreMissing() {
        let profile = UserMemoryStore.decodeProfile(
            from: #"{"summary":"短篇恐怖与悬疑。"}"#,
            model: "m",
            fallbackLikes: ["悬疑", "短篇"],
            fallbackDislikes: ["恋爱"]
        )

        XCTAssertEqual(profile?.likedTags, ["悬疑", "短篇"])
        XCTAssertEqual(profile?.dislikedTags, ["恋爱"])
    }

    @MainActor
    func testAutoPreviewUsesFivePagesAndExpectedIntervals() {
        XCTAssertEqual(FeedAutoPreviewStore.maximumPageCount, 5)
        XCTAssertEqual(
            FeedAutoPreviewInterval.allCases.map(\.seconds),
            [2, 3, 5, 8]
        )
    }

    func testPromptLanguageNamesAreStable() {
        XCTAssertEqual(AppLanguage.simplifiedChinese.promptName, "Simplified Chinese")
        XCTAssertEqual(AppLanguage.traditionalChinese.promptName, "Traditional Chinese")
        XCTAssertEqual(AppLanguage.english.promptName, "English")
        XCTAssertEqual(AppLanguage.japanese.promptName, "Japanese")
    }

    func testFeedMemoryBiasNormalizesAndMatches() {
        let bias = FeedMemoryBias(
            likedTags: [FeedMemoryBias.normalize("  治愈 ")],
            dislikedTags: [FeedMemoryBias.normalize("Gore")],
            strength: 0.6
        )

        XCTAssertTrue(bias.containsLiked("治愈"))
        XCTAssertTrue(bias.containsDisliked("gore"))
        XCTAssertFalse(bias.containsLiked("猎奇"))
    }

    func testAgentSearchResultsParseIntoClickableRows() {
        let content = """
        comicID=comic-1; title=白天的猫; author=作者A; chapterCount=12; finished=false
        comicID=comic-2; title=夜航; author=作者B; chapterCount=3; finished=true
        """
        let rows = AgentSearchResultRow.parse(content)

        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows.first?.comicID, "comic-1")
        XCTAssertEqual(rows.first?.title, "白天的猫")
        XCTAssertEqual(rows.last?.chapterCount, 3)
    }

    @MainActor
    func testShellHasThreePrimaryTabs() {
        XCTAssertEqual(AppTab.allCases, [.home, .chat, .profile])
        XCTAssertEqual(AppTab.allCases.map(\.rawValue), ["home", "chat", "profile"])
    }

    func testHomeStartsWithRecommendedThenLatest() {
        XCTAssertEqual(
            HomeDisplayMode.allCases,
            [.recommended, .latest, .daily, .weekly, .monthly]
        )
        let viewModel = HomeViewModel()
        XCTAssertEqual(viewModel.selectedMode, .recommended)
        XCTAssertEqual(HomeDisplayMode.recommended.rawValue, "recommended")
        XCTAssertEqual(HomeDisplayMode.latest.rawValue, "latest")
    }

    @MainActor
    func testChatRouteCarriesPromptAndTabRequest() {
        let coordinator = AppNavigationCoordinator.shared
        coordinator.resetForTesting()
        defer { coordinator.resetForTesting() }

        coordinator.routeToChat(prompt: "  推荐一部治愈漫画  ")

        XCTAssertEqual(coordinator.consumeRequestedTab(), .chat)
        XCTAssertEqual(coordinator.consumePendingChatPrompt(), "推荐一部治愈漫画")
        XCTAssertNil(coordinator.consumePendingChatPrompt())
    }

    @MainActor
    func testGridLayoutDefinesConsistentAdaptiveProportions() {
        XCTAssertEqual(ComicGridLayout.coverAspectRatio, 0.75, accuracy: 0.0001)
        XCTAssertEqual(ComicGridLayout.horizontalPadding, 18)
        XCTAssertEqual(ComicGridLayout.columns.count, 1)
        XCTAssertEqual(ComicGridLayout.categoryColumns.count, 1)
    }

    #if DEBUG
    func testImageLoaderDecodePreservesAspectRatioWithoutDistortion() {
        let cases: [(width: Int, height: Int, expectedRatio: Double)] = [
            (600, 900, 600.0 / 900.0),
            (800, 800, 1.0),
            (1_200, 800, 1_200.0 / 800.0)
        ]

        for entry in cases {
            let data = HomeUITestFixtures.makeTestPNGData(width: entry.width, height: entry.height)
            XCTAssertFalse(data.isEmpty)

            guard let fullImage = ImageLoader.decodeImage(data, maximumPixelDimension: 1_024),
                  let thumbImage = ImageLoader.decodeImage(data, maximumPixelDimension: 500) else {
                XCTFail("Expected PNG test data to decode for \(entry.width)x\(entry.height)")
                continue
            }

            let fullRatio = Double(fullImage.width) / Double(fullImage.height)
            let thumbRatio = Double(thumbImage.width) / Double(thumbImage.height)
            XCTAssertEqual(fullRatio, entry.expectedRatio, accuracy: 0.02)
            XCTAssertEqual(thumbRatio, entry.expectedRatio, accuracy: 0.02)
        }
    }
    #endif

    @MainActor
    func testAppIconTokensProvideConsistentHeaderAndActionDimensions() {
        XCTAssertEqual(AppIconTokens.headerBrandSize, 44)
        XCTAssertEqual(AppIconTokens.headerActionButtonSize, 40)
        XCTAssertEqual(AppIconTokens.scaledAssetSize(for: AppIconTokens.headerActionButtonSize), 18, accuracy: 0.01)
        XCTAssertEqual(AppIconTokens.scaledGlyphSize(for: AppIconTokens.headerActionButtonSize), 16, accuracy: 0.01)
        XCTAssertLessThan(AppIconTokens.compactHeaderRowHeight, AppIconTokens.headerRowHeight)
    }

    func testReaderZoomMathPinsPinchCentroidAndResetsBelowOne() {
        let container = CGSize(width: 400, height: 800)
        let center = CGPoint(x: container.width / 2, y: container.height / 2)
        let anchor1 = CGPoint(x: 40, y: 60)

        let pinch1 = ReaderZoomState.anchoredPinch(
            baseScale: 1.0,
            baseOffset: .zero,
            magnification: 2.2,
            anchorPoint: anchor1,
            in: container
        )
        XCTAssertEqual(pinch1.scale, 2.2, accuracy: 0.001)
        XCTAssertGreaterThan(pinch1.offset.width, 0)
        XCTAssertGreaterThan(pinch1.offset.height, 0)

        // The original unscaled point `anchor1` must remain at `anchor1` on screen.
        let screenAfterPinch1 = CGPoint(
            x: center.x + pinch1.scale * (anchor1.x - center.x) + pinch1.offset.width,
            y: center.y + pinch1.scale * (anchor1.y - center.y) + pinch1.offset.height
        )
        XCTAssertEqual(screenAfterPinch1.x, anchor1.x, accuracy: 0.01)
        XCTAssertEqual(screenAfterPinch1.y, anchor1.y, accuracy: 0.01)

        // Chained pinch at a new anchor (bottom-right) must hold THAT anchor steady.
        let anchor2 = CGPoint(x: 320, y: 640)
        let imagePointUnderAnchor2 = CGPoint(
            x: center.x + (anchor2.x - center.x - pinch1.offset.width) / pinch1.scale,
            y: center.y + (anchor2.y - center.y - pinch1.offset.height) / pinch1.scale
        )
        let pinch2 = ReaderZoomState.anchoredPinch(
            baseScale: pinch1.scale,
            baseOffset: pinch1.offset,
            magnification: 3.4 / 2.2,
            anchorPoint: anchor2,
            in: container
        )
        let screenAfterPinch2 = CGPoint(
            x: center.x + pinch2.scale * (imagePointUnderAnchor2.x - center.x) + pinch2.offset.width,
            y: center.y + pinch2.scale * (imagePointUnderAnchor2.y - center.y) + pinch2.offset.height
        )
        XCTAssertEqual(screenAfterPinch2.x, anchor2.x, accuracy: 0.01)
        XCTAssertEqual(screenAfterPinch2.y, anchor2.y, accuracy: 0.01)

        // Settling below 1x snaps back cleanly to 1.0x centered.
        let settled = ReaderZoomState.settled(
            scale: 0.92,
            offset: CGSize(width: 48, height: 64),
            in: container
        )
        XCTAssertEqual(settled, ReaderZoomState(scale: 1.0, offset: .zero))

        // Off-center double tap zooms toward tap point rather than dead center.
        let doubleTap = ReaderZoomState.toggledDoubleTap(
            current: ReaderZoomState(),
            tapPoint: CGPoint(x: 60, y: 120),
            in: container
        )
        XCTAssertEqual(doubleTap.scale, ReaderZoomState.doubleTapScale, accuracy: 0.001)
        XCTAssertGreaterThan(doubleTap.offset.width, 0)
        XCTAssertGreaterThan(doubleTap.offset.height, 0)
    }

    func testBrandHeaderIllustrationPNGsHaveTransparentCorners() throws {
        let assets = [
            ("BrandTabHome", "brandtabhome"),
            ("BrandTabChat", "brandtabchat"),
            ("BrandTabProfile", "brandtabprofile"),
            ("BrandChatHero", "brandchathero")
        ]

        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        for (setName, base) in assets {
            let pngURL = repoRoot
                .appendingPathComponent("Shirayuki/Assets.xcassets/\(setName).imageset/\(base).png")

            let bundledCGImage: CGImage?
            #if canImport(UIKit)
            bundledCGImage = UIImage(named: setName)?.cgImage
            #elseif canImport(AppKit)
            bundledCGImage = NSImage(named: setName)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
            #else
            bundledCGImage = nil
            #endif

            let cgImage: CGImage?
            if let bundledCGImage {
                cgImage = bundledCGImage
            } else if FileManager.default.fileExists(atPath: pngURL.path),
                      let src = CGImageSourceCreateWithURL(pngURL as CFURL, nil) {
                cgImage = CGImageSourceCreateImageAtIndex(src, 0, nil)
            } else {
                cgImage = nil
            }

            let image = try XCTUnwrap(cgImage, "Missing image asset \(setName)")
            let width = image.width
            let height = image.height
            var rgba = [UInt8](repeating: 0, count: width * height * 4)
            let context = try XCTUnwrap(
                CGContext(
                    data: &rgba,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: width * 4,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                )
            )
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

            for (x, y) in [(0, 0), (width - 1, 0), (0, height - 1), (width - 1, height - 1)] {
                let alpha = rgba[(y * width + x) * 4 + 3]
                XCTAssertEqual(alpha, 0, "\(setName) corner (\(x),\(y)) should be transparent")
            }

            let centerAlpha = rgba[((height / 2) * width + (width / 2)) * 4 + 3]
            XCTAssertGreaterThan(centerAlpha, 200, "\(setName) center artwork should be opaque")
        }
    }

    func testFloatingAgentContextAllowlistMatchesProductSpec() {
        for mode in [HomeDisplayMode.latest, .daily, .weekly, .monthly] {
            XCTAssertTrue(
                AgentPageContext.tab("home.grid:\(mode.rawValue)").allowsFloatingAgent,
                "Expected floating agent on home grid mode \(mode.rawValue)"
            )
        }
        XCTAssertTrue(AgentPageContext.tab("categories").allowsFloatingAgent)
        XCTAssertTrue(AgentPageContext.tab("browser:cat-1").allowsFloatingAgent)
        XCTAssertTrue(AgentPageContext.detail(comicID: "comic-1").allowsFloatingAgent)
        XCTAssertTrue(
            AgentPageContext.reader(comicID: "comic-1", chapterID: "ch-1", pageIndex: 0)
                .allowsFloatingAgent
        )

        XCTAssertFalse(AgentPageContext.tab(AppTab.home.rawValue).allowsFloatingAgent)
        XCTAssertFalse(AgentPageContext.tab(AppTab.chat.rawValue).allowsFloatingAgent)
        XCTAssertFalse(AgentPageContext.tab(AppTab.profile.rawValue).allowsFloatingAgent)
        XCTAssertFalse(AgentPageContext.login.allowsFloatingAgent)
        XCTAssertFalse(AgentPageContext.failed.allowsFloatingAgent)
        XCTAssertFalse(AgentPageContext.startup(.preparing).allowsFloatingAgent)
        XCTAssertFalse(AgentPageContext.offlineLibrary.allowsFloatingAgent)
        XCTAssertFalse(
            AgentPageContext.nonSettingsSheet(
                parent: .tab(AppTab.home.rawValue),
                kind: "readerLaunch"
            ).allowsFloatingAgent
        )
    }

    func testReconcileFavoriteAndServerToggleOutcome() {
        let suiteName = "feed-reconcile-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = FeedPreferenceStore(defaults: defaults)
        store.applyAccountScope("account-fav")
        let comic = ComicSummary(id: "comic-stale", title: "Stale Local", tags: ["治愈"])

        // Local favorite cache missed this comic before, or retained an unfavorited comic.
        store.reconcileFavorite(comicID: comic.id, isFavorited: true)
        XCTAssertTrue(store.isFavorited(comic.id))
        XCTAssertTrue(store.tagWeights.isEmpty, "Reconciliation must not inflate tag weights")
        XCTAssertEqual(store.interactionCount(.favorite), 0)

        store.reconcileFavorite(comicID: comic.id, isFavorited: false)
        XCTAssertFalse(store.isFavorited(comic.id))

        XCTAssertTrue(
            HomeRecommendedFeedView.resolvedFavoriteToggleOutcome(
                action: "favourite",
                wasFavorited: false
            )
        )
        XCTAssertFalse(
            HomeRecommendedFeedView.resolvedFavoriteToggleOutcome(
                action: "un_favourite",
                wasFavorited: true
            )
        )
        XCTAssertTrue(
            HomeRecommendedFeedView.resolvedFavoriteToggleOutcome(
                action: "",
                wasFavorited: false
            )
        )
        XCTAssertFalse(
            HomeRecommendedFeedView.resolvedFavoriteToggleOutcome(
                action: "",
                wasFavorited: true
            )
        )
    }

    func testBackgroundFavoriteReconcileStartedBeforeToggleIsDiscarded() async {
        let suiteName = "feed-reconcile-race-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let feed = FeedPreferenceStore(defaults: defaults)
        let memory = UserMemoryStore(defaults: defaults, preferences: feed)
        let appState = AppState(
            forTestingWithInitialToken: "token-a",
            memoryStore: memory,
            preferenceStore: feed,
            fetchProfile: { UserProfileResponse(user: UserProfile(id: "account-a", name: "User A")) }
        )
        await appState.loadUserProfile()

        await withSuspendedCallGate { (detailGate: SuspendedCallGate<(String, UInt64), ComicDetail>) in
            let controller = FeedFavoriteController(
                appState: appState,
                preferences: feed,
                detailFetcher: { comicID, generation in
                    try await detailGate.suspend(input: (comicID, generation))
                },
                favoriteToggler: { _, _ in ActionResponse(action: "favourite") }
            )

            // Start a background reconcile read that observes stale unfavorited state.
            let reconcileTask = Task {
                await controller.reconcileIfNeeded(comicID: "comic-1", debounceNanoseconds: 0)
            }
            guard let staleReadCall = await detailGate.nextCall(description: "background detail fetch") else {
                reconcileTask.cancel()
                return
            }

            // User toggles favorite on comic-1 and completes before the background read resumes.
            let toggleTask = Task {
                await controller.toggleFavorite(ComicSummary(id: "comic-1", title: "C1", tags: ["治愈"]))
            }
            guard let toggleDetailCall = await detailGate.nextCall(description: "toggle preflight detail fetch") else {
                staleReadCall.continuation.resume(throwing: CancellationError())
                reconcileTask.cancel()
                toggleTask.cancel()
                return
            }
            toggleDetailCall.continuation.resume(returning: ComicDetail(id: "comic-1", title: "C1", isFavourite: false))
            let toggleOutcome = await toggleTask.value
            XCTAssertEqual(toggleOutcome, .favorited)
            XCTAssertTrue(feed.isFavorited("comic-1"))
            XCTAssertFalse(controller.isBusy("comic-1"))

            // Even though the comic is no longer busy, the earlier background read
            // carries a stale revision and must not revert the heart back to false.
            staleReadCall.continuation.resume(returning: ComicDetail(id: "comic-1", title: "C1", isFavourite: false))
            let appliedStaleRead = await reconcileTask.value
            XCTAssertFalse(appliedStaleRead)
            XCTAssertTrue(feed.isFavorited("comic-1"))
        }
    }

    func testFavoriteToggleBindsToOriginatingSessionAcrossAccountSwitchAndRelogin() async throws {
        let suiteName = "feed-toggle-session-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let feed = FeedPreferenceStore(defaults: defaults)
        let memory = UserMemoryStore(defaults: defaults, preferences: feed)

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

        try await withSuspendedCallGate { (detailGate: SuspendedCallGate<(String, UInt64), ComicDetail>) in
            try await withSuspendedCallGate { (toggleGate: SuspendedCallGate<(String, UInt64), ActionResponse>) in
                let controller = FeedFavoriteController(
                    appState: appState,
                    preferences: feed,
                    detailFetcher: { comicID, generation in
                        try await detailGate.suspend(input: (comicID, generation))
                    },
                    favoriteToggler: { comicID, generation in
                        try await toggleGate.suspend(input: (comicID, generation))
                    }
                )

                // Case 1: Account A starts a toggle, Account B signs in before A's detail returns.
                let crossAccountTask = Task {
                    await controller.toggleFavorite(ComicSummary(id: "comic-a", title: "A", tags: ["猎奇"]))
                }
                guard let detailA = await detailGate.nextCall(description: "detail request in session A") else {
                    crossAccountTask.cancel()
                    return
                }

                try await appState.login(username: "account-b", password: "pw")
                XCTAssertEqual(appState.userProfile?.user.id, "account-b")

                detailA.continuation.resume(returning: ComicDetail(id: "comic-a", title: "A", isFavourite: true))
                let crossAccountOutcome = await crossAccountTask.value
                XCTAssertEqual(crossAccountOutcome, .discarded)
                XCTAssertFalse(feed.isFavorited("comic-a"), "A's detail response must not pollute B's favorites")

                // Case 2: Re-login as the SAME account after favorite POST is in flight.
                let expectedSessionBeforeRelogin = appState.sessionGeneration
                let reloginTask = Task {
                    await controller.toggleFavorite(ComicSummary(id: "comic-b", title: "B", tags: ["治愈"]))
                }
                guard let detailB1 = await detailGate.nextCall(description: "detail request before re-login") else {
                    reloginTask.cancel()
                    return
                }
                detailB1.continuation.resume(returning: ComicDetail(id: "comic-b", title: "B", isFavourite: false))
                guard let toggleB1 = await toggleGate.nextCall(description: "toggle request before re-login") else {
                    reloginTask.cancel()
                    return
                }
                XCTAssertEqual(toggleB1.input.1, expectedSessionBeforeRelogin)

                appState.logout()
                try await appState.login(username: "account-b", password: "pw")

                toggleB1.continuation.resume(returning: ActionResponse(action: "favourite"))
                let reloginOutcome = await reloginTask.value
                XCTAssertEqual(reloginOutcome, .discarded)
                XCTAssertEqual(feed.interactionCount(.favorite), 0)
            }
        }
    }

    func testFavoriteControllerClearsReconcileCacheOnAccountBindAndReconcilesAfterFailedToggle() async throws {
        let suiteName = "feed-reconcile-recover-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let feed = FeedPreferenceStore(defaults: defaults)
        let memory = UserMemoryStore(defaults: defaults, preferences: feed)

        actor ServerFavoriteState {
            private var favorited = false
            private var detailFetchCount = 0
            private var toggleCallCount = 0
            private var detailGenerations: [UInt64] = []
            private var toggleGeneration: UInt64?

            func fetchDetail(generation: UInt64) -> Bool {
                detailFetchCount += 1
                detailGenerations.append(generation)
                return favorited
            }

            func applyToggleAndFail(generation: UInt64) throws -> ActionResponse {
                toggleCallCount += 1
                toggleGeneration = generation
                // Simulate the server applying the toggle even though the client receives an error.
                favorited = true
                throw URLError(.networkConnectionLost)
            }

            func stats() -> (detailCount: Int, toggleCount: Int, detailGenerations: [UInt64], toggleGeneration: UInt64?) {
                (detailFetchCount, toggleCallCount, detailGenerations, toggleGeneration)
            }
        }
        let serverState = ServerFavoriteState()

        let appState = AppState(
            forTestingWithInitialToken: "token-a",
            memoryStore: memory,
            preferenceStore: feed,
            fetchProfile: { UserProfileResponse(user: UserProfile(id: "account-a", name: "User A")) }
        )

        let controller = FeedFavoriteController(
            appState: appState,
            preferences: feed,
            detailFetcher: { id, generation in
                let isFavorited = await serverState.fetchDetail(generation: generation)
                return ComicDetail(id: id, title: "Comic", isFavourite: isFavorited)
            },
            favoriteToggler: { _, generation in
                try await serverState.applyToggleAndFail(generation: generation)
            }
        )

        // Pre-bind reconcile runs while userProfile is nil, then account-a binds within the same sessionGeneration.
        let didPreBindReconcile = await controller.reconcileIfNeeded(comicID: "comic-1", debounceNanoseconds: 0)
        XCTAssertTrue(didPreBindReconcile)
        XCTAssertTrue(controller.reconciledComicIDs.contains("comic-1"))

        await appState.loadUserProfile()
        await waitUntil(description: "controller clears pre-bind reconciled cache after account binds") {
            !controller.reconciledComicIDs.contains("comic-1")
        }

        // After account-a binds, reconciling the same comic re-fetches from the server for account-a.
        let didPostBindReconcile = await controller.reconcileIfNeeded(comicID: "comic-1", debounceNanoseconds: 0)
        XCTAssertTrue(didPostBindReconcile)
        XCTAssertTrue(controller.reconciledComicIDs.contains("comic-1"))
        let beforeToggle = await serverState.stats()
        XCTAssertEqual(beforeToggle.detailCount, 2)

        // Toggle fails after server mutation; local state must invalidate reconciled cache and re-fetch server GET.
        let failedOutcome = await controller.toggleFavorite(ComicSummary(id: "comic-1", title: "C1", tags: ["治愈"]))
        XCTAssertEqual(failedOutcome, .failed)
        await controller.waitForPendingRecoveryForTesting(comicID: "comic-1")

        let afterToggle = await serverState.stats()
        XCTAssertEqual(afterToggle.toggleCount, 1)
        XCTAssertEqual(afterToggle.toggleGeneration, appState.sessionGeneration)
        // Expected detail GETs: pre-bind (1) + post-bind (2) + toggle preflight (3) + post-failure recovery GET (4).
        XCTAssertEqual(afterToggle.detailCount, 4)
        XCTAssertEqual(afterToggle.detailGenerations, Array(repeating: appState.sessionGeneration, count: 4))
        XCTAssertTrue(feed.isFavorited("comic-1"))
        XCTAssertTrue(controller.reconciledComicIDs.contains("comic-1"))
    }

    func testSeedSkipsComicsLocallyUnfavoritedBeforeSeedCompletes() {
        let suiteName = "feed-seed-skip-unfav-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let feed = FeedPreferenceStore(defaults: defaults)
        feed.applyAccountScope("account-seed")
        let comicA = ComicSummary(id: "comic-a", title: "A", tags: ["治愈"])
        let comicB = ComicSummary(id: "comic-b", title: "B", tags: ["科幻"])

        // User unfavorites comic-a before the startup favorite seed returns.
        feed.markUnfavorite(comicID: comicA.id, tags: comicA.tags)
        feed.seed(from: [comicA, comicB])

        XCTAssertFalse(feed.isFavorited(comicA.id))
        XCTAssertTrue(feed.isFavorited(comicB.id))
        XCTAssertNil(feed.tagWeights["治愈"])
        XCTAssertGreaterThan(feed.tagWeights["科幻"] ?? 0, 0)
    }
}