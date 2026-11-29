import Foundation
import Combine
import SwiftUI

/// Layout direction used by the comic reader.
enum ReadMode: String, CaseIterable, Identifiable {
    case vertical = "vertical"
    case horizontal = "horizontal"
    
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .vertical: return AppLocalization.text("reader.mode.vertical")
        case .horizontal: return AppLocalization.text("reader.mode.horizontal")
        }
    }
}

/// Offline availability and active download state for one chapter.
nonisolated enum ReaderChapterDownloadState: Equatable, Sendable {
    case notDownloaded
    case downloading(OfflineDownloadProgress)
    case downloaded
}

/// Coordinates chapter loading, reading progress, preloading, and offline fallback.
@MainActor
final class ReaderViewModel: ObservableViewModel {
    @Published var comic: ComicDetail
    let offlineOnly: Bool
    @Published var chapters: [PicaChapter] = []
    @Published var currentChapterIndex: Int = 0
    @Published var images: [ChapterImage] = []
    @Published var currentPageIndex: Int = 0 {
        didSet {
            scheduleProgressPersistence()
        }
    }

    private var didRecordMemorySignal = false

    /// Sends one reading signal per reader session to the on-device memory.
    func recordMemorySignalIfNeeded() {
        guard !didRecordMemorySignal else { return }
        didRecordMemorySignal = true
        FeedPreferenceStore.shared.recordTagSignal(
            .read,
            tags: comic.tags + comic.categories,
            weight: 2.2
        )
    }

    /// Applies a user-driven page change without scheduling another programmatic scroll.
    func applyUserScrollPage(_ index: Int) {
        guard !images.isEmpty else { return }
        let clamped = min(max(index, 0), images.count - 1)
        if clamped != currentPageIndex {
            currentPageIndex = clamped
            preloadAdjacentImages()
            scheduleAutomaticDownloadIfNeeded()
        }
    }
    @Published var currentChapterTitle: String = ""
    @Published var readMode: ReadMode = .vertical {
        didSet {
            scrollTargetPage = currentPageIndex
            if readMode != oldValue {
                AppReaderSettingsStore.shared.setReadMode(readMode)
            }
        }
    }
    @Published var showToolbar = false
    @Published var showPageNumbers = true {
        didSet {
            if showPageNumbers != oldValue {
                AppReaderSettingsStore.shared.setShowPageNumbers(showPageNumbers)
            }
        }
    }
    @Published var isMenuLocked = false {
        didSet {
            if isMenuLocked != oldValue {
                AppReaderSettingsStore.shared.setMenuLocked(isMenuLocked)
            }
        }
    }
    @Published var imageQuality: AppImageQuality = AppImageQuality.stored {
        didSet {
            if imageQuality != oldValue {
                AppImageQualityStore.shared.setImageQuality(imageQuality)
            }
        }
    }
    @Published var isLoading = false
    @Published var errorMessage: String?
    @Published var isAutoTurning = false
    @Published var autoTurnInterval: Double = 5 {
        didSet {
            if autoTurnInterval != oldValue {
                AppReaderSettingsStore.shared.setAutoTurnInterval(autoTurnInterval)
            }
        }
    }
    @Published var scrollTargetPage: Int?
    @Published var offlineSourceMessage: String?
    @Published private(set) var offlineChapterIDs = Set<String>()
    @Published private(set) var chapterDownloadProgress: [String: OfflineDownloadProgress] = [:]
    
    var currentChapter: PicaChapter? {
        guard currentChapterIndex < chapters.count else { return nil }
        return chapters[currentChapterIndex]
    }

    nonisolated static func chapterDownloadState(
        chapterID: String,
        offlineChapterIDs: Set<String>,
        progress: OfflineDownloadProgress?
    ) -> ReaderChapterDownloadState {
        if let progress { return .downloading(progress) }
        return offlineChapterIDs.contains(chapterID) ? .downloaded : .notDownloaded
    }

