import SwiftUI

/// Full-page preview shown over the recommended cover while auto preview is
/// running. Gestures are passed through to the feed so paging still works.
struct FeedAutoPreviewPage: View {
    let image: ChapterImage
    let index: Int
    let total: Int
    let imageQuality: AppImageQuality
    @ObservedObject private var localization = AppLocalization.shared
    #if os(iOS)
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    #endif

    private var isCompactHeight: Bool {
        #if os(iOS)
        verticalSizeClass == .compact
        #else
        false
        #endif
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            ComicAsyncImage(
                url: image.url,
                maximumPixelDimension: imageQuality.previewMaximumPixelDimension,
                qualityOverride: imageQuality
            )
            .aspectRatio(contentMode: .fill)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            .ignoresSafeArea()

            LinearGradient(
                colors: [
                    Color.black.opacity(0.62),
                    Color.black.opacity(0.10),
                    .clear
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 240)
            .frame(maxHeight: .infinity, alignment: .top)
            .ignoresSafeArea()

            LinearGradient(
                colors: [
                    .clear,
                    Color.black.opacity(0.52),
                    Color.black.opacity(0.86)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 480)
            .frame(maxHeight: .infinity, alignment: .bottom)
            .ignoresSafeArea()

            VStack {
                HStack {
                    Spacer()
                    HStack(spacing: 5) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 8, weight: .bold))
                        Text(
                            localization.text(
                                "feed.preview.badge",
                                index + 1,
                                total
                            )
                        )
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                    }
                    .foregroundStyle(.white.opacity(0.92))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .almaGlassEffect(
                        in: Capsule(),
                        fallbackTint: Color.black.opacity(0.32),
                        fallbackStroke: Color.white.opacity(0.20)
                    )
                    Spacer()
                }
                .padding(.top, isCompactHeight ? 80 : 122)
                Spacer()
            }
        }
        .allowsHitTesting(false)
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
            fallbackTint: Color.black.opacity(0.30),
            fallbackStroke: Color.white.opacity(0.20)
        )
        .allowsHitTesting(false)
    }
}