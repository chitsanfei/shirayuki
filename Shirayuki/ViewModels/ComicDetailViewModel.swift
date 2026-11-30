import Foundation
import Combine

/// Download lifecycle displayed by the comic detail screen.
enum ComicDownloadState: Equatable {
    case idle
    case downloading(completedImages: Int, totalImages: Int)
    case completed
    case failed(String)
}

/// Coordinates comic metadata, chapter actions, and offline download state.
@MainActor
final class ComicDetailViewModel: ObservableViewModel {
    @Published var comic: ComicDetail?
    @Published var chapters: [PicaChapter] = []
    @Published var recommendations: [ComicSummary] = []
    @Published var readProgress: ReaderProgress?
    @Published var isLoading = false
    @Published var errorMessage: String?
    @Published var isLiked = false
    @Published var isFavorited = false
    @Published var downloadState: ComicDownloadState = .idle
    @Published var offlineRecord: OfflineComicRecord?
    
    let comicId: String
    /// Identifies the `loadDetail()` call that currently owns `isLoading`.
    private var activeLoadID: UUID?
    private let appState: AppState
    private let preferences: FeedPreferenceStore
    private let likeAction: @Sendable (String, UInt64) async throws -> ActionResponse
    private let favoriteAction: @Sendable (String, UInt64) async throws -> ActionResponse
    private var downloadTask: Task<Void, Never>?
    private var downloadJobID: String?
    
    init(
        comicId: String,
        appState: AppState? = nil,
        preferences: FeedPreferenceStore? = nil,
        likeAction: @escaping @Sendable (String, UInt64) async throws -> ActionResponse = { id, generation in
            try await PicaAPIService.shared.likeComic(id: id, generation: generation)
        },
        favoriteAction: @escaping @Sendable (String, UInt64) async throws -> ActionResponse = { id, generation in
            try await PicaAPIService.shared.favoriteComic(id: id, generation: generation)
        }
    ) {
        self.comicId = comicId
        self.appState = appState ?? .shared
        self.preferences = preferences ?? .shared
        self.likeAction = likeAction
        self.favoriteAction = favoriteAction
    }
    
    func loadDetail() async {
        let capturedGeneration = appState.isLoggedIn ? appState.sessionGeneration : nil
        let loadID = UUID()
        activeLoadID = loadID
        isLoading = true
        errorMessage = nil
        readProgress = ReaderProgressStore.shared.progress(for: comicId)
        defer {
            // Only the load that still owns `isLoading` may clear it, so a stale
            // exit cannot leave the screen stuck on a spinner after a session
            // change and cannot clear a newer load's flag either.
            if activeLoadID == loadID {
                isLoading = false
                activeLoadID = nil
            }
        }
        do {
            let detail = try await PicaAPIService.shared.fetchComicDetail(
                id: comicId,
                generation: capturedGeneration
            )
            guard capturedGeneration == nil || appState.sessionGeneration == capturedGeneration else { return }
            comic = detail
            isLiked = detail.isLiked
            isFavorited = detail.isFavourite

            async let chaptersTask: [PicaChapter] = PicaAPIService.shared.fetchChapters(id: comicId)
            async let recommendTask: [ComicSummary] = PicaAPIService.shared.fetchRecommendations(id: comicId)

            do {
                let chaptersResult = try await chaptersTask
                guard capturedGeneration == nil || appState.sessionGeneration == capturedGeneration else { return }
                chapters = chaptersResult.sorted { $0.order < $1.order }
            } catch {
                guard capturedGeneration == nil || appState.sessionGeneration == capturedGeneration else { return }
                chapters = []
                handleError(error)
            }

            do {
                let recs = try await recommendTask
                guard capturedGeneration == nil || appState.sessionGeneration == capturedGeneration else { return }
                recommendations = recs
            } catch {
                guard capturedGeneration == nil || appState.sessionGeneration == capturedGeneration else { return }
                recommendations = []
            }
            await refreshOfflineRecord()
        } catch {
            guard capturedGeneration == nil || appState.sessionGeneration == capturedGeneration else { return }
            comic = nil
            chapters = []
            recommendations = []
            handleError(error)
        }
    }

    func visibleRecommendations(for snapshot: BlockedWordSnapshot) -> [ComicSummary] {
        PicaAgentAdapters.visibleComics(recommendations, snapshot: snapshot)
    }

    func refreshReadProgress() {
        readProgress = ReaderProgressStore.shared.progress(for: comicId)
    }
    
