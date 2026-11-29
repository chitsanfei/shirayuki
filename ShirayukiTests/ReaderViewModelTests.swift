import Foundation
import XCTest
@testable import Shirayuki

/// Verifies reader navigation, persistence, and chapter download state.
@MainActor
final class ReaderViewModelTests: XCTestCase {
    func testResolvedInitialChapterIndexPrefersChapterIdentityBeforeFallbackIndex() throws {
        let comic = try makeComic(id: "resume-comic")
        let chapters = [
            try makeChapter(uid: "uid-1", id: "chapter-1", title: "第1话", order: 1),
            try makeChapter(uid: "uid-2", id: "chapter-2", title: "第2话", order: 2),
            try makeChapter(uid: "uid-3", id: "chapter-3", title: "第3话", order: 3)
        ]

        let chapterIdViewModel = ReaderViewModel(
            comic: comic,
            initialChapters: chapters,
            initialChapterIndex: 0,
            initialChapterId: "chapter-2",
            initialChapterOrder: 3
        )
        XCTAssertEqual(chapterIdViewModel.resolvedInitialChapterIndex(in: chapters), 1)

        let chapterOrderViewModel = ReaderViewModel(
            comic: comic,
            initialChapters: chapters,
            initialChapterIndex: 0,
            initialChapterId: "missing-chapter",
            initialChapterOrder: 3
        )
        XCTAssertEqual(chapterOrderViewModel.resolvedInitialChapterIndex(in: chapters), 2)

        let fallbackIndexViewModel = ReaderViewModel(
            comic: comic,
            initialChapters: chapters,
            initialChapterIndex: 2
        )
        XCTAssertEqual(fallbackIndexViewModel.resolvedInitialChapterIndex(in: chapters), 2)
    }

    func testCancelOngoingWorkPersistsLatestProgressImmediately() throws {
        let comic = try makeComic(id: "persist-comic")
        let chapter = try makeChapter(uid: "uid-10", id: "chapter-10", title: "第10话", order: 10)
        let images = try (1...6).map { index in
            try makeImage(uid: "page-\(index)", path: "/comic/\(index).jpg")
        }

        defer {
            ReaderProgressStore.shared.clearProgress(for: comic.id)
        }
        ReaderProgressStore.shared.clearProgress(for: comic.id)

        let viewModel = ReaderViewModel(
            comic: comic,
            initialChapters: [chapter],
            initialChapterIndex: 0,
            initialChapterId: chapter.id,
            initialChapterOrder: chapter.order
        )
        viewModel.chapters = [chapter]
        viewModel.currentChapterIndex = 0
        viewModel.images = images
        viewModel.currentChapterTitle = chapter.title
        viewModel.currentPageIndex = 4

        viewModel.cancelOngoingWork()

        let progress = ReaderProgressStore.shared.progress(for: comic.id)
        XCTAssertEqual(progress?.chapterId, chapter.id)
        XCTAssertEqual(progress?.chapterTitle, chapter.title)
        XCTAssertEqual(progress?.chapterOrder, chapter.order)
        XCTAssertEqual(progress?.pageIndex, 4)
    }

    func testUnmeasuredTopEdgeIsNotAtTop() {
        XCTAssertFalse(
            ReaderVerticalEdgeMetrics(top: nil, bottom: nil).isAtTop(),
            "A missing top measurement means the sentinel is offscreen (mid-chapter)"
        )
        XCTAssertTrue(ReaderVerticalEdgeMetrics(top: 0, bottom: nil).isAtTop())
        XCTAssertTrue(ReaderVerticalEdgeMetrics(top: -8, bottom: nil).isAtTop())
        XCTAssertFalse(ReaderVerticalEdgeMetrics(top: -9, bottom: nil).isAtTop())
    }

