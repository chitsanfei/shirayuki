import Foundation
import Combine

/// Supported automatic preview intervals on the recommended feed.
nonisolated enum FeedAutoPreviewInterval: Double, CaseIterable, Identifiable, Sendable {
    case twoSeconds = 2
    case threeSeconds = 3
    case fiveSeconds = 5
    case eightSeconds = 8

    var id: Double { rawValue }
    var seconds: Int { Int(rawValue) }
}

/// Settings for the recommended-feed auto preview. When enabled, the feed
/// samples pages from the active comic's first chapter and cycles them.
@MainActor
final class FeedAutoPreviewStore: ObservableObject {
    static let shared = FeedAutoPreviewStore()
    static let maximumPageCount = 5

    private static let enabledKey = "feed.autoPreview.enabled.v1"
    private static let intervalKey = "feed.autoPreview.interval.v1"
    private static let qualityKey = "feed.autoPreview.quality.v1"
    private static let pageCountKey = "feed.autoPreview.pageCount.v1"

    @Published var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey)
        }
    }

    @Published var interval: FeedAutoPreviewInterval {
        didSet {
            guard interval != oldValue else { return }
            UserDefaults.standard.set(interval.rawValue, forKey: Self.intervalKey)
        }
    }

    /// Preview pages keep their own quality so browsing the feed does not
    /// change the reader/download quality.
    @Published var quality: AppImageQuality {
        didSet {
            guard quality != oldValue else { return }
            UserDefaults.standard.set(quality.rawValue, forKey: Self.qualityKey)
        }
    }

    @Published var pageCount: Int {
        didSet {
            let clamped = min(max(pageCount, 1), Self.maximumPageCount)
            if clamped != pageCount {
                pageCount = clamped
                return
            }
            guard pageCount != oldValue else { return }
            UserDefaults.standard.set(pageCount, forKey: Self.pageCountKey)
        }
    }

    private init(defaults: UserDefaults = .standard) {
        self.isEnabled = defaults.bool(forKey: Self.enabledKey)
        if let raw = defaults.object(forKey: Self.intervalKey) as? Double,
           let stored = FeedAutoPreviewInterval(rawValue: raw) {
            self.interval = stored
        } else {
            self.interval = .twoSeconds
        }
        if let raw = defaults.string(forKey: Self.qualityKey),
           let stored = AppImageQuality(rawValue: raw) {
            self.quality = stored
        } else {
            self.quality = .low
        }
        if let raw = defaults.object(forKey: Self.pageCountKey) as? Int {
            self.pageCount = min(max(raw, 1), Self.maximumPageCount)
        } else {
            self.pageCount = Self.maximumPageCount
        }
    }
}

extension AppImageQuality {
    /// Maximum decoded edge used by the feed preview. The chosen quality also
    /// controls the source image fetched by ImageLoader.
    var previewMaximumPixelDimension: Int {
        switch self {
        case .low: return 1_024
        case .medium: return 1_536
        case .high: return 2_048
        case .original: return 2_560
        }
    }
}