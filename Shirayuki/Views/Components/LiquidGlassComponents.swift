import SwiftUI
import CoreGraphics

// MARK: - Comic Cover Image
/// Displays a comic cover using the shared async image pipeline.
struct ComicCoverImage: View {
    let url: String?
    var contentMode: ContentMode = .fill
    
    var body: some View {
        Rectangle()
            .fill(Color.clear)
            .overlay {
                ComicAsyncImage(url: url, maximumPixelDimension: 1_024)
                    .modifier(ComicImageScaling(contentMode: contentMode))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .contentShape(Rectangle())
            .clipped()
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
    @State private var image: CGImage?
    @State private var isLoading = false
    @State private var didFail = false

    private var sourceKey: String {
        "\(url ?? "empty")|\(AppImageQuality.stored.rawValue)|\(offlineComicID ?? "")|\(offlineChapterID ?? "")|\(expectedOfflineImageCount ?? 0)|\(forceOffline)"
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
        maximumPixelDimension: Int
    ) {
        self.url = url
        self.offlineComicID = offlineComicID
        self.offlineChapterID = offlineChapterID
        self.expectedOfflineImageCount = expectedOfflineImageCount
        self.forceOffline = forceOffline
        self.maximumPixelDimension = maximumPixelDimension
    }
    
    var body: some View {
        Group {
            if let image {
                Image(decorative: image, scale: 1, orientation: .up)
                    .resizable()
            } else {
                placeholder
            }
        }
        .task(id: requestID) {
            image = nil
            didFail = false
            guard let url else {
                isLoading = false
                return
            }
            isLoading = true
            let quality = AppImageQuality.stored
            do {
                let decodedImage: CGImage?
                if (forceOffline || !AppReaderSettingsStore.shared.ignoresOfflineContent),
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
                didFail = decodedImage == nil
            } catch {
                guard !Task.isCancelled else { return }
                image = nil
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
        .animation(.interpolatingSpring(stiffness: 240, damping: 22), value: image != nil)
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
    }
}

private struct ComicImageScaling: ViewModifier {
    let contentMode: ContentMode

    func body(content: Content) -> some View {
        switch contentMode {
        case .fill:
            content.scaledToFill()
        case .fit:
            content.scaledToFit()
        }
    }
}

// MARK: - Glass Toolbar Background
/// Material background shared by floating reader toolbars.
struct GlassToolbarBackground: View {
    @Environment(\.colorScheme) private var colorScheme
    
    var body: some View {
        Rectangle()
            .fill(.ultraThinMaterial)
            .overlay(
                LinearGradient(
                    colors: [
                        Color.white.opacity(colorScheme == .dark ? 0.06 : 0.12),
                        Color.white.opacity(0.02)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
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
            .background(
                ZStack {
                    Capsule()
                        .fill(.ultraThinMaterial)
                    Capsule()
                        .stroke(Color.white.opacity(0.15), lineWidth: 0.5)
                }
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

/// Soft, content-first background used by the tab surfaces.
struct AppGlassBackdrop: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            baseColor
            LinearGradient(
                colors: [
                    Color.accentColor.opacity(colorScheme == .dark ? 0.30 : 0.18),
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
            .background {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .overlay {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [
                                        Color.white.opacity(colorScheme == .dark ? 0.07 : 0.22),
                                        Color.white.opacity(0.01)
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                    }
            }
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(colorScheme == .dark ? 0.20 : 0.55),
                                Color.white.opacity(0.06)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.8
                    )
            }
            .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.28 : 0.08), radius: 18, x: 0, y: 8)
    }
}

/// Circular glass control used over immersive imagery.
struct GlassIconButton: View {
    let systemImage: String
    var size: CGFloat = 44
    var tint: Color = .primary
    var badge: String?
    var action: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(.ultraThinMaterial)
                    .overlay {
                        Circle()
                            .fill(Color.white.opacity(colorScheme == .dark ? 0.08 : 0.18))
                    }
                    .overlay {
                        Circle()
                            .stroke(Color.white.opacity(colorScheme == .dark ? 0.22 : 0.55), lineWidth: 0.8)
                    }
                Image(systemName: systemImage)
                    .font(.system(size: size * 0.38, weight: .semibold))
                    .foregroundStyle(tint)
                if let badge {
                    Text(badge)
                        .font(.system(size: 9, weight: .bold, design: .rounded))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(.ultraThinMaterial, in: Capsule())
                        .offset(y: size * 0.34)
                }
            }
            .frame(width: size, height: size)
            .shadow(color: .black.opacity(0.18), radius: 10, x: 0, y: 5)
        }
        .buttonStyle(.plain)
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
            .background {
                if isProminent {
                    Capsule(style: .continuous)
                        .fill(Color.accentColor)
                        .overlay {
                            Capsule(style: .continuous)
                                .fill(
                                    LinearGradient(
                                        colors: [Color.white.opacity(0.22), Color.clear],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )
                        }
                } else {
                    Capsule(style: .continuous)
                        .fill(.ultraThinMaterial)
                        .overlay {
                            Capsule(style: .continuous)
                                .fill(Color.white.opacity(colorScheme == .dark ? 0.07 : 0.16))
                        }
                }
            }
            .overlay {
                Capsule(style: .continuous)
                    .stroke(Color.white.opacity(isProminent ? 0.24 : (colorScheme == .dark ? 0.18 : 0.42)), lineWidth: 0.8)
            }
            .shadow(color: .black.opacity(0.12), radius: 8, x: 0, y: 4)
        }
        .buttonStyle(.plain)
    }
}
