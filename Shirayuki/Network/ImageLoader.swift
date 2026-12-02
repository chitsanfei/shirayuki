import Foundation
import CryptoKit
import CoreGraphics
import ImageIO
import os
#if canImport(UIKit)
import UIKit
#endif

nonisolated private final class EncodedImageMemoryCache: @unchecked Sendable {
    private let cache = NSCache<NSString, NSData>()

    init(totalCostLimit: Int) {
        cache.totalCostLimit = totalCostLimit
    }

    func data(forKey key: String) -> Data? {
        cache.object(forKey: key as NSString) as Data?
    }

    func insert(_ data: Data, forKey key: String) {
        guard data.count <= cache.totalCostLimit else { return }
        cache.setObject(data as NSData, forKey: key as NSString, cost: data.count)
    }

    func remove(forKey key: String) {
        cache.removeObject(forKey: key as NSString)
    }

    func removeAll() {
        cache.removeAllObjects()
    }
}

nonisolated private final class CachedDecodedImage: NSObject {
    let image: CGImage
    let cost: Int

    init(_ image: CGImage) {
        self.image = image
        self.cost = image.bytesPerRow * image.height
    }
}

nonisolated private final class DecodedImageMemoryCache: @unchecked Sendable {
    private let cache = NSCache<NSString, CachedDecodedImage>()
    private let keysLock = OSAllocatedUnfairLock<[String: Set<String>]>(initialState: [:])

    init(totalCostLimit: Int) {
        cache.totalCostLimit = totalCostLimit
    }

    func image(forKey key: String) -> CGImage? {
        cache.object(forKey: key as NSString)?.image
    }

    func insert(_ image: CGImage, forKey key: String, sourceKey: String) {
        let entry = CachedDecodedImage(image)
        guard entry.cost <= cache.totalCostLimit else { return }
        cache.setObject(entry, forKey: key as NSString, cost: entry.cost)
        keysLock.withLock { map in
            map[sourceKey, default: []].insert(key)
        }
    }

    func removeImages(forSourceKey sourceKey: String) {
        let keys = keysLock.withLock { map in
            map.removeValue(forKey: sourceKey)
        }
        guard let keys else { return }
        for key in keys {
            cache.removeObject(forKey: key as NSString)
        }
    }

    func removeAll() {
        cache.removeAllObjects()
        keysLock.withLock { map in
            map.removeAll()
        }
    }
}

private actor DecodeLimiter {
    private let limit: Int
    private var activeCount = 0
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Bool, Never>)] = []

    init(limit: Int) {
        self.limit = max(1, limit)
    }

    func acquire() async -> Bool {
        if Task.isCancelled { return false }
        if activeCount < limit {
            activeCount += 1
            return true
        }
        let waiterID = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(returning: false)
                } else if activeCount < limit {
                    activeCount += 1
                    continuation.resume(returning: true)
                } else {
                    waiters.append((id: waiterID, continuation: continuation))
                }
            }
        } onCancel: {
            Task { await self.cancelWaiter(id: waiterID) }
        }
    }

    func release() {
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.continuation.resume(returning: true)
            return
        }
        activeCount = max(0, activeCount - 1)
    }

    private func cancelWaiter(id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        let waiter = waiters.remove(at: index)
        waiter.continuation.resume(returning: false)
    }
}