    func testClosingDuringChapterSwipeKeepsDisplayedChapterProgress() async throws {
        let comic = try makeComic(id: "pending-chapter-comic")
        let chapterA = try makeChapter(uid: "uid-a", id: "chapter-a", title: "第1话", order: 1)
        let chapterB = try makeChapter(uid: "uid-b", id: "chapter-b", title: "第2话", order: 2)
        let imagesA = try (1...5).map { index in
            try makeImage(uid: "page-a-\(index)", path: "/a/\(index).jpg")
        }

        defer { ReaderProgressStore.shared.clearProgress(for: comic.id) }
        ReaderProgressStore.shared.clearProgress(for: comic.id)

        let viewModel = ReaderViewModel(
            comic: comic,
            initialChapters: [chapterA, chapterB],
            initialChapterIndex: 0,
            initialChapterId: chapterA.id,
            initialChapterOrder: chapterA.order
        )
        viewModel.chapters = [chapterA, chapterB]
        viewModel.currentChapterIndex = 0
        viewModel.images = imagesA
        viewModel.currentChapterTitle = chapterA.title
        viewModel.currentPageIndex = 3

        // Swipe to chapter B, then close the reader while it is still loading.
        viewModel.requestNextChapter()
        for _ in 0..<4 { await Task.yield() }

        XCTAssertEqual(
            viewModel.currentChapterIndex,
            0,
            "A pending swipe must not move the displayed chapter before its images load"
        )

        viewModel.cancelOngoingWork()

        XCTAssertEqual(viewModel.currentChapterIndex, 0)
        // Navigation started after close is refused outright.
        viewModel.requestNextChapter()
        await Task.yield()
        XCTAssertEqual(viewModel.currentChapterIndex, 0)

        let progress = ReaderProgressStore.shared.progress(for: comic.id)
        XCTAssertEqual(progress?.chapterId, chapterA.id)
        XCTAssertEqual(progress?.chapterTitle, chapterA.title)
        XCTAssertEqual(progress?.pageIndex, 3, "Progress must pair the displayed chapter with its own page")
    }

    func testLateChapterCompletionAfterCloseDoesNotOverwriteDisplayedProgress() async throws {
        let comic = try makeComic(id: "late-chapter-comic")
        let chapterA = try makeChapter(uid: "uid-late-a", id: "chapter-late-a", title: "第1话", order: 1)
        let chapterB = try makeChapter(uid: "uid-late-b", id: "chapter-late-b", title: "第2话", order: 2)
        let imagesA = try (1...4).map { try makeImage(uid: "late-a-\($0)", path: "/a/\($0).jpg") }
        let imagesB = try (1...3).map { try makeImage(uid: "late-b-\($0)", path: "/b/\($0).jpg") }

        defer { ReaderProgressStore.shared.clearProgress(for: comic.id) }
        ReaderProgressStore.shared.clearProgress(for: comic.id)

        let (fetchRequests, fetchContinuation) = AsyncStream<
            CheckedContinuation<([ChapterImage], String), Error>
        >.makeStream()
        var requestIterator = fetchRequests.makeAsyncIterator()

        let viewModel = ReaderViewModel(
            comic: comic,
            initialChapters: [chapterA, chapterB],
            initialChapterIndex: 0,
            initialChapterId: chapterA.id,
            initialChapterOrder: chapterA.order,
            chapterImagesFetcher: { _, _ in
                try await withCheckedThrowingContinuation { continuation in
                    fetchContinuation.yield(continuation)
                }
            }
        )
        viewModel.chapters = [chapterA, chapterB]
        viewModel.currentChapterIndex = 0
        viewModel.images = imagesA
        viewModel.currentChapterTitle = chapterA.title
        viewModel.currentPageIndex = 2

        // Start swiping to chapter B, suspend in flight, then close reader.
        viewModel.requestNextChapter()
        let pendingFetch = await requestIterator.next()
        viewModel.cancelOngoingWork()

        // Complete the suspended fetch after closing with Chapter B images.
        pendingFetch?.resume(returning: (imagesB, chapterB.title))
        fetchContinuation.finish()
        for _ in 0..<6 { await Task.yield() }

        XCTAssertEqual(viewModel.currentChapterIndex, 0)
        XCTAssertEqual(viewModel.currentChapterTitle, chapterA.title)
        XCTAssertEqual(viewModel.images.map(\.uid), imagesA.map(\.uid))
        XCTAssertEqual(viewModel.currentPageIndex, 2)

        let savedAfterClose = ReaderProgressStore.shared.progress(for: comic.id)
        XCTAssertEqual(savedAfterClose?.chapterId, chapterA.id)
        XCTAssertEqual(savedAfterClose?.chapterTitle, chapterA.title)
        XCTAssertEqual(savedAfterClose?.pageIndex, 2)

        // When the reader remains open, a successful chapter load commits B cleanly.
        let openViewModel = ReaderViewModel(
            comic: comic,
            initialChapters: [chapterA, chapterB],
            initialChapterIndex: 0,
            initialChapterId: chapterA.id,
            initialChapterOrder: chapterA.order,
            chapterImagesFetcher: { _, _ in (imagesB, chapterB.title) }
        )
        openViewModel.chapters = [chapterA, chapterB]
        openViewModel.currentChapterIndex = 0
        openViewModel.images = imagesA
        openViewModel.currentChapterTitle = chapterA.title
        openViewModel.currentPageIndex = 2

        await openViewModel.goNextChapter()
        XCTAssertEqual(openViewModel.currentChapterIndex, 1)
        XCTAssertEqual(openViewModel.currentChapterTitle, chapterB.title)
        XCTAssertEqual(openViewModel.currentPageIndex, 0)
        openViewModel.persistProgressNow()

        let committed = ReaderProgressStore.shared.progress(for: comic.id)
        XCTAssertEqual(committed?.chapterId, chapterB.id)
        XCTAssertEqual(committed?.pageIndex, 0)
    }

