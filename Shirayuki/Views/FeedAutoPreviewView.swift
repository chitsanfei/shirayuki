import SwiftUI

/// Full-page preview image shown over the recommended cover while auto preview is
/// running. Gestures are passed through to the feed so paging still works.
struct FeedAutoPreviewMediaView: View {
    let image: ChapterImage
    let imageQuality: AppImageQuality
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            colorScheme == .dark ? Color.black : Color.white

            Color.clear
                .overlay {
                    ComicAsyncImage(
                        url: image.url,
                        maximumPixelDimension: imageQuality.previewMaximumPixelDimension,
                        qualityOverride: imageQuality,
                        contentMode: .fill
                    )
                }
                .clipped()

            FullBleedScrimOverlay()
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("feedPreviewMedia")
    }
}

/// Compact counter pill rendered inside the top chrome below the mode rail.
struct FeedAutoPreviewCounterBadge: View {
    let index: Int
    let total: Int
    @ObservedObject private var localization = AppLocalization.shared

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "play.fill")
                .font(.system(size: 8, weight: .bold))
            Text(localization.text("feed.preview.badge", index + 1, total))
                .font(.system(size: 10.5, weight: .semibold, design: .rounded))
        }
        .foregroundStyle(.white.opacity(0.92))
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .almaGlassEffect(
            in: Capsule(),
            variant: .clear,
            fallbackFill: AnyShapeStyle(Color.clear),
            fallbackTint: .clear,
            fallbackStroke: Color.white.opacity(0.24)
        )
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("feedPreviewCounterBadge")
    }
}

/// Small status pill shown while the first five preview images are loading.
struct FeedAutoPreviewLoadingBadge: View {
    @ObservedObject private var localization = AppLocalization.shared

    var body: some View {
        HStack(spacing: 7) {
            ProgressView()
                .controlSize(.small)
                .tint(.white)
            Text(localization.text("feed.preview.loading"))
                .font(.system(size: 10.5, weight: .semibold, design: .rounded))
        }
        .foregroundStyle(.white.opacity(0.9))
        .padding(.horizontal, 11)
        .padding(.vertical, 7)
        .almaGlassEffect(
            in: Capsule(),
            variant: .clear,
            fallbackFill: AnyShapeStyle(Color.clear),
            fallbackTint: .clear,
            fallbackStroke: Color.white.opacity(0.24)
        )
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("feedPreviewLoadingBadge")
    }
}