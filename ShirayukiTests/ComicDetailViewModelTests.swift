import XCTest
@testable import Shirayuki

/// Verifies partial offline chapter state in comic details.
final class ComicDetailViewModelTests: XCTestCase {
    func testOfflineChapterStateSupportsPartialComicDownloads() {
        let chapters = [
            PicaChapter(uid: "uid-1", title: "第1话", order: 1, id: "chapter-1"),
            PicaChapter(uid: "uid-2", title: "第2话", order: 2, id: "chapter-2")
        ]
        let partialIDs = ComicDetailViewModel.offlineChapterIDs(
            in: makeRecord(chapters: [chapters[0]])
        )

        XCTAssertEqual(partialIDs, ["chapter-1"])
        XCTAssertFalse(
            ComicDetailViewModel.isFullyOffline(
                chapters: chapters,
                offlineChapterIDs: partialIDs
            )
        )

        let completeIDs = ComicDetailViewModel.offlineChapterIDs(
            in: makeRecord(chapters: chapters)
        )
        XCTAssertTrue(
            ComicDetailViewModel.isFullyOffline(
                chapters: chapters,
                offlineChapterIDs: completeIDs
            )
        )
    }

    @MainActor
    func testToggleFavoriteAndLikeDiscardCrossSessionCompletions() async throws {
        let suiteName = "detail-session-toggle-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let feed = FeedPreferenceStore(defaults: defaults)
        let memory = UserMemoryStore(defaults: defaults, preferences: feed)
        let appState = AppState(
            forTestingWithInitialToken: "token-a",
            memoryStore: memory,
            preferenceStore: feed,
            login: { username, _ in "token-\(username)" },
            fetchProfile: { UserProfileResponse(user: UserProfile(id: "account-b", name: "User B")) }
        )

        try await withSuspendedCallGate { (actionGate: SuspendedCallGate<(String, UInt64), ActionResponse>) in
            let detailVM = ComicDetailViewModel(
                comicId: "comic-1",
                appState: appState,
                preferences: feed,
                likeAction: { id, gen in try await actionGate.suspend(input: ("like:\(id)", gen)) },
                favoriteAction: { id, gen in try await actionGate.suspend(input: ("fav:\(id)", gen)) }
            )

            let likeTask = Task { await detailVM.toggleLike() }
            guard let likeCall = await actionGate.nextCall(description: "detail like request") else {
                likeTask.cancel()
                return
            }
            XCTAssertEqual(likeCall.input.1, 1)

            let favTask = Task { await detailVM.toggleFavorite() }
            guard let favCall = await actionGate.nextCall(description: "detail favorite request") else {
                likeCall.continuation.resume(throwing: CancellationError())
                likeTask.cancel()
                favTask.cancel()
                return
            }
            XCTAssertEqual(favCall.input.1, 1)

            try await appState.login(username: "account-b", password: "pw")

            likeCall.continuation.resume(returning: ActionResponse(action: "like"))
            favCall.continuation.resume(returning: ActionResponse(action: "favourite"))
            await likeTask.value
            await favTask.value

            XCTAssertFalse(detailVM.isLiked)
            XCTAssertFalse(detailVM.isFavorited)
            XCTAssertFalse(feed.isFavorited("comic-1"))
            XCTAssertEqual(feed.interactionCount(.favorite), 0)
        }
    }

    private func makeRecord(chapters: [PicaChapter]) -> OfflineComicRecord {
        OfflineComicRecord(
            id: "offline-state-comic",
            title: "Test Comic",
            thumbURL: "",
            createdAt: "",
            updatedAt: "",
            downloadedAt: Date(),
            quality: .original,
            chapters: chapters.map {
                OfflineChapterRecord(
                    id: $0.id,
                    title: $0.title,
                    order: $0.order,
                    quality: .original,
                    images: []
                )
            }
        )
    }
}