    func toggleLike() async {
        guard appState.isLoggedIn else { return }
        let capturedGeneration = appState.sessionGeneration
        let capturedScope = appState.accountScope
        do {
            _ = try await likeAction(comicId, capturedGeneration)
            guard appState.isCurrentAuthenticatedSession(capturedGeneration),
                  capturedScope == nil || appState.accountScope == capturedScope else { return }
            isLiked.toggle()
            let tags = memoryTags
            preferences.recordTagSignal(
                .like,
                tags: tags,
                weight: isLiked ? 2 : -0.6,
                count: isLiked
            )
        } catch {
            guard appState.isCurrentAuthenticatedSession(capturedGeneration),
                  capturedScope == nil || appState.accountScope == capturedScope else { return }
            handleError(error)
        }
    }

    func toggleFavorite() async {
        guard appState.isLoggedIn else { return }
        let capturedGeneration = appState.sessionGeneration
        let capturedScope = appState.accountScope
        do {
            _ = try await favoriteAction(comicId, capturedGeneration)
            guard appState.isCurrentAuthenticatedSession(capturedGeneration),
                  capturedScope == nil || appState.accountScope == capturedScope else { return }
            isFavorited.toggle()
            if isFavorited {
                preferences.markFavorite(comicID: comicId, tags: memoryTags)
            } else {
                preferences.markUnfavorite(comicID: comicId, tags: memoryTags)
            }
        } catch {
            guard appState.isCurrentAuthenticatedSession(capturedGeneration),
                  capturedScope == nil || appState.accountScope == capturedScope else { return }
            handleError(error)
        }
    }

    private var memoryTags: [String] {
        guard let comic else { return [] }
        return comic.tags + comic.categories
    }

    func refreshOfflineRecord() async {
        offlineRecord = await OfflineComicStore.shared.record(for: comicId)
    }

    nonisolated static func offlineChapterIDs(in record: OfflineComicRecord?) -> Set<String> {
        Set(record?.chapters.map(\.id) ?? [])
    }

    nonisolated static func isFullyOffline(
        chapters: [PicaChapter],
        offlineChapterIDs: Set<String>
    ) -> Bool {
        !chapters.isEmpty && chapters.allSatisfy { offlineChapterIDs.contains($0.id) }
    }

    var offlineChapterIDs: Set<String> {
        Self.offlineChapterIDs(in: offlineRecord)
    }

    var isFullyOffline: Bool {
        Self.isFullyOffline(chapters: chapters, offlineChapterIDs: offlineChapterIDs)
    }

    func startDownload(quality: AppImageQuality, chapters selectedChapters: [PicaChapter]) {
        guard let comic, !selectedChapters.isEmpty else { return }
        if let previousJobID = downloadJobID {
            Task {
                try? await DownloadCoordinator.shared.cancel(jobID: previousJobID)
            }
        }
        downloadTask?.cancel()
        downloadState = .downloading(completedImages: 0, totalImages: 0)

        let request = DownloadRequest(
            comicID: comic.id,
            title: comic.title,
            thumbURL: comic.thumb.url,
            createdAt: comic.createdAt,
            updatedAt: comic.updatedAt,
            chapters: selectedChapters,
            quality: quality,
            allChapters: chapters,
            allowDownload: comic.allowDownload
        )
        downloadTask = Task { @MainActor [weak self] in
            do {
                let jobID = try await DownloadCoordinator.shared.start(request: request)
                guard let self else { return }
                self.downloadJobID = jobID
                let updates = await DownloadCoordinator.shared.updates(for: jobID)
                for await snapshot in updates {
                    guard !Task.isCancelled else { return }
                    switch snapshot.state {
                    case .queued, .downloading:
                        self.downloadState = .downloading(
                            completedImages: snapshot.completedImages,
                            totalImages: snapshot.totalImages
                        )
                    case .completed:
                        self.downloadState = .completed
                        self.downloadJobID = nil
                        await self.refreshOfflineRecord()
                        return
                    case .failed:
                        self.downloadState = .failed(snapshot.errorMessage ?? "download_failed")
                        self.downloadJobID = nil
                        await self.refreshOfflineRecord()
                        return
                    case .cancelled:
                        self.downloadJobID = nil
                        return
                    }
                }
            } catch is CancellationError {
            } catch {
                self?.downloadJobID = nil
                self?.downloadState = .failed("download_failed")
                await self?.refreshOfflineRecord()
            }
        }
    }
}
