import Foundation
import Combine
import SwiftUI

/// Loads the first five images of a recommended comic in order and cycles
/// them at the configured interval. All work is cancelled when the user moves
/// to another comic, disables the setting, or leaves the feed.
@MainActor
final class FeedAutoPreviewController: ObservableObject {
    @Published private(set) var comicID: String?
    @Published private(set) var chapterID: String?
    @Published private(set) var images: [ChapterImage] = []
    @Published private(set) var currentIndex = 0
    @Published private(set) var isLoading = false

    private var task: Task<Void, Never>?
    private var activeKey: String?
    private var generation = 0

    var hasImages: Bool { !images.isEmpty }

    func start(
        comicID: String,
        interval: FeedAutoPreviewInterval,
        quality: AppImageQuality,
        pageCount: Int
    ) {
        let count = min(max(pageCount, 1), FeedAutoPreviewStore.maximumPageCount)
        let key = "\(comicID)|\(interval.rawValue)|\(quality.rawValue)|\(count)"
        guard activeKey != key else { return }
        activeKey = key
        stop(keepKey: true)

        self.comicID = comicID
        chapterID = nil
        images = []
        currentIndex = 0
        isLoading = true
        generation += 1
        let token = generation

        #if DEBUG
        if HomeUITestFixtures.isEnabled {
            if HomeUITestFixtures.isPreviewLoadingMode {
                return
            }
            task = Task { @MainActor [weak self] in
                await HomeUITestFixtures.ensureImagesSeeded()
                guard let self, !Task.isCancelled, self.generation == token else { return }
                self.images = HomeUITestFixtures.previewImages
                self.currentIndex = 0
                self.isLoading = false
            }
            return
        }
        #endif

        task = Task { @MainActor [weak self] in
            guard let self else { return }

            // Debounce quick page swipes.
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled, generation == token else { return }

            do {
                let chapters = try await PicaAPIService.shared
                    .fetchChapters(id: comicID)
                    .sorted { $0.order < $1.order }
                guard let firstChapter = chapters.first else {
                    finishWithoutPreview(token: token)
                    return
                }
                guard !Task.isCancelled, generation == token else { return }

                let (allImages, _) = try await PicaAPIService.shared.fetchChapterImages(
                    id: comicID,
                    order: firstChapter.order
                )
                guard !Task.isCancelled, generation == token else { return }

                let eligible = allImages.filter { !$0.url.isEmpty }
                let previewImages: [ChapterImage]
                if eligible.count <= count {
                    previewImages = eligible
                } else {
                    var indices = Array(eligible.indices)
                    indices.shuffle()
                    previewImages = indices
                        .prefix(count)
                        .sorted()
                        .map { eligible[$0] }
                }
                guard !previewImages.isEmpty else {
                    finishWithoutPreview(token: token)
                    return
                }

                // Load in order, filling the shared image cache before cycling.
                for image in previewImages {
                    guard !Task.isCancelled, generation == token else { return }
                    _ = try? await ImageLoader.shared.loadDecodedImage(
                        from: image.url,
                        quality: quality,
                        maximumPixelDimension: quality.previewMaximumPixelDimension,
                        priority: .utility
                    )
                }
                guard !Task.isCancelled, generation == token else { return }

                chapterID = firstChapter.id
                images = previewImages
                currentIndex = 0
                isLoading = false

                guard previewImages.count > 1 else { return }
                while !Task.isCancelled, generation == token {
                    try? await Task.sleep(
                        nanoseconds: UInt64(max(interval.rawValue, 1.5) * 1_000_000_000)
                    )
                    guard !Task.isCancelled, generation == token, !images.isEmpty else { return }
                    withAnimation(.easeInOut(duration: 0.35)) {
                        self.currentIndex = (self.currentIndex + 1) % self.images.count
                    }
                }
            } catch {
                if generation == token {
                    finishWithoutPreview(token: token)
                }
            }
        }
    }

    func stop() {
        stop(keepKey: false)
    }

    private func stop(keepKey: Bool) {
        generation += 1
        task?.cancel()
        task = nil
        if !keepKey {
            activeKey = nil
        }
        comicID = nil
        chapterID = nil
        images = []
        currentIndex = 0
        isLoading = false
    }

    private func finishWithoutPreview(token: Int) {
        guard generation == token else { return }
        images = []
        currentIndex = 0
        isLoading = false
    }
}