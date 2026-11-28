import Foundation
import Combine

/// Supported automatic preview intervals on the recommended feed.
nonisolated enum FeedAutoPreviewInterval: Double, CaseIterable, Identifiable, Sendable {
    case threeSeconds = 3
    case fiveSeconds = 5
    case eightSeconds = 8

    var id: Double { rawValue }
    var seconds: Int { Int(rawValue) }
}

/// Settings for the recommended-feed auto preview. When enabled, the feed
/// loads the first five pages of the active comic in order and cycles them.
@MainActor
final class FeedAutoPreviewStore: ObservableObject {
    static let shared = FeedAutoPreviewStore()
    static let pageCount = 5

    private static let enabledKey = "feed.autoPreview.enabled.v1"
    private static let intervalKey = "feed.autoPreview.interval.v1"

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

    private init(defaults: UserDefaults = .standard) {
        self.isEnabled = defaults.bool(forKey: Self.enabledKey)
        if let raw = defaults.object(forKey: Self.intervalKey) as? Double,
           let stored = FeedAutoPreviewInterval(rawValue: raw) {
            self.interval = stored
        } else {
            self.interval = .fiveSeconds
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

