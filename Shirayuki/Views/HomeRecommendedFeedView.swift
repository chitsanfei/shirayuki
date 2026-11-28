import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// The immersive "推荐" surface. Each page is one comic; swiping vertically
/// advances the feed. The first comic is a random pick from a chart, then the
/// stream continues in "最新" order.
struct HomeRecommendedFeedView: View {
    @ObservedObject var viewModel: HomeViewModel
    @ObservedObject private var localization = AppLocalization.shared
    @ObservedObject private var preferences = FeedPreferenceStore.shared
    @ObservedObject private var autoPreviewSettings = FeedAutoPreviewStore.shared
    @StateObject private var autoPreview = FeedAutoPreviewController()
    @EnvironmentObject private var navigation: AppNavigationCoordinator
    @EnvironmentObject private var blockedWords: UserDefaultsBlockedWordRepository
    @Environment(\.glassTabBarReservedHeight) private var tabBarReserved
    #if os(iOS)
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    #endif

    let onOpenReader: (ComicSummary) -> Void
    let onOpenDetail: (ComicSummary) -> Void
    let onSearch: () -> Void
    let onShowCategories: () -> Void
    let onShowMemory: () -> Void
    var isCategoriesActive: Bool = false
    var onModeSelected: ((HomeDisplayMode) -> Void)? = nil
    var onStepMode: ((Int) -> Void)? = nil

    @State private var currentComicID: String?
    @State private var commentsComicID: String?
    @State private var favoriteBusyIDs: Set<String> = []
    @State private var toastMessage: String?
    @State private var pageEnteredAt = Date()
    @State private var interactedComicID: String?
    @State private var evaluatedPageIDs: Set<String> = []

    private var visibleComics: [ComicSummary] {
        viewModel.visibleComics(for: blockedWords.currentSnapshot)
    }

    private var activeComic: ComicSummary? {
        if let currentComicID,
           let match = visibleComics.first(where: { $0.id == currentComicID }) {
            return match
        }
        return visibleComics.first
    }

    private var isCompactHeight: Bool {
        #if os(iOS)
        verticalSizeClass == .compact
        #else
        false
        #endif
    }

