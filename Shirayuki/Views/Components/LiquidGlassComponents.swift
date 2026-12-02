import SwiftUI

extension Color {
    /// Brand mint used by the tab icons, Agent surfaces, and primary home actions.
    static let almaMint = Color(red: 0.18, green: 0.62, blue: 0.47)
    /// Soft mint used for illustrated icon borders and subtle glows.
    static let almaMintSoft = Color(red: 0.56, green: 0.89, blue: 0.74)
}

/// Shared sizing tokens for header illustrations, clear glass buttons, and chips
/// so icons never use ad-hoc size compression across screens.
nonisolated enum AppIconTokens {
    static let headerRowHeight: CGFloat = 56
    static let compactHeaderRowHeight: CGFloat = 48
    static let headerBrandSize: CGFloat = 44
    static let headerActionButtonSize: CGFloat = 40
    static let headerActionAssetSize: CGFloat = 18
    static let headerActionGlyphSize: CGFloat = 16
    static let compactActionButtonSize: CGFloat = 38
    static let feedRailButtonSize: CGFloat = 44
    static let feedRailGlyphSize: CGFloat = 17
    static let chipSymbolSize: CGFloat = 12
    static let heroIllustrationSize: CGFloat = 84
    static let startupBrandSize: CGFloat = 88
    static let startupBrandCornerRadius: CGFloat = 24

    static func scaledAssetSize(for buttonSize: CGFloat) -> CGFloat {
        buttonSize * (headerActionAssetSize / headerActionButtonSize)
    }

    static func scaledGlyphSize(for buttonSize: CGFloat) -> CGFloat {
        buttonSize * (headerActionGlyphSize / headerActionButtonSize)
    }
}
import CoreGraphics

// MARK: - Comic Cover Image
/// Displays a comic cover using the shared async image pipeline without distortion.
struct ComicCoverImage: View {
    let url: String?
    var contentMode: ContentMode = .fill
    var maximumPixelDimension: Int = 1_024

    var body: some View {
        Color.clear
            .overlay {
                ComicAsyncImage(
                    url: url,
                    maximumPixelDimension: maximumPixelDimension,
                    contentMode: contentMode
                )
            }
            .contentShape(Rectangle())
            .clipped()
    }
}