    func chapterDownloadState(for chapter: PicaChapter) -> ReaderChapterDownloadState {
        Self.chapterDownloadState(
            chapterID: chapter.id,
            offlineChapterIDs: offlineChapterIDs,
            progress: chapterDownloadProgress[chapter.id]
        )
    }
    
    var isFirstChapter: Bool { currentChapterIndex == 0 }
    var isLastChapter: Bool { currentChapterIndex >= chapters.count - 1 }
    var isFirstPage: Bool { currentPageIndex == 0 }
    var isLastPage: Bool { currentPageIndex >= images.count - 1 }
    
    private var autoTurnTask: Task<Void, Never>?
    private var initialLoadTask: Task<Void, Never>?
    private var progressSaveTask: Task<Void, Never>?
    private var preloadTask: Task<Void, Never>?
    private var chapterCatalogRefreshTask: Task<Void, Never>?
    private var chapterNavigationTask: Task<Void, Never>?
    /// Identifies the chapter load that is allowed to publish its result.
    /// Closing the reader or starting a newer navigation invalidates older
    /// loads so a late success cannot replace the chapter on screen.
    private var chapterLoadGeneration = UUID()
    private var isClosed = false
    private var scheduledAutomaticDownloadChapterIDs = Set<String>()
    private let initialChapters: [PicaChapter]
    private let initialChapterIndex: Int
    private let initialChapterId: String?
    private let initialChapterOrder: Int?
    private let initialPageIndex: Int
    typealias ChapterImagesFetcher = @Sendable (String, Int) async throws -> ([ChapterImage], String)
    private let chapterImagesFetcher: ChapterImagesFetcher
    
    init(
        comic: ComicDetail,
        initialChapters: [PicaChapter] = [],
        initialChapterIndex: Int = 0,
        initialChapterId: String? = nil,
        initialChapterOrder: Int? = nil,
        initialPageIndex: Int = 0,
        offlineOnly: Bool = false,
        chapterImagesFetcher: ChapterImagesFetcher? = nil
    ) {
        self.comic = comic
        self.offlineOnly = offlineOnly
        self.readMode = AppReaderSettingsStore.shared.readMode
        self.showPageNumbers = AppReaderSettingsStore.shared.showPageNumbers
        self.isMenuLocked = AppReaderSettingsStore.shared.isMenuLocked
        self.autoTurnInterval = AppReaderSettingsStore.shared.autoTurnInterval
        self.initialChapters = initialChapters
        self.initialChapterIndex = initialChapterIndex
        self.initialChapterId = initialChapterId
        self.initialChapterOrder = initialChapterOrder
        self.initialPageIndex = initialPageIndex
        self.chapterImagesFetcher = chapterImagesFetcher ?? { id, order in
            try await PicaAPIService.shared.fetchChapterImages(id: id, order: order)
        }
    }

    // Deinitialization is nonisolated even for a MainActor class. Task.cancel()
    // is safe here and avoids capturing any other mutable actor state.
    deinit {
        autoTurnTask?.cancel()
        initialLoadTask?.cancel()
        progressSaveTask?.cancel()
        preloadTask?.cancel()
        chapterCatalogRefreshTask?.cancel()
        chapterNavigationTask?.cancel()
    }

