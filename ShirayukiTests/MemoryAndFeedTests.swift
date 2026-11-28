import XCTest
@testable import Shirayuki

/// Covers the memory profile parser, the three-tab shell, and the chat routing
/// additions introduced by the v0.1.0 refactor.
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

    @MainActor
    func testHomeStartsWithRecommendedThenLatest() {
        XCTAssertEqual(
            HomeDisplayMode.allCases,
            [.recommended, .latest, .daily, .weekly, .monthly]
        )
        XCTAssertEqual(HomeViewModel().selectedMode, .recommended)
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
}