/// Shared legibility scrim for full-bleed comic covers and auto-previews.
struct FullBleedScrimOverlay: View {
    var body: some View {
        ZStack {
            LinearGradient(
                stops: [
                    .init(color: Color.black.opacity(0.62), location: 0.00),
                    .init(color: Color.black.opacity(0.14), location: 0.18),
                    .init(color: .clear, location: 0.32),
                    .init(color: .clear, location: 0.46),
                    .init(color: Color.black.opacity(0.42), location: 0.74),
                    .init(color: Color.black.opacity(0.86), location: 1.00)
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            Color.black.opacity(0.06)
        }
        .allowsHitTesting(false)
    }
}

/// Resolves online and offline image sources with loading placeholders.
struct ComicAsyncImage: View {
    let url: String?
    let offlineComicID: String?
    let offlineChapterID: String?
    let expectedOfflineImageCount: Int?
    let forceOffline: Bool
    let maximumPixelDimension: Int
    let qualityOverride: AppImageQuality?
    let contentMode: ContentMode?
    @State private var image: CGImage?
    @State private var loadedRequestID: String?
    @State private var isLoading = false
    @State private var didFail = false

    private var effectiveQuality: AppImageQuality {
        qualityOverride ?? AppImageQuality.stored
    }

    private var sourceKey: String {
        "\(url ?? "empty")|\(effectiveQuality.rawValue)|\(offlineComicID ?? "")|\(offlineChapterID ?? "")|\(expectedOfflineImageCount ?? 0)|\(forceOffline)"
    }

    private var requestID: String {
        "\(sourceKey)|pixels:\(maximumPixelDimension)"
    }

    init(
        url: String?,
        offlineComicID: String? = nil,
        offlineChapterID: String? = nil,
        expectedOfflineImageCount: Int? = nil,
        forceOffline: Bool = false,
        maximumPixelDimension: Int,
        qualityOverride: AppImageQuality? = nil,
        contentMode: ContentMode? = nil
    ) {
        self.url = url
        self.offlineComicID = offlineComicID
        self.offlineChapterID = offlineChapterID
        self.expectedOfflineImageCount = expectedOfflineImageCount
        self.forceOffline = forceOffline
        self.maximumPixelDimension = maximumPixelDimension
        self.qualityOverride = qualityOverride
        self.contentMode = contentMode

        let quality = qualityOverride ?? AppImageQuality.stored
        let initialSourceKey = "\(url ?? "empty")|\(quality.rawValue)|\(offlineComicID ?? "")|\(offlineChapterID ?? "")|\(expectedOfflineImageCount ?? 0)|\(forceOffline)"
        let initialRequestID = "\(initialSourceKey)|pixels:\(maximumPixelDimension)"
        let cached: CGImage?
        if let url, !url.isEmpty {
            if offlineComicID != nil, offlineChapterID != nil {
                cached = ImageLoader.shared.cachedDecodedImage(
                    sourceKey: initialSourceKey,
                    maximumPixelDimension: maximumPixelDimension
                ) ?? (forceOffline ? nil : ImageLoader.shared.cachedDecodedImage(
                    for: url,
                    quality: quality,
                    maximumPixelDimension: maximumPixelDimension
                ))
            } else {
                cached = ImageLoader.shared.cachedDecodedImage(
                    for: url,
                    quality: quality,
                    maximumPixelDimension: maximumPixelDimension
                )
            }
        } else {
            cached = nil
        }
        _image = State(initialValue: cached)
        _loadedRequestID = State(initialValue: cached != nil ? initialRequestID : nil)
    }
    
    var body: some View {
        Group {
            if let image {
                let pixelAspect = CGSize(
                    width: max(image.width, 1),
                    height: max(image.height, 1)
                )
                let baseImage = Image(decorative: image, scale: 1, orientation: .up)
                    .resizable()
                if let contentMode {
                    baseImage
                        .aspectRatio(pixelAspect, contentMode: contentMode)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    baseImage
                        .aspectRatio(pixelAspect, contentMode: .fit)
                }
            } else {
                placeholder
            }
        }
        .task(id: requestID) {
            if loadedRequestID == requestID, image != nil {
                isLoading = false
                didFail = false
                return
            }
            guard let url, !url.isEmpty else {
                image = nil
                loadedRequestID = nil
                didFail = false
                isLoading = false
                return
            }
            let quality = effectiveQuality
            let useOfflineCache = (forceOffline || !AppReaderSettingsStore.shared.ignoresOfflineContent)
                && offlineComicID != nil
                && offlineChapterID != nil
            if let fastHit = useOfflineCache
                ? ImageLoader.shared.cachedDecodedImage(sourceKey: sourceKey, maximumPixelDimension: maximumPixelDimension)
                : ImageLoader.shared.cachedDecodedImage(for: url, quality: quality, maximumPixelDimension: maximumPixelDimension) {
                image = fastHit
                loadedRequestID = requestID
                didFail = false
                isLoading = false
                return
            }
            image = nil
            loadedRequestID = nil
            didFail = false
            isLoading = true
            do {
                let decodedImage: CGImage?
                if useOfflineCache,
                   let comicID = offlineComicID,
                   let chapterID = offlineChapterID,
                   let localData = await OfflineComicStore.shared.imageData(
                       comicID: comicID,
                       chapterID: chapterID,
                       url: url,
                       quality: quality,
                       expectedImageCount: expectedOfflineImageCount
                   ) {
                    decodedImage = await ImageLoader.shared.decodedImage(
                        from: localData,
                        sourceKey: sourceKey,
                        maximumPixelDimension: maximumPixelDimension
                    )
                } else {
                    decodedImage = try await ImageLoader.shared.loadDecodedImage(
                        from: url,
                        quality: quality,
                        maximumPixelDimension: maximumPixelDimension
                    )
                }
                guard !Task.isCancelled else { return }
                image = decodedImage
                loadedRequestID = decodedImage != nil ? requestID : nil
                didFail = decodedImage == nil
            } catch {
                guard !Task.isCancelled else { return }
                image = nil
                loadedRequestID = nil
                didFail = true
            }
            isLoading = false
        }
        .overlay {
            if isLoading {
                ProgressView()
                    .tint(.white)
                    .padding(10)
                    .background(.black.opacity(0.22), in: Circle())
                    .transition(.scale(scale: 0.72).combined(with: .opacity))
            } else if didFail && image == nil {
                Image(systemName: "wifi.exclamationmark")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.secondary.opacity(0.7))
            }
        }
        .animation(.easeOut(duration: 0.18), value: image != nil)
        .animation(.easeOut(duration: 0.18), value: isLoading)
    }
    
    private var placeholder: some View {
        ZStack {
            Color.gray.opacity(0.12)
            if !isLoading && !didFail {
                Image(systemName: "photo")
                    .font(.system(size: 28))
                    .foregroundStyle(.secondary.opacity(0.5))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Glass Toolbar Background
/// Material background shared by floating reader toolbars.
struct GlassToolbarBackground: View {
    @Environment(\.colorScheme) private var colorScheme
    
    var body: some View {
        Rectangle()
            .fill(.clear)
            .almaGlassEffect(
                in: Rectangle(),
                fallbackTint: Color.white.opacity(colorScheme == .dark ? 0.06 : 0.12),
                fallbackStroke: nil
            )
    }
}

// MARK: - Page Number Tag
/// Compact overlay displaying the current reader page.
struct PageNumberTag: View {
    let text: String
    
    var body: some View {
        Text(text)
            .font(.system(size: 12, weight: .medium, design: .rounded))
            .foregroundStyle(.primary)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .almaGlassEffect(
                in: Capsule(),
                fallbackStroke: Color.white.opacity(0.15)
            )
            .shadow(color: .black.opacity(0.15), radius: 4, x: 0, y: 2)
    }
}

// MARK: - Settings Block
/// Grouped settings container with an optional title.
struct SettingsBlock<Content: View>: View {
    let title: String?
    let content: Content
    
    init(title: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title = title {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
            }
            
            VStack(spacing: 0) {
                content
            }
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color.secondary.opacity(0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(Color.white.opacity(0.05), lineWidth: 0.5)
            )
        }
    }
}

// MARK: - Menu Tile
/// Icon, title, and subtitle row used by settings menus.
struct MenuTile: View {
    let icon: String
    let title: String
    let subtitle: String?
    let value: String?
    let action: (() -> Void)?
    
    init(icon: String, title: String, subtitle: String? = nil, value: String? = nil, action: (() -> Void)? = nil) {
        self.icon = icon
        self.title = title
        self.subtitle = subtitle
        self.value = value
        self.action = action
    }
    
    var body: some View {
        Button(action: { action?() }) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 32, height: 32)
                    .background(Color.accentColor.opacity(0.1))
                    .clipShape(Circle())
                
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(.primary)
                    if let subtitle = subtitle {
                        Text(subtitle)
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                    }
                }
                
                Spacer()
                
                if let value = value {
                    Text(value)
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                }
                
                Image(systemName: "chevron.right")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Liquid Glass Surfaces

/// Plain adaptive background for the three primary tabs: pure black in dark
/// mode, pure white in light mode. Tinted backdrops are reserved for loading.
struct AppTabBackground: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        (colorScheme == .dark ? Color.black : Color.white)
            .ignoresSafeArea()
    }
}

/// Soft, content-first background used by loading and startup surfaces.
struct AppGlassBackdrop: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            baseColor
            LinearGradient(
                colors: [
                    Color.almaMint.opacity(colorScheme == .dark ? 0.30 : 0.18),
                    Color.clear
                ],
                startPoint: .topLeading,
                endPoint: .center
            )
            RadialGradient(
                colors: [
                    Color(red: 0.98, green: 0.55, blue: 0.72).opacity(colorScheme == .dark ? 0.20 : 0.16),
                    Color.clear
                ],
                center: .topTrailing,
                startRadius: 10,
                endRadius: 420
            )
            RadialGradient(
                colors: [
                    Color(red: 0.44, green: 0.72, blue: 1.0).opacity(colorScheme == .dark ? 0.18 : 0.13),
                    Color.clear
                ],
                center: .bottomLeading,
                startRadius: 20,
                endRadius: 460
            )
        }
        .ignoresSafeArea()
    }

    private var baseColor: Color {
        #if canImport(UIKit)
        Color(uiColor: .systemBackground)
        #elseif canImport(AppKit)
        Color(nsColor: .windowBackgroundColor)
        #else
        Color.white
        #endif
    }
}