/// Loads, rewrites, and caches comic images for the active network route.
actor ImageLoader {
    static let shared = ImageLoader()
    
    private let encodedCache = EncodedImageMemoryCache(totalCostLimit: 40 * 1024 * 1024)
    private var ongoingTasks: [String: (id: UUID, task: Task<Data, Error>)] = [:]
    private let decodedCache = DecodedImageMemoryCache(totalCostLimit: 120 * 1024 * 1024)
    private let proxyRuleLock = OSAllocatedUnfairLock<AppProxyRule>(initialState: .official)
    private let diskURLCacheLock = OSAllocatedUnfairLock<[String: URL]>(initialState: [:])
    private let decodeLimiter = DecodeLimiter(limit: 3)
    private var ongoingDecodeTasks: [String: Task<CGImage?, Never>] = [:]
    private var decodedCacheGeneration: UInt64 = 0
    private let session: URLSession
    private let diskCacheDirectory: URL
    private let diskQueue = DispatchQueue(
        label: "com.shirayuki.imageloader.disk",
        qos: .utility,
        attributes: .concurrent
    )
    
    private init() {
        let configuration = URLSessionConfiguration.default
        configuration.waitsForConnectivity = true
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 90
        configuration.httpMaximumConnectionsPerHost = 6
        session = URLSession(configuration: configuration)
        let cachesDirectory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        diskCacheDirectory = cachesDirectory.appendingPathComponent("ShirayukiImageCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: diskCacheDirectory, withIntermediateDirectories: true)
        #if canImport(UIKit)
        NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.handleMemoryWarning()
        }
        NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.handleDidEnterBackground()
        }
        #endif
    }

    nonisolated private func handleMemoryWarning() {
        encodedCache.removeAll()
        decodedCache.removeAll()
        Task { await bumpDecodedGeneration() }
    }

    nonisolated private func handleDidEnterBackground() {
        decodedCache.removeAll()
        Task { await bumpDecodedGeneration() }
    }

    private func bumpDecodedGeneration() {
        decodedCacheGeneration &+= 1
    }
    
    /// Loads an image at the persisted quality setting.
    func loadImage(from urlString: String) async throws -> Data? {
        try await loadImage(from: urlString, quality: AppImageQuality.stored)
    }

    /// Updates the proxy rule used to rewrite image URLs without hopping to MainActor.
    nonisolated func updateProxyRule(_ rule: AppProxyRule) {
        proxyRuleLock.withLock { $0 = rule }
    }

    nonisolated func resolveURLString(_ urlString: String) -> String {
        let rule = proxyRuleLock.withLock { $0 }
        return rule.imageURL(for: urlString)
    }

    nonisolated func canonicalSourceKey(for urlString: String, quality: AppImageQuality) -> String {
        "\(quality.rawValue)|\(resolveURLString(urlString))"
    }

    /// Synchronously checks the in-memory decoded image cache for an online image.
    nonisolated func cachedDecodedImage(
        for urlString: String,
        quality: AppImageQuality,
        maximumPixelDimension: Int
    ) -> CGImage? {
        let dimension = max(1, maximumPixelDimension)
        #if DEBUG
        if ScreenshotMockMode.isEnabled {
            let mockKey = "mock|\(urlString)|pixels:\(dimension)"
            if let cached = decodedCache.image(forKey: mockKey) {
                return cached
            }
        }
        #endif
        let cacheKey = "\(canonicalSourceKey(for: urlString, quality: quality))|pixels:\(dimension)"
        return decodedCache.image(forKey: cacheKey)
    }

    /// Synchronously checks the in-memory decoded image cache by explicit source key.
    nonisolated func cachedDecodedImage(
        sourceKey: String,
        maximumPixelDimension: Int
    ) -> CGImage? {
        let dimension = max(1, maximumPixelDimension)
        return decodedCache.image(forKey: "\(sourceKey)|pixels:\(dimension)")
    }

    /// Resolves the active route, then loads an image from memory, disk, or network.
    func loadImage(from urlString: String, quality: AppImageQuality) async throws -> Data? {
        #if DEBUG
        if ScreenshotMockMode.isEnabled {
            if let cached = encodedCache.data(forKey: urlString) {
                return cached
            }
            if let data = ScreenshotMockFixtures.imageData(for: urlString) {
                encodedCache.insert(data, forKey: urlString)
                return data
            }
            throw URLError(.cannotLoadFromNetwork)
        }
        #endif
        let resolvedURLString = resolveURLString(urlString)
        guard let url = URL(string: resolvedURLString) else { return nil }
        let cacheKey = "\(quality.rawValue)|\(resolvedURLString)"
        
        if let cached = encodedCache.data(forKey: cacheKey) {
            return cached
        }

        if let diskData = await readDiskData(for: cacheKey) {
            encodedCache.insert(diskData, forKey: cacheKey)
            return diskData
        }
        
        let taskID: UUID
        let task: Task<Data, Error>
        if let existing = ongoingTasks[cacheKey] {
            taskID = existing.id
            task = existing.task
        } else {
            let newID = UUID()
            let newTask = Task(priority: .utility) { [session] in
                var request = URLRequest(url: url)
                request.timeoutInterval = 20
                request.setValue("image/webp,image/apng,image/*,*/*;q=0.8", forHTTPHeaderField: "Accept")
                request.setValue(quality.rawValue, forHTTPHeaderField: "image-quality")
                
                let (data, response) = try await session.data(for: request)
                
                guard let httpResponse = response as? HTTPURLResponse,
                      httpResponse.statusCode == 200 else {
                    throw URLError(.badServerResponse)
                }
                
                return data
            }
            ongoingTasks[cacheKey] = (id: newID, task: newTask)
            taskID = newID
            task = newTask
        }
        
        do {
            let data = try await task.value
            if ongoingTasks[cacheKey]?.id == taskID {
                ongoingTasks.removeValue(forKey: cacheKey)
            }
            if encodedCache.data(forKey: cacheKey) == nil {
                encodedCache.insert(data, forKey: cacheKey)
                writeDiskData(data, for: cacheKey)
            }
            return data
        } catch {
            if ongoingTasks[cacheKey]?.id == taskID {
                ongoingTasks.removeValue(forKey: cacheKey)
            }
            throw error
        }
    }
    /// Loads and decodes an online image away from the main actor.
    func loadDecodedImage(
        from urlString: String,
        quality: AppImageQuality,
        maximumPixelDimension: Int,
        priority: TaskPriority = .userInitiated
    ) async throws -> CGImage? {
        #if DEBUG
        if ScreenshotMockMode.isEnabled {
            let dimension = max(1, maximumPixelDimension)
            let cacheKey = "mock|\(urlString)|pixels:\(dimension)"
            if let cached = decodedCache.image(forKey: cacheKey) {
                return cached
            }
            if let image = ScreenshotMockFixtures.cgImage(for: urlString) {
                decodedCache.insert(image, forKey: cacheKey, sourceKey: urlString)
                return image
            }
            throw URLError(.cannotLoadFromNetwork)
        }
        #endif
        if let cached = cachedDecodedImage(
            for: urlString,
            quality: quality,
            maximumPixelDimension: maximumPixelDimension
        ) {
            return cached
        }
        guard let data = try await loadImage(from: urlString, quality: quality) else { return nil }
        return await decodedImage(
            from: data,
            sourceKey: canonicalSourceKey(for: urlString, quality: quality),
            maximumPixelDimension: maximumPixelDimension,
            priority: priority
        )
    }

    /// Returns an immediately drawable, size-bounded image and retains a decoded LRU entry.
    func decodedImage(
        from data: Data,
        sourceKey: String,
        maximumPixelDimension: Int,
        priority: TaskPriority = .userInitiated
    ) async -> CGImage? {
        let dimension = max(1, maximumPixelDimension)
        let cacheKey = "\(sourceKey)|pixels:\(dimension)"
        if let cached = decodedCache.image(forKey: cacheKey) {
            return cached
        }

        let task: Task<CGImage?, Never>
        if let existingTask = ongoingDecodeTasks[cacheKey] {
            task = existingTask
        } else {
            let limiter = decodeLimiter
            task = Task.detached(priority: priority) {
                guard await limiter.acquire() else { return nil }
                defer {
                    Task { await limiter.release() }
                }
                guard !Task.isCancelled else { return nil }
                return Self.decodeImage(data, maximumPixelDimension: dimension)
            }
            ongoingDecodeTasks[cacheKey] = task
        }

        let generation = decodedCacheGeneration
        let image = await task.value
        guard generation == decodedCacheGeneration else { return image }
        ongoingDecodeTasks.removeValue(forKey: cacheKey)
        if let image {
            decodedCache.insert(image, forKey: cacheKey, sourceKey: sourceKey)
        }
        return image
    }

    nonisolated static func decodeImage(
        _ data: Data,
        maximumPixelDimension: Int
    ) -> CGImage? {
        guard maximumPixelDimension > 0,
              let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let width = properties?[kCGImagePropertyPixelWidth] as? Int ?? maximumPixelDimension
        let height = properties?[kCGImagePropertyPixelHeight] as? Int ?? maximumPixelDimension
        let targetDimension = min(max(width, height), maximumPixelDimension)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: targetDimension,
            kCGImageSourceShouldCacheImmediately: true
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
    
    /// Preloads and decodes nearby images with structured, cancellable tasks.
    func preload(urls: [String], maximumPixelDimension: Int) async {
        let quality = AppImageQuality.stored
        await withTaskGroup(of: Void.self) { group in
            for urlString in Set(urls) {
                group.addTask(priority: .utility) {
                    _ = try? await self.loadDecodedImage(
                        from: urlString,
                        quality: quality,
                        maximumPixelDimension: maximumPixelDimension,
                        priority: .utility
                    )
                }
            }
        }
    }
    
    /// Removes all in-memory and on-disk image cache entries.
    func clear() {
        encodedCache.removeAll()
        decodedCache.removeAll()
        decodedCacheGeneration &+= 1
        ongoingDecodeTasks.values.forEach { $0.cancel() }
        ongoingDecodeTasks.removeAll()
        diskURLCacheLock.withLock { $0.removeAll() }
        let directory = diskCacheDirectory
        diskQueue.async(flags: .barrier) {
            try? FileManager.default.removeItem(at: directory)
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
    }

    /// Returns the total number of bytes currently stored on disk.
    func cacheSize() async -> Int {
        let directory = diskCacheDirectory
        return await withCheckedContinuation { continuation in
            diskQueue.async {
                guard let files = try? FileManager.default.contentsOfDirectory(
                    at: directory,
                    includingPropertiesForKeys: [.fileSizeKey],
                    options: [.skipsHiddenFiles]
                ) else {
                    continuation.resume(returning: 0)
                    return
                }
                let total = files.reduce(0) { sum, url in
                    sum + ((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                }
                continuation.resume(returning: total)
            }
        }
    }

    /// Evicts one quality-specific image from encoded, decoded, and disk caches.
    func removeCachedImage(from urlString: String, quality: AppImageQuality) {
        let cacheKey = canonicalSourceKey(for: urlString, quality: quality)
        encodedCache.remove(forKey: cacheKey)
        decodedCache.removeImages(forSourceKey: cacheKey)
        let fileURL = diskURL(for: cacheKey)
        diskQueue.async(flags: .barrier) {
            try? FileManager.default.removeItem(at: fileURL)
        }
    }

    #if DEBUG
    /// Seeds synthetic encoded image bytes into memory cache for deterministic UI tests.
    func seedMemoryImages(_ entries: [(url: String, data: Data)]) {
        for entry in entries {
            for quality in AppImageQuality.allCases {
                let cacheKey = "\(quality.rawValue)|\(entry.url)"
                encodedCache.insert(entry.data, forKey: cacheKey)
            }
        }
    }
    #endif

    private func readDiskData(for cacheKey: String) async -> Data? {
        let fileURL = diskURL(for: cacheKey)
        return await withCheckedContinuation { continuation in
            diskQueue.async {
                continuation.resume(returning: try? Data(contentsOf: fileURL))
            }
        }
    }

    private func writeDiskData(_ data: Data, for cacheKey: String) {
        let fileURL = diskURL(for: cacheKey)
        diskQueue.async(flags: .barrier) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    private func diskURL(for cacheKey: String) -> URL {
        if let cached = diskURLCacheLock.withLock({ $0[cacheKey] }) {
            return cached
        }
        let digest = SHA256.hash(data: Data(cacheKey.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
        let url = diskCacheDirectory.appendingPathComponent(digest).appendingPathExtension("data")
        diskURLCacheLock.withLock { map in
            if map.count > 2_000 {
                map.removeAll(keepingCapacity: true)
            }
            map[cacheKey] = url
        }
        return url
    }
}