    func testApplyUserScrollPageUpdatesIndexWithoutScrollTarget() throws {
        let comic = try makeComic(id: "scroll-comic")
        let chapter = try makeChapter(uid: "uid-s", id: "chapter-s", title: "第1话", order: 1)
        let images = try (1...5).map { try makeImage(uid: "p\($0)", path: "/c/\($0).jpg") }

        let viewModel = ReaderViewModel(comic: comic, initialChapters: [chapter])
        viewModel.chapters = [chapter]
        viewModel.images = images
        viewModel.currentPageIndex = 0

        viewModel.applyUserScrollPage(3)
        XCTAssertEqual(viewModel.currentPageIndex, 3)
        // User scrolling must not schedule another programmatic scroll.
        XCTAssertNil(viewModel.scrollTargetPage)
    }

    func testConsumeScrollTargetPageClearsPendingTarget() throws {
        let comic = try makeComic(id: "consume-comic")
        let chapter = try makeChapter(uid: "uid-c", id: "chapter-c", title: "第1话", order: 1)
        let images = try (1...3).map { try makeImage(uid: "p\($0)", path: "/c/\($0).jpg") }

        let viewModel = ReaderViewModel(comic: comic, initialChapters: [chapter])
        viewModel.chapters = [chapter]
        viewModel.images = images
        viewModel.scrollTargetPage = 2

        viewModel.consumeScrollTargetPage()
        XCTAssertNil(viewModel.scrollTargetPage)
    }
    func testChapterDownloadStatePrioritizesActiveProgress() {
        let progress = OfflineDownloadProgress(completedImages: 2, totalImages: 5)

        XCTAssertEqual(
            ReaderViewModel.chapterDownloadState(
                chapterID: "chapter-1",
                offlineChapterIDs: ["chapter-1"],
                progress: progress
            ),
            .downloading(progress)
        )
        XCTAssertEqual(
            ReaderViewModel.chapterDownloadState(
                chapterID: "chapter-1",
                offlineChapterIDs: ["chapter-1"],
                progress: nil
            ),
            .downloaded
        )
        XCTAssertEqual(
            ReaderViewModel.chapterDownloadState(
                chapterID: "chapter-2",
                offlineChapterIDs: ["chapter-1"],
                progress: nil
            ),
            .notDownloaded
        )
    }