/// Grouped glass card with a soft specular edge.
struct GlassCard<Content: View>: View {
    var cornerRadius: CGFloat = 26
    var padding: CGFloat = 18
    var content: Content
    @Environment(\.colorScheme) private var colorScheme

    init(
        cornerRadius: CGFloat = 26,
        padding: CGFloat = 18,
        @ViewBuilder content: () -> Content
    ) {
        self.cornerRadius = cornerRadius
        self.padding = padding
        self.content = content()
    }

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .almaGlassEffect(
                in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous),
                fallbackTint: Color.white.opacity(colorScheme == .dark ? 0.07 : 0.22),
                fallbackStroke: Color.white.opacity(colorScheme == .dark ? 0.20 : 0.55)
            )
            .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.28 : 0.08), radius: 18, x: 0, y: 8)
    }
}

private struct ClearGlassIconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Circle())
            .scaleEffect(configuration.isPressed ? 0.94 : 1.0)
            .opacity(configuration.isPressed ? 0.76 : 1.0)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

/// Circular glass control used over immersive imagery and adaptive tab headers.
struct GlassIconButton: View {
    let systemImage: String
    var assetName: String? = nil
    var size: CGFloat = AppIconTokens.headerActionButtonSize
    var tint: Color = .primary
    var badge: String?
    var fallbackTint: Color? = nil
    var fallbackStroke: Color? = nil
    var action: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let assetSide = AppIconTokens.scaledAssetSize(for: size)
        let glyphSize = AppIconTokens.scaledGlyphSize(for: size)
        let resolvedStroke = fallbackStroke
            ?? Color.primary.opacity(colorScheme == .dark ? 0.24 : 0.14)
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(Color.primary.opacity(0.001))

