import XCTest
@testable import Shirayuki

/// Verifies that recommendation batches advance the server page for each
/// eligible tag instead of re-requesting page 1, and that comics already on
/// screen stay filtered out.
final class HomeRecommendationPaginationTests: XCTestCase {
    private func comic(_ id: String) -> ComicSummary {
        ComicSummary(id: id, title: "Comic \(id)")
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

    func testEmptyRankFallbackKeepsUnprobedTagPagesReachable() {
        XCTAssertEqual(HomeViewModel.recommendedBatchLimit(
            page: 1, maximumBatches: 24, foundComics: false, hasUnexhaustedTags: true
        ), 2)
        XCTAssertEqual(HomeViewModel.recommendedBatchLimit(
            page: 2, maximumBatches: 24, foundComics: false, hasUnexhaustedTags: false
        ), 2)
        XCTAssertEqual(HomeViewModel.recommendedBatchLimit(
            page: 24, maximumBatches: 24, foundComics: false, hasUnexhaustedTags: true
        ), 24)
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
}