    func startInitialLoadIfNeeded() {
        isClosed = false
        guard chapters.isEmpty || images.isEmpty else { return }
        initialLoadTask?.cancel()
        initialLoadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.loadChapters()
        }
    }

    func retryInitialLoad() {
        errorMessage = nil
        currentChapterTitle = ""
        images = []
        currentPageIndex = 0
        scrollTargetPage = nil
        startInitialLoadIfNeeded()
    }

    func cancelOngoingWork() {
        // Closing invalidates any in-flight chapter load: a swipe that resolves
        // after this point must not commit its chapter or persist its progress.
        isClosed = true
        chapterNavigationTask?.cancel()
        chapterNavigationTask = nil
        persistProgressNow()
        initialLoadTask?.cancel()
        initialLoadTask = nil
        progressSaveTask?.cancel()
        progressSaveTask = nil
        preloadTask?.cancel()
        preloadTask = nil
        chapterCatalogRefreshTask?.cancel()
        chapterCatalogRefreshTask = nil
        stopAutoTurn()
        isLoading = false
    }
    
    func loadChapters() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            let loadedChapters: [PicaChapter]
            if offlineOnly, !initialChapters.isEmpty {
                loadedChapters = initialChapters
                announceOfflineSource(.offline)
            } else if initialChapters.isEmpty {
                loadedChapters = try await PicaAPIService.shared.fetchChapters(id: comic.id)
            } else {
                loadedChapters = initialChapters
            }

            chapters = loadedChapters.sorted { $0.order < $1.order }
            await refreshOfflineChapterIDs()
            if !chapters.isEmpty {
                let startIndex = resolvedInitialChapterIndex(in: chapters)
                _ = await loadChapter(
                    at: startIndex,
                    startingPage: initialPageIndex,
                    shouldManageLoading: false
                )
            }
            if offlineOnly {
                chapterCatalogRefreshTask?.cancel()
                chapterCatalogRefreshTask = Task { @MainActor [weak self] in
                    await self?.refreshOfflineChapterCatalog()
                }
            }
        } catch is CancellationError {
            errorMessage = nil
        } catch {
            if (offlineOnly || !AppReaderSettingsStore.shared.ignoresOfflineContent),
               let record = await OfflineComicStore.shared.record(for: comic.id),
               !record.chapterCatalog.isEmpty {
                chapters = record.chapterCatalog
                offlineChapterIDs = Set(record.chapters.map(\.id))
                announceOfflineSource(.offline)
                let startIndex = resolvedInitialChapterIndex(in: chapters)
                _ = await loadChapter(
                    at: startIndex,
                    startingPage: initialPageIndex,
                    shouldManageLoading: false
                )
            } else {
                handleError(error)
            }
        }
    }

    @discardableResult
    private func loadChapterImages(
        chapter targetChapter: PicaChapter,
        startingPage: Int = 0,
        shouldManageLoading: Bool = true,
        generation: UUID
    ) async -> Bool {
        if shouldManageLoading {
            isLoading = true
        }
        errorMessage = nil
        defer {
            if shouldManageLoading, isClosed || chapterLoadGeneration == generation {
                isLoading = false
            }
        }

        if offlineOnly,
           let chapter = await OfflineComicStore.shared.offlineChapter(
               comicID: comic.id,
               chapterID: targetChapter.id,
               quality: AppImageQuality.stored
           ) {
            return commitLoadedChapter(
                targetChapter,
                images: chapter.images.map { ChapterImage(uid: $0.id, id: $0.id, offlineURL: $0.url) },
                title: chapter.title,
                startingPage: startingPage,
                source: .offline,
                generation: generation
            )
        }
        
        do {
            let (imgs, title) = try await chapterImagesFetcher(
                comic.id,
                targetChapter.order
            )
            let desiredQuality = AppImageQuality.stored
            let source: OfflineImageSource = (offlineOnly || !AppReaderSettingsStore.shared.ignoresOfflineContent)
                ? await OfflineComicStore.shared.source(
                    comicID: comic.id,
                    chapterID: targetChapter.id,
                    quality: desiredQuality,
                    expectedImageCount: imgs.count
                )
                : .none

            if source == .offline,
               let chapter = await OfflineComicStore.shared.offlineChapter(
                   comicID: comic.id,
                   chapterID: targetChapter.id,
                   quality: desiredQuality
               ) {
                return commitLoadedChapter(
                    targetChapter,
                    images: chapter.images.map { ChapterImage(uid: $0.id, id: $0.id, offlineURL: $0.url) },
                    title: chapter.title,
                    startingPage: startingPage,
                    source: .offline,
                    generation: generation
                )
            }
            return commitLoadedChapter(
                targetChapter,
                images: imgs,
                title: title,
                startingPage: startingPage,
                source: source == .online ? .online : .none,
                generation: generation
            )
        } catch is CancellationError {
            guard canCommitChapterLoad(generation) else { return false }
            errorMessage = nil
        } catch {
            if (offlineOnly || !AppReaderSettingsStore.shared.ignoresOfflineContent),
               let chapter = await OfflineComicStore.shared.offlineChapter(
                   comicID: comic.id,
                   chapterID: targetChapter.id,
                   quality: AppImageQuality.stored
               ) {
                return commitLoadedChapter(
                    targetChapter,
                    images: chapter.images.map { ChapterImage(uid: $0.id, id: $0.id, offlineURL: $0.url) },
                    title: chapter.title,
                    startingPage: startingPage,
                    source: .offline,
                    generation: generation
                )
            }
            guard canCommitChapterLoad(generation) else { return false }
            stopAutoTurn()
            handleError(error)
        }
        return false
    }

    /// Commits chapter index, images, and page index in a single synchronous
    /// step after all `await`s finish, so persisting progress can never pair an
    /// incoming chapter with the previous chapter's images.
    private func commitLoadedChapter(
        _ targetChapter: PicaChapter,
        images loadedImages: [ChapterImage],
        title: String,
        startingPage: Int,
        source: OfflineImageSource,
        generation: UUID
    ) -> Bool {
        guard canCommitChapterLoad(generation),
              let committedIndex = chapters.firstIndex(where: { $0.id == targetChapter.id }) else {
            return false
        }
        currentChapterIndex = committedIndex
        images = loadedImages
        currentChapterTitle = title
        let clampedPage = min(max(startingPage, 0), max(0, loadedImages.count - 1))
        currentPageIndex = clampedPage
        scrollTargetPage = loadedImages.isEmpty ? nil : clampedPage
        preloadAdjacentImages()
        if source != .none {
            announceOfflineSource(source)
        }
        scheduleAutomaticDownloadIfNeeded(for: targetChapter)
        return true
    }
    
    func goToChapter(_ index: Int, startingPage: Int = 0) async {
        guard index >= 0, index < chapters.count else { return }
        _ = await loadChapter(at: index, startingPage: startingPage)
    }
    
    func goNextChapter(startingPage: Int = 0) async {
        guard currentChapterIndex < chapters.count - 1 else { return }
        await goToChapter(currentChapterIndex + 1, startingPage: startingPage)
    }
    
    func goPreviousChapter(startingPage: Int = 0) async {
        guard currentChapterIndex > 0 else { return }
        await goToChapter(currentChapterIndex - 1, startingPage: startingPage)
    }

    /// Starts a chapter swipe owned by the view model. Owning the task lets
    /// `cancelOngoingWork()` stop a swipe that is still loading when the reader
    /// closes, so the chapter the user never saw is not committed or saved.
    func requestNextChapter(startingPage: Int = 0) {
        requestChapter(offset: 1, startingPage: startingPage)
    }

    func requestPreviousChapter(startingPage: Int = 0) {
        requestChapter(offset: -1, startingPage: startingPage)
    }

    private func requestChapter(offset: Int, startingPage: Int) {
        let target = currentChapterIndex + offset
        guard target >= 0, target < chapters.count, !isClosed else { return }
        chapterNavigationTask?.cancel()
        chapterNavigationTask = Task { @MainActor [weak self] in
            await self?.goToChapter(target, startingPage: startingPage)
        }
    }

    /// A chapter load may only publish its result while the reader is open and
    /// no newer navigation has replaced it.
    private func canCommitChapterLoad(_ generation: UUID) -> Bool {
        !isClosed && chapterLoadGeneration == generation
    }
    
    func goNextPage() {
        Task {
            await advanceToNextPage()
        }
    }
    
    func goPreviousPage() {
        Task {
            await advanceToPreviousPage()
        }
    }
    
    func seekToPage(_ index: Int) {
        guard !images.isEmpty else { return }
        updateCurrentPage(to: index)
    }

    /// Clears the pending programmatic scroll after the view consumes it.
    func consumeScrollTargetPage() {
        scrollTargetPage = nil
    }
    
    func toggleToolbar() {
        guard !isMenuLocked else { return }
        withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
            showToolbar.toggle()
        }
    }
    
    func hideToolbar() {
        guard !isMenuLocked else { return }
        withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
            showToolbar = false
        }
    }
    
    func startAutoTurn() {
        guard !images.isEmpty else { return }
        isAutoTurning = true
        autoTurnTask?.cancel()
        autoTurnTask = Task { @MainActor [weak self] in
            guard let self else { return }
            while !Task.isCancelled && self.isAutoTurning {
                try? await Task.sleep(nanoseconds: UInt64(self.autoTurnInterval * 1_000_000_000))
                guard !Task.isCancelled else { return }
                guard self.isAutoTurning else { return }
                await self.advanceAutoTurnIfNeeded()
            }
        }
    }
    
    func stopAutoTurn() {
        isAutoTurning = false
        autoTurnTask?.cancel()
        autoTurnTask = nil
    }
    
    func toggleLockMenu() {
        isMenuLocked.toggle()
    }
    
    func preloadAdjacentImages() {
        guard !images.isEmpty, !offlineOnly else { return }
        let start = max(0, currentPageIndex - 1)
        let end = min(images.count - 1, currentPageIndex + 3)
        let urls = (start...end).map { images[$0].url }
        preloadTask?.cancel()
        preloadTask = Task(priority: .utility) {
            await ImageLoader.shared.preload(urls: urls, maximumPixelDimension: 4_096)
        }
    }

    func persistProgressNow() {
        progressSaveTask?.cancel()
        progressSaveTask = nil
        persistProgressIfPossible()
    }

    private func loadChapter(
        at index: Int,
        startingPage: Int = 0,
        shouldManageLoading: Bool = true
    ) async -> Bool {
        guard !isClosed, index >= 0, index < chapters.count else { return false }

        let generation = UUID()
        chapterLoadGeneration = generation
        let targetChapter = chapters[index]

        return await loadChapterImages(
            chapter: targetChapter,
            startingPage: startingPage,
            shouldManageLoading: shouldManageLoading,
            generation: generation
        )
    }

    func resolvedInitialChapterIndex(in chapters: [PicaChapter]) -> Int {
        let effectiveChapterId = initialChapterId?.isEmpty == false ? initialChapterId : nil
        if let effectiveChapterId,
           let matchedIndex = chapters.firstIndex(where: { $0.id == effectiveChapterId }) {
            return matchedIndex
        }

        if let initialChapterOrder,
           let matchedIndex = chapters.firstIndex(where: { $0.order == initialChapterOrder }) {
            return matchedIndex
        }

        return min(max(initialChapterIndex, 0), chapters.count - 1)
    }

    private func updateCurrentPage(to index: Int, shouldScroll: Bool = true) {
        guard !images.isEmpty else { return }
        let clampedIndex = min(max(index, 0), images.count - 1)
        currentPageIndex = clampedIndex
        if shouldScroll {
            scrollTargetPage = clampedIndex
        }
        preloadAdjacentImages()
        scheduleAutomaticDownloadIfNeeded()
    }

    private func advanceToNextPage() async {
        guard !isLoading, !images.isEmpty else { return }
        if currentPageIndex < images.count - 1 {
            updateCurrentPage(to: currentPageIndex + 1)
        } else if !isLastChapter {
            requestNextChapter()
        }
    }

    private func advanceToPreviousPage() async {
        guard !isLoading, !images.isEmpty else { return }
        if currentPageIndex > 0 {
            updateCurrentPage(to: currentPageIndex - 1)
        } else if !isFirstChapter {
            requestPreviousChapter(startingPage: .max)
        }
    }

    private func advanceAutoTurnIfNeeded() async {
        guard isAutoTurning else { return }
        guard !isLoading else { return }
        if currentPageIndex < images.count - 1 {
            updateCurrentPage(to: currentPageIndex + 1)
        } else if !isLastChapter {
            await goNextChapter()
        } else {
            stopAutoTurn()
        }
    }

    private func scheduleProgressPersistence() {
        guard !isClosed else { return }
        progressSaveTask?.cancel()
        progressSaveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled, let self, !self.isClosed else { return }
            self.persistProgressIfPossible()
        }
    }

    private func persistProgressIfPossible() {
        guard !images.isEmpty, let chapter = currentChapter else { return }
        let title = currentChapterTitle.isEmpty ? chapter.title : currentChapterTitle
        ReaderProgressStore.shared.save(
            comicId: comic.id,
            chapterId: chapter.id,
            chapterTitle: title,
            chapterOrder: chapter.order,
            pageIndex: currentPageIndex
        )
    }

    private func announceOfflineSource(_ source: OfflineImageSource) {
        let key: String?
        switch source {
        case .none:
            key = nil
        case .offline:
            key = "reader.offline.using"
        case .online:
            key = "reader.offline.usingOnline"
        }
        guard let key else { return }
        let message = AppLocalization.text(key)
        offlineSourceMessage = message
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard let self, self.offlineSourceMessage == message else { return }
            self.offlineSourceMessage = nil
        }
    }

    private func scheduleAutomaticDownloadIfNeeded(for loadedChapter: PicaChapter? = nil) {
        guard !offlineOnly,
              !images.isEmpty,
              isLastPage,
              comic.allowDownload,
              AppReaderSettingsStore.shared.downloadsWhileReading,
              let chapter = loadedChapter ?? currentChapter,
              !offlineChapterIDs.contains(chapter.id),
              scheduledAutomaticDownloadChapterIDs.insert(chapter.id).inserted else { return }
        let request = DownloadRequest(
            comicID: comic.id,
            title: comic.title,
            thumbURL: comic.thumb.url,
            createdAt: comic.createdAt,
            updatedAt: comic.updatedAt,
            chapters: [chapter],
            quality: AppImageQuality.stored,
            allChapters: chapters,
            allowDownload: comic.allowDownload
        )
        chapterDownloadProgress[chapter.id] = OfflineDownloadProgress(
            completedImages: 0,
            totalImages: 0
        )
        Task(priority: .utility) { @MainActor [weak self] in
            do {
                let jobID = try await DownloadCoordinator.shared.start(request: request)
                let updates = await DownloadCoordinator.shared.updates(for: jobID)
                for await snapshot in updates {
                    guard let self else { return }
                    switch snapshot.state {
                    case .queued, .downloading:
                        self.chapterDownloadProgress[chapter.id] = OfflineDownloadProgress(
                            completedImages: snapshot.completedImages,
                            totalImages: snapshot.totalImages
                        )
                    case .completed:
                        self.finishAutomaticDownload(chapterID: chapter.id)
                        return
                    case .failed, .cancelled:
                        self.failAutomaticDownload(chapterID: chapter.id)
                        return
                    }
                }
            } catch {
                self?.failAutomaticDownload(chapterID: chapter.id)
            }
        }
    }

    private func refreshOfflineChapterCatalog() async {
        do {
            let loadedChapters = try await PicaAPIService.shared.fetchChapters(id: comic.id)
                .sorted { $0.order < $1.order }
            guard !Task.isCancelled, !loadedChapters.isEmpty else { return }
            let currentChapterID = currentChapter?.id
            try? await OfflineComicStore.shared.updateChapterCatalog(
                comicID: comic.id,
                chapters: loadedChapters
            )
            chapters = loadedChapters
            if let currentChapterID,
               let index = chapters.firstIndex(where: { $0.id == currentChapterID }) {
                currentChapterIndex = index
            }
            await refreshOfflineChapterIDs()
        } catch {
            // Existing offline catalog remains usable when the network is unavailable.
        }
    }

    private func refreshOfflineChapterIDs() async {
        let record = await OfflineComicStore.shared.record(for: comic.id)
        offlineChapterIDs = Set(record?.chapters.map(\.id) ?? [])
    }

    private func finishAutomaticDownload(chapterID: String) {
        chapterDownloadProgress[chapterID] = nil
        offlineChapterIDs.insert(chapterID)
    }

    private func failAutomaticDownload(chapterID: String) {
        chapterDownloadProgress[chapterID] = nil
        scheduledAutomaticDownloadChapterIDs.remove(chapterID)
    }
}