                if let assetName {
                    Image(assetName)
                        .renderingMode(.template)
                        .resizable()
                        .scaledToFit()
                        .frame(width: assetSide, height: assetSide)
                        .foregroundStyle(tint)
                } else {
                    Image(systemName: systemImage)
                        .font(.system(size: glyphSize, weight: .semibold))
                        .foregroundStyle(tint)
                }
                if let badge {
                    Text(badge)
                        .font(.system(size: 9, weight: .bold, design: .rounded))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .almaGlassEffect(in: Capsule(), variant: .clear)
                        .offset(y: size * 0.34)
                }
            }
            .frame(width: size, height: size)
            .contentShape(Circle())
            .almaGlassEffect(
                in: Circle(),
                variant: .clear,
                interactive: false,
                fallbackFill: AnyShapeStyle(Color.clear),
                fallbackTint: fallbackTint ?? .clear,
                fallbackStroke: resolvedStroke
            )
            .shadow(color: .black.opacity(0.08), radius: 6, x: 0, y: 2)
        }
        .buttonStyle(ClearGlassIconButtonStyle())
    }
}

/// Capsule glass button with an icon and label.
struct GlassCapsuleButton: View {
    let title: String
    var systemImage: String?
    var isProminent: Bool = false
    var action: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 14, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: 14.5, weight: .semibold, design: .rounded))
            }
            .foregroundStyle(isProminent ? Color.white : Color.primary)
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
            .almaGlassEffect(
                in: Capsule(style: .continuous),
                tint: isProminent ? Color.almaMint : nil,
                interactive: true,
                fallbackFill: isProminent
                    ? AnyShapeStyle(Color.almaMint)
                    : AnyShapeStyle(Material.ultraThinMaterial),
                fallbackTint: Color.white.opacity(colorScheme == .dark ? 0.07 : 0.16),
                fallbackStroke: Color.white.opacity(isProminent ? 0.24 : (colorScheme == .dark ? 0.18 : 0.42))
            )
            .shadow(color: .black.opacity(0.12), radius: 8, x: 0, y: 4)
        }
        .buttonStyle(.plain)
    }
}