    var body: some View {
        GeometryReader { geometry in
            let insets = geometry.safeAreaInsets
            let pageWidth = geometry.size.width
            let pageHeight = geometry.size.height + insets.top + insets.bottom

            ZStack {
                Color.black.ignoresSafeArea()

                if visibleComics.isEmpty {
                    feedStateView
                } else {
                    pager(pageWidth: pageWidth, pageHeight: pageHeight)
                }

                autoPreviewLayer

                topChrome
                    .frame(maxHeight: .infinity, alignment: .top)

                if !visibleComics.isEmpty {
                    bottomChrome
                        .frame(maxHeight: .infinity, alignment: .bottom)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .animation(.easeInOut(duration: 0.25), value: autoPreview.hasImages)
            .animation(.easeInOut(duration: 0.25), value: autoPreview.currentIndex)
        }
        .background(Color.black)
        #if os(iOS)
        .toolbar(.hidden, for: .navigationBar)
        #endif
        .navigationDestination(item: $commentsComicID) { comicID in
            ComicCommentsView(comicID: comicID)
        }
        .glassToast(
            message: toastMessage,
            systemImage: "checkmark.circle.fill",
            bottomPadding: tabBarReserved + 96
        )
        .onAppear {
            ensureCurrentComic(ids: visibleComics.map(\.id))
            pageEnteredAt = Date()
        }
        .onChange(of: visibleComics.map(\.id)) { _, ids in
            ensureCurrentComic(ids: ids)
            if viewModel.shouldLoadFilteredPage(for: blockedWords.currentSnapshot) {
                Task { await viewModel.loadNextPage() }
            }
        }
        .onChange(of: currentComicID) { oldValue, _ in
            evaluateDeparture(from: oldValue)
            pageEnteredAt = Date()
            interactedComicID = nil
            loadMoreIfNeeded()
        }
        .onChange(of: viewModel.isLoading) { _, isLoading in
            guard !isLoading else { return }
            if visibleComics.isEmpty,
               viewModel.shouldLoadFilteredPage(for: blockedWords.currentSnapshot) {
                Task { await viewModel.loadNextPage() }
            } else {
                loadMoreIfNeeded()
            }
        }
        .task(id: previewTaskKey) {
            guard autoPreviewSettings.isEnabled, let comic = activeComic else {
                autoPreview.stop()
                return
            }
            autoPreview.start(
                comicID: comic.id,
                interval: autoPreviewSettings.interval,
                quality: autoPreviewSettings.quality,
                pageCount: autoPreviewSettings.pageCount
            )
        }
        .onDisappear {
            autoPreview.stop()
        }
    }

    private var previewTaskKey: String {
        let comicID = activeComic?.id ?? "none"
        return "\(comicID)|\(autoPreviewSettings.isEnabled)|\(autoPreviewSettings.interval.rawValue)|\(autoPreviewSettings.quality.rawValue)|\(autoPreviewSettings.pageCount)"
    }

    @ViewBuilder
    private var autoPreviewLayer: some View {
        if autoPreviewSettings.isEnabled,
           let activeComic,
           autoPreview.comicID == activeComic.id {
            if autoPreview.hasImages,
               autoPreview.images.indices.contains(autoPreview.currentIndex) {
                FeedAutoPreviewPage(
                    image: autoPreview.images[autoPreview.currentIndex],
                    index: autoPreview.currentIndex,
                    total: autoPreview.images.count,
                    imageQuality: autoPreviewSettings.quality
                )
                .id("\(activeComic.id)-\(autoPreview.currentIndex)")
                .transition(.opacity)
            } else if autoPreview.isLoading {
                FeedAutoPreviewLoadingBadge()
                    .padding(.top, isCompactHeight ? 82 : 124)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .transition(.opacity)
            }
        }
    }

    // MARK: - Pager

    private func pager(pageWidth: CGFloat, pageHeight: CGFloat) -> some View {
        ScrollView(.vertical, showsIndicators: false) {
            LazyVStack(spacing: 0) {
                ForEach(visibleComics) { comic in
                    FeedArtworkView(comic: comic)
                        .frame(width: pageWidth, height: pageHeight)
                        .clipped()
                        .contentShape(Rectangle())
                        .onTapGesture {
                            openReader(comic)
                        }
                        .accessibilityAddTraits(.isButton)
                        .accessibilityLabel(comic.title)
                        .accessibilityHint(localization.text("feed.read"))
                        .id(comic.id)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $currentComicID)
        .scrollIndicators(.hidden)
        .contentMargins(.vertical, 0, for: .scrollContent)
        .ignoresSafeArea()
        .homeModeSwipe { direction in
            onStepMode?(direction)
        }
        .onAppear {
            ensureCurrentComic(ids: visibleComics.map(\.id))
        }
    }

    // MARK: - Chrome

    private var topChrome: some View {
        HomeHeaderBlock(
            viewModel: viewModel,
            style: .immersive,
            isCategoriesActive: isCategoriesActive,
            onSearch: onSearch,
            onShowCategories: onShowCategories,
            onShowMemory: onShowMemory,
            onModeSelected: onModeSelected
        )
    }

    @ViewBuilder
    private var bottomChrome: some View {
        if let comic = activeComic {
            HStack(alignment: .bottom, spacing: 12) {
                VStack(alignment: .leading, spacing: isCompactHeight ? 7 : 10) {
                    if !isCompactHeight, !(comic.tags + comic.categories).isEmpty {
                        HStack(spacing: 6) {
                            ForEach(Array((comic.tags + comic.categories).prefix(3)), id: \.self) { tag in
                                Text(tag)
                                    .font(.system(size: 11, weight: .medium))
                                    .lineLimit(1)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4)
                                    .almaGlassEffect(
                                        in: Capsule(),
                                        fallbackTint: Color.black.opacity(0.20),
                                        fallbackStroke: Color.white.opacity(0.18)
                                    )
                            }
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { openReader(comic) }
                    }

                    Text(comic.title)
                        .font(.system(size: isCompactHeight ? 23 : 30, weight: .bold, design: .rounded))
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .shadow(color: .black.opacity(0.45), radius: 10, y: 2)
                        .contentShape(Rectangle())
                        .onTapGesture { openReader(comic) }

                    if !isCompactHeight {
                        HStack(spacing: 6) {
                            Text(comic.author)
                                .lineLimit(1)
                            Text("·")
                            Text("\(comic.epsCount) \(localization.text("feed.stats.chapters"))")
                            Text("·")
                            Text("\(comic.pagesCount) \(localization.text("feed.stats.pages"))")
                            Text("·")
                            Text("\(comic.likesCount.formatted(.number.notation(.compactName))) \(localization.text("feed.stats.likes"))")
                        }
                        .font(.system(size: 12, weight: .medium))
                        .opacity(0.78)
                        .lineLimit(1)
                        .contentShape(Rectangle())
                        .onTapGesture { openReader(comic) }
                    }

                    HStack(spacing: 9) {
                        feedPrimaryButton(
                            title: localization.text("feed.read"),
                            systemImage: "play.fill"
                        ) {
                            openReader(comic)
                        }
                        feedSecondaryButton(
                            title: localization.text("feed.ask"),
                            systemImage: "sparkles"
                        ) {
                            askAgent(about: comic)
                        }
                    }

                    if !isCompactHeight {
                        HStack(spacing: 5) {
                            Image(systemName: "chevron.up")
                                .font(.system(size: 9, weight: .bold))
                            Text(localization.text("feed.hint"))
                                .font(.system(size: 10.5, weight: .medium, design: .rounded))
                        }
                        .opacity(0.5)
                        .padding(.top, 1)
                    }
                }

                Spacer(minLength: 0)

                LiquidGlassGroup(spacing: 12) {
                    VStack(spacing: isCompactHeight ? 9 : 15) {
                        railButton(
                            systemImage: preferences.isFavorited(comic.id) ? "heart.fill" : "heart",
                            label: preferences.isFavorited(comic.id)
                                ? localization.text("feed.favorited")
                                : localization.text("feed.favorite"),
                            tint: preferences.isFavorited(comic.id) ? Color.pink : Color.white,
                            isBusy: favoriteBusyIDs.contains(comic.id)
                        ) {
                            toggleFavorite(comic)
                        }

                        railButton(
                            systemImage: "bubble.left",
                            label: localization.text("feed.comments")
                        ) {
                            interactedComicID = comic.id
                            commentsComicID = comic.id
                        }

                        railButton(
                            systemImage: "text.book.closed",
                            label: localization.text("feed.detail")
                        ) {
                            openDetail(comic)
                        }

                        railButton(
                            systemImage: "sparkles",
                            label: localization.text("feed.ask")
                        ) {
                            askAgent(about: comic)
                        }
                    }
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 18)
            .padding(.bottom, tabBarReserved + 4)
            .shadow(color: .black.opacity(0.35), radius: 12, y: 3)
        }
    }

    private var feedStateView: some View {
        ZStack {
            LinearGradient(
                colors: [Color.black, Color(red: 0.09, green: 0.08, blue: 0.14)],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()

            RadialGradient(
                colors: [Color.accentColor.opacity(0.34), .clear],
                center: .topTrailing,
                startRadius: 20,
                endRadius: 420
            )
            .ignoresSafeArea()

            VStack(spacing: 14) {
                if viewModel.isLoading {
                    ProgressView()
                        .controlSize(.large)
                        .tint(.white)
                    Text(localization.text("feed.loading"))
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.white.opacity(0.8))
                } else if let errorMessage = viewModel.errorMessage {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 34, weight: .medium))
                        .foregroundStyle(.orange)
                    Text(localization.text("feed.error"))
                        .font(.system(size: 19, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                    Text(errorMessage)
                        .font(.system(size: 12.5))
                        .foregroundStyle(.white.opacity(0.65))
                        .multilineTextAlignment(.center)
                        .lineLimit(4)
                    Button {
                        Task { await viewModel.loadComics(reset: true) }
                    } label: {
                        Text(localization.text("common.reload"))
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 10)
                            .background(Color.white.opacity(0.9), in: Capsule())
                    }
                    .buttonStyle(.plain)
                } else {
                    Image(systemName: "book.closed")
                        .font(.system(size: 36, weight: .regular))
                        .foregroundStyle(.white.opacity(0.65))
                    Text(localization.text(viewModel.resultsHiddenAtTerminal(for: blockedWords.currentSnapshot)
                                          ? "feed.filterHidden"
                                          : "feed.empty.title"))
                        .font(.system(size: 19, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                    Text(localization.text("feed.empty.subtitle"))
                        .font(.system(size: 12.5))
                        .foregroundStyle(.white.opacity(0.62))
                        .multilineTextAlignment(.center)
                }
            }
            .padding(26)
            .almaGlassEffect(
                in: RoundedRectangle(cornerRadius: 28, style: .continuous),
                fallbackStroke: Color.white.opacity(0.18)
            )
            .padding(.horizontal, 34)
        }
    }

    // MARK: - Small controls

    private func railButton(
        systemImage: String,
        label: String,
        tint: Color = .white,
        isBusy: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                ZStack {
                    if isBusy {
                        ProgressView()
                            .controlSize(.small)
                            .tint(.white)
                    } else {
                        Image(systemName: systemImage)
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(tint)
                    }
                }
                .frame(width: 44, height: 44)
                .almaGlassEffect(
                    in: Circle(),
                    interactive: true,
                    fallbackTint: Color.black.opacity(0.26),
                    fallbackStroke: Color.white.opacity(0.22)
                )
                .shadow(color: .black.opacity(0.28), radius: 9, y: 4)

                Text(label)
                    .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(1)
            }
            .frame(width: 56)
        }
        .buttonStyle(.plain)
        .disabled(isBusy)
    }

    private func feedPrimaryButton(
        title: String,
        systemImage: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(.system(size: 12, weight: .bold))
                Text(title)
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 18)
            .padding(.vertical, 11)
            .almaGlassEffect(
                in: Capsule(),
                tint: Color.accentColor,
                interactive: true,
                fallbackFill: AnyShapeStyle(Color.accentColor),
                fallbackStroke: Color.white.opacity(0.24)
            )
            .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
        }
        .buttonStyle(.plain)
    }

    private func feedSecondaryButton(
        title: String,
        systemImage: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(.system(size: 12, weight: .semibold))
                Text(title)
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
            .almaGlassEffect(
                in: Capsule(),
                interactive: true,
                fallbackTint: Color.black.opacity(0.26),
                fallbackStroke: Color.white.opacity(0.24)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Actions

    private func openReader(_ comic: ComicSummary) {
        interactedComicID = comic.id
        evaluatedPageIDs.insert(comic.id)
        onOpenReader(comic)
    }

    private func openDetail(_ comic: ComicSummary) {
        interactedComicID = comic.id
        evaluatedPageIDs.insert(comic.id)
        onOpenDetail(comic)
    }

    private func askAgent(about comic: ComicSummary) {
        preferences.record(.open, comic: comic)
        interactedComicID = comic.id
        evaluatedPageIDs.insert(comic.id)
        navigation.routeToChat(
            prompt: localization.text("feed.ask.prompt", comic.title)
        )
    }

    private func toggleFavorite(_ comic: ComicSummary) {
        guard !favoriteBusyIDs.contains(comic.id) else { return }
        favoriteBusyIDs.insert(comic.id)
        let wasFavorited = preferences.isFavorited(comic.id)
        interactedComicID = comic.id
        evaluatedPageIDs.insert(comic.id)
        #if os(iOS)
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        #endif

        Task { @MainActor in
            defer { favoriteBusyIDs.remove(comic.id) }
            do {
                _ = try await PicaAPIService.shared.favoriteComic(id: comic.id)
                if wasFavorited {
                    preferences.record(.unfavorite, comic: comic)
                    showToast(localization.text("feed.unfavorited"))
                } else {
                    preferences.record(.favorite, comic: comic)
                    showToast(localization.text("feed.savedToast"))
                }
            } catch {
                showToast(localization.text("feed.errorToast"))
            }
        }
    }

    private func showToast(_ text: String) {
        toastMessage = text
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_700_000_000)
            if toastMessage == text {
                toastMessage = nil
            }
        }
    }

    // MARK: - Feed bookkeeping

    private func ensureCurrentComic(ids: [String]) {
        guard let first = ids.first else {
            currentComicID = nil
            return
        }
        if let currentComicID, ids.contains(currentComicID) {
            return
        }
        currentComicID = first
        pageEnteredAt = Date()
    }

    private func evaluateDeparture(from oldID: String?) {
        guard let oldID, !evaluatedPageIDs.contains(oldID) else { return }
        guard let comic = visibleComics.first(where: { $0.id == oldID }) else { return }
        evaluatedPageIDs.insert(oldID)
        guard interactedComicID != oldID else { return }
        let dwell = Date().timeIntervalSince(pageEnteredAt)
        if dwell >= 2.5 {
            preferences.record(.impression, comic: comic)
        } else if dwell < 0.9, viewModel.comics.count > 1 {
            preferences.record(.skip, comic: comic)
        }
    }

    private func loadMoreIfNeeded() {
        guard let currentComicID,
              let index = visibleComics.firstIndex(where: { $0.id == currentComicID }),
              index >= max(visibleComics.count - 2, 0) else { return }
        Task { await viewModel.loadNextPage() }
    }

}

// MARK: - Artwork

/// Full-bleed cover with cinematic gradients. On wide screens the cover floats
/// as a portrait card over a blurred backdrop instead of being cropped.
struct FeedArtworkView: View {
    let comic: ComicSummary

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                if comic.thumb.url.isEmpty {
                    fallbackCover
                } else if geometry.size.width > geometry.size.height * 1.05 {
                    ComicCoverImage(url: comic.thumb.url)
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .blur(radius: 26)
                        .opacity(0.55)
                        .clipped()

                    ComicCoverImage(url: comic.thumb.url)
                        .frame(
                            width: geometry.size.height * 0.62,
                            height: geometry.size.height * 0.84
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 30, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 30, style: .continuous)
                                .stroke(Color.white.opacity(0.16), lineWidth: 0.8)
                        }
                        .shadow(color: .black.opacity(0.45), radius: 30, y: 18)
                } else {
                    ComicCoverImage(url: comic.thumb.url)
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()
                }

                LinearGradient(
                    colors: [
                        Color.black.opacity(0.62),
                        Color.black.opacity(0.12),
                        .clear
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 260)
                .frame(maxHeight: .infinity, alignment: .top)

                LinearGradient(
                    colors: [
                        .clear,
                        Color.black.opacity(0.45),
                        Color.black.opacity(0.88)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 540)
                .frame(maxHeight: .infinity, alignment: .bottom)

                Color.black.opacity(0.08)
            }
        }
    }

    private var fallbackCover: some View {
        let seed = comic.id.utf8.reduce(0) { ($0 &* 31 &+ Int($1)) & 0xFFFF }
        let hue = Double(seed % 360) / 360
        return ZStack {
            LinearGradient(
                colors: [
                    Color(hue: hue, saturation: 0.42, brightness: 0.42),
                    Color(hue: hue, saturation: 0.55, brightness: 0.16)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Text(String(comic.title.prefix(1)))
                .font(.system(size: 120, weight: .black, design: .rounded))
                .foregroundStyle(.white.opacity(0.12))
        }
    }
}