    func testChapterLoadDiscardedWhenTargetRemovedFromCatalogAndCommittedAtMovedIndex() async throws {
        let comic = try makeComic(id: "catalog-mutation-comic")
        let prologue = try makeChapter(uid: "uid-0", id: "chapter-0", title: "序章", order: 0)
        let chapterA = try makeChapter(uid: "uid-1", id: "chapter-1", title: "第1话", order: 1)
        let chapterB = try makeChapter(uid: "uid-2", id: "chapter-2", title: "第2话", order: 2)
        let imagesA = try (1...4).map { try makeImage(uid: "cat-a-\($0)", path: "/a/\($0).jpg") }
        let imagesB = try (1...3).map { try makeImage(uid: "cat-b-\($0)", path: "/b/\($0).jpg") }

        let (fetchRequests, fetchContinuations) = AsyncStream<
            CheckedContinuation<([ChapterImage], String), Error>
        >.makeStream()
        var requestIterator = fetchRequests.makeAsyncIterator()

        let viewModel = ReaderViewModel(
            comic: comic,
            initialChapters: [chapterA, chapterB],
            initialChapterIndex: 0,
            initialChapterId: chapterA.id,
            initialChapterOrder: chapterA.order,
            chapterImagesFetcher: { _, _ in
                try await withCheckedThrowingContinuation { continuation in
                    fetchContinuations.yield(continuation)
                }
            }
        )
        viewModel.chapters = [chapterA, chapterB]
        viewModel.currentChapterIndex = 0
        viewModel.images = imagesA
        viewModel.currentChapterTitle = chapterA.title
        viewModel.currentPageIndex = 2

        // Remove target chapter B while its images are still loading.
        let removedLoad = Task { await viewModel.goToChapter(1, startingPage: 0) }
        guard let removedContinuation = await requestIterator.next() else {
            return XCTFail("Expected chapter B image request")
        }
        viewModel.chapters = [chapterA]
        removedContinuation.resume(returning: (imagesB, chapterB.title))
        await removedLoad.value

        XCTAssertEqual(viewModel.currentChapterIndex, 0)
        XCTAssertEqual(viewModel.images.map(\.uid), imagesA.map(\.uid))
        XCTAssertEqual(viewModel.currentChapterTitle, chapterA.title)
        XCTAssertEqual(viewModel.currentPageIndex, 2)

        // When target chapter B shifts index in catalog while loading, commit at its new index.
        viewModel.chapters = [chapterA, chapterB]
        let movedLoad = Task { await viewModel.goToChapter(1, startingPage: 1) }
        guard let movedContinuation = await requestIterator.next() else {
            return XCTFail("Expected moved chapter B image request")
        }
        viewModel.chapters = [prologue, chapterA, chapterB]
        movedContinuation.resume(returning: (imagesB, chapterB.title))
        await movedLoad.value

        XCTAssertEqual(viewModel.currentChapterIndex, 2)
        XCTAssertEqual(viewModel.images.map(\.uid), imagesB.map(\.uid))
        XCTAssertEqual(viewModel.currentChapterTitle, chapterB.title)
        XCTAssertEqual(viewModel.currentPageIndex, 1)
    }

}

private func makeComic(id: String) throws -> ComicDetail {
    let data = Data(
        """
        {
          "_id": "\(id)",
          "_creator": {
            "_id": "creator-1",
            "gender": "",
            "name": "Creator",
            "exp": 0,
            "level": 0,
            "role": "",
            "characters": [],
            "title": ""
          },
          "title": "Test Comic",
          "description": "",
          "thumb": {
            "fileServer": "https://storage1.picacomic.com",
            "path": "/covers/test.jpg",
            "originalName": "test.jpg"
          },
          "author": "Author",
          "categories": [],
          "chineseTeam": "",
          "tags": [],
          "pagesCount": 10,
          "epsCount": 3,
          "finished": false,
          "updated_at": "2026-05-04",
          "created_at": "2026-05-01",
          "allowDownload": true,
          "allowComment": true,
          "totalLikes": 0,
          "totalViews": 0,
          "viewsCount": 0,
          "likesCount": 0,
          "commentsCount": 0,
          "isFavourite": false,
          "isLiked": false
        }
        """.utf8
    )
    return try JSONDecoder().decode(ComicDetail.self, from: data)
}

private func makeChapter(uid: String, id: String, title: String, order: Int) throws -> PicaChapter {
    let data = Data(
        """
        {
          "_id": "\(uid)",
          "id": "\(id)",
          "title": "\(title)",
          "order": \(order),
          "updated_at": "2026-05-04"
        }
        """.utf8
    )
    return try JSONDecoder().decode(PicaChapter.self, from: data)
}

private func makeImage(uid: String, path: String) throws -> ChapterImage {
    let data = Data(
        """
        {
          "_id": "\(uid)",
          "id": "\(uid)",
          "media": {
            "fileServer": "https://storage1.picacomic.com",
            "path": "\(path)",
            "originalName": "page.jpg"
          }
        }
        """.utf8
    )
    return try JSONDecoder().decode(ChapterImage.self, from: data)
}
