import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

private enum ReaderLayout {
    static let topToolbarHeight: CGFloat = 64
    static let bottomToolbarHeight: CGFloat = 190
    static let bottomToolbarVisibleOffset: CGFloat = 186
    static let bottomToolbarHiddenOffset: CGFloat = 22
}

/// Full-screen reader shell coordinating content, controls, sheets, and errors.
struct ReaderView: View {
    @StateObject var viewModel: ReaderViewModel
    /// Allows the feed to present the reader inline with a custom transition.
    /// When nil, the reader keeps the standard modal dismissal behavior.
    var onClose: (() -> Void)? = nil
    /// Used when the feed presents the reader inline and the outer layer
    /// already consumed the window safe area.
    var safeAreaOverride: EdgeInsets? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var agentRuntime: AgentRuntime
    @State private var showChapterSheet = false
    @State private var showReaderSettings = false
    
    var body: some View {
        GeometryReader { geometry in
            let safeArea = safeAreaOverride ?? geometry.safeAreaInsets
            ZStack {
                Color.black.ignoresSafeArea()
                
                readerContent
                
                if viewModel.showPageNumbers && !viewModel.images.isEmpty {
                    VStack {
                        Spacer()
                        HStack {
                            PageNumberTag(text: "\(viewModel.currentPageIndex + 1) / \(viewModel.images.count)")
                                .padding(.leading, 16)
                                .padding(.bottom, shouldShowBottomToolbar ? safeArea.bottom + ReaderLayout.bottomToolbarVisibleOffset : safeArea.bottom + ReaderLayout.bottomToolbarHiddenOffset)
                            Spacer()
                        }
                    }
                    .opacity(shouldShowBottomToolbar ? 0 : 1)
                    .offset(y: shouldShowBottomToolbar ? 10 : 0)
                    .allowsHitTesting(!shouldShowBottomToolbar)
                    .animation(.easeInOut(duration: 0.2), value: shouldShowBottomToolbar)
                }
                
                ReaderTopToolbar(
                    viewModel: viewModel,
                    topInset: safeArea.top,
                    isVisible: shouldShowTopToolbar,
                    onBack: closeReader,
                    onSettings: { showReaderSettings = true }
                )
                
                ReaderBottomToolbar(
                    viewModel: viewModel,
                    bottomInset: safeArea.bottom,
                    isVisible: shouldShowBottomToolbar,
                    onChapterTap: { showChapterSheet = true }
                )

            }
            .ignoresSafeArea()
            .glassToast(
                message: viewModel.offlineSourceMessage,
                systemImage: "internaldrive.fill",
                bottomPadding: safeArea.bottom + 90
            )
            #if os(iOS)
            .statusBar(hidden: !shouldShowTopToolbar)
            #endif
            .sheet(isPresented: $showChapterSheet) {
                ChapterListSheet(viewModel: viewModel)
            }
            .sheet(isPresented: $showReaderSettings) {
                ReaderSettingsSheet(viewModel: viewModel)
            }
            .task {
                agentRuntime.registerReaderSurface(viewModel)
                viewModel.startInitialLoadIfNeeded()
                viewModel.recordMemorySignalIfNeeded()
            }
            .onChange(of: scenePhase) { _, phase in
                switch phase {
                case .inactive, .background:
                    viewModel.persistProgressNow()
                case .active:
                    break
                @unknown default:
                    break
                }
            }
            .onDisappear {
                agentRuntime.unregisterReaderSurface(viewModel)
                viewModel.cancelOngoingWork()
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("readerSurface")
        }
        .agentSurfaceHost(context: readerContext)
        #if os(iOS)
        .toolbar(.hidden, for: .tabBar)
        #endif
    }

    private var readerContext: AgentPageContext {
        .reader(
            comicID: viewModel.comic.id,
            chapterID: viewModel.currentChapter?.id,
            pageIndex: viewModel.currentPageIndex
        )
    }

    @ViewBuilder
    private var readerContent: some View {
        if !viewModel.images.isEmpty {
            Group {
                switch viewModel.readMode {
                case .vertical:
                    VerticalReader(viewModel: viewModel)
                case .horizontal:
                    HorizontalReader(viewModel: viewModel)
                }
            }
            .id(viewModel.readMode)
            .transition(
                .asymmetric(
                    insertion: .scale(scale: 0.94, anchor: .center).combined(with: .opacity),
                    removal: .scale(scale: 1.06, anchor: .center).combined(with: .opacity)
                )
            )
            .animation(
                .interpolatingSpring(stiffness: 170, damping: 24),
                value: viewModel.readMode
            )
        } else if viewModel.isLoading {
            ReaderLoadingState(onClose: closeReader)
        } else if let errorMessage = viewModel.errorMessage {
            ReaderErrorState(
                message: errorMessage,
                retry: viewModel.retryInitialLoad,
                onClose: closeReader
            )
        } else {
            ReaderLoadingState(onClose: closeReader)
        }
    }

    private var shouldShowTopToolbar: Bool {
        viewModel.showToolbar || viewModel.images.isEmpty || viewModel.isLoading || viewModel.errorMessage != nil
    }

    private var shouldShowBottomToolbar: Bool {
        viewModel.showToolbar && !viewModel.images.isEmpty
    }

    private func closeReader() {
        viewModel.cancelOngoingWork()
        if let onClose {
            onClose()
        } else {
            dismiss()
        }
    }
}

private struct ReaderPageFrame: Equatable {
    let index: Int
    let frame: CGRect
}

private struct ReaderPageFramePreferenceKey: PreferenceKey {
    static var defaultValue: [ReaderPageFrame] = []
    
    static func reduce(value: inout [ReaderPageFrame], nextValue: () -> [ReaderPageFrame]) {
        value.append(contentsOf: nextValue())
    }
}

/// Vertical edge positions used to detect an extra swipe past the first/last page.
private struct ReaderVerticalEdgeMetrics: Equatable {
    var top: CGFloat?
    var bottom: CGFloat?

    static let zero = ReaderVerticalEdgeMetrics(top: nil, bottom: nil)
}

private struct ReaderVerticalEdgePreferenceKey: PreferenceKey {
    static var defaultValue = ReaderVerticalEdgeMetrics.zero

    static func reduce(
        value: inout ReaderVerticalEdgeMetrics,
        nextValue: () -> ReaderVerticalEdgeMetrics
    ) {
        let next = nextValue()
        if let top = next.top {
            value.top = top
        }
        if let bottom = next.bottom {
            value.bottom = bottom
        }
    }
}

/// Vertically scrolling reader with zoom and visible-page tracking.
struct VerticalReader: View {
    @ObservedObject var viewModel: ReaderViewModel
    @State private var scale: CGFloat = 1.0
    @State private var lastScale: CGFloat = 1.0
    @State private var edgeMetrics = ReaderVerticalEdgeMetrics.zero
    @State private var isAtTop = false
    @State private var isAtBottom = false
    @State private var dragTracking = false
    @State private var dragStartedAtTop = false
    @State private var dragStartedAtBottom = false
    
    var body: some View {
        ScrollViewReader { proxy in
            GeometryReader { geometry in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        verticalEdgeSentinel(isTop: true)

                        ForEach(Array(viewModel.images.enumerated()), id: \.element.uid) { index, image in
                            ComicAsyncImage(
                                url: image.url,
                                offlineComicID: viewModel.comic.id,
                                offlineChapterID: viewModel.currentChapter?.id,
                                expectedOfflineImageCount: viewModel.images.count,
                                forceOffline: viewModel.offlineOnly,
                                maximumPixelDimension: 4_096
                            )
                                .aspectRatio(contentMode: .fit)
                                .frame(maxWidth: .infinity)
                                .scaleEffect(scale)
                                .id(index)
                                .background {
                                    GeometryReader { pageGeometry in
                                        Color.clear.preference(
                                            key: ReaderPageFramePreferenceKey.self,
                                            value: [
                                                ReaderPageFrame(
                                                    index: index,
                                                    frame: pageGeometry.frame(in: .named("readerVerticalScroll"))
                                                )
                                            ]
                                        )
                                    }
                                }
                        }

                        verticalEdgeSentinel(isTop: false)
                    }
                }
                .coordinateSpace(name: "readerVerticalScroll")
                .onPreferenceChange(ReaderPageFramePreferenceKey.self) { frames in
                    updateCurrentPage(using: frames, viewportHeight: geometry.size.height)
                }
                .onPreferenceChange(ReaderVerticalEdgePreferenceKey.self) { metrics in
                    edgeMetrics = metrics
                    isAtTop = (metrics.top ?? 0) >= -8
                    if let bottom = metrics.bottom {
                        isAtBottom = bottom <= geometry.size.height + 32
                    } else {
                        isAtBottom = false
                    }
                }
                .onChange(of: viewModel.scrollTargetPage) { _, target in
                    guard let target else { return }
                    withAnimation(.easeInOut(duration: 0.22)) {
                        proxy.scrollTo(target, anchor: .top)
                    }
                    viewModel.consumeScrollTargetPage()
                }
                .onAppear {
                    // onChange normally drives the initial programmatic scroll.
                    // Yield one frame when the first layout pass has not yet
                    // produced a scroll target, avoiding a fixed delay.
                    guard let target = viewModel.scrollTargetPage else { return }
                    Task { @MainActor in
                        await Task.yield()
                        guard viewModel.scrollTargetPage == target else { return }
                        withAnimation(.easeInOut(duration: 0.22)) {
                            proxy.scrollTo(target, anchor: .top)
                        }
                        viewModel.consumeScrollTargetPage()
                    }
                }
            }
        }
        .simultaneousGesture(
            TapGesture(count: 2)
                .onEnded {
                    withAnimation(.spring(response: 0.3)) {
                        scale = scale > 1.0 ? 1.0 : 2.0
                    }
                    lastScale = scale
                }
        )
        .simultaneousGesture(
            MagnificationGesture()
                .onChanged { value in
                    scale = lastScale * value
                }
                .onEnded { _ in
                    if scale < 1.0 {
                        withAnimation { scale = 1.0 }
                    }
                    lastScale = scale
                }
        )
        .simultaneousGesture(
            TapGesture()
                .onEnded {
                    viewModel.toggleToolbar()
                }
        )
        .simultaneousGesture(
            DragGesture(minimumDistance: 8)
                .onChanged { _ in
                    if !dragTracking {
                        dragTracking = true
                        dragStartedAtTop = isAtTop
                        dragStartedAtBottom = isAtBottom
                    }
                    if viewModel.showToolbar {
                        viewModel.hideToolbar()
                    }
                }
                .onEnded { value in
                    let startedAtTop = dragStartedAtTop
                    let startedAtBottom = dragStartedAtBottom
                    dragTracking = false
                    dragStartedAtTop = false
                    dragStartedAtBottom = false

                    let dx = value.translation.width
                    let dy = value.translation.height
                    guard abs(dy) > 50,
                          abs(dy) > abs(dx) * 1.2,
                          !viewModel.isLoading else { return }

                    if startedAtBottom, dy < 0, !viewModel.isLastChapter {
                        isAtTop = false
                        isAtBottom = false
                        #if os(iOS)
                        UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
                        #endif
                        Task { await viewModel.goNextChapter() }
                    } else if startedAtTop, dy > 0, !viewModel.isFirstChapter {
                        isAtTop = false
                        isAtBottom = false
                        #if os(iOS)
                        UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
                        #endif
                        Task { await viewModel.goPreviousChapter(startingPage: .max) }
                    }
                }
        )
        .overlay(alignment: .top) {
            if isAtTop, !viewModel.isFirstChapter, !viewModel.showToolbar {
                chapterEdgeHint(
                    key: "reader.hint.previousChapter",
                    systemImage: "chevron.down"
                )
                .padding(.top, 70)
                .transition(.opacity)
            }
        }
        .overlay(alignment: .bottom) {
            if isAtBottom, !viewModel.isLastChapter, !viewModel.showToolbar {
                chapterEdgeHint(
                    key: "reader.hint.nextChapter",
                    systemImage: "chevron.up"
                )
                .padding(.bottom, 30)
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: isAtTop)
        .animation(.easeInOut(duration: 0.2), value: isAtBottom)
    }

    private func chapterEdgeHint(key: String, systemImage: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: systemImage)
                .font(.system(size: 9, weight: .bold))
            Text(AppLocalization.text(key))
                .font(.system(size: 10.5, weight: .semibold, design: .rounded))
        }
        .foregroundStyle(.white.opacity(0.9))
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .almaGlassEffect(
            in: Capsule(),
            fallbackTint: Color.black.opacity(0.32),
            fallbackStroke: Color.white.opacity(0.18)
        )
        .allowsHitTesting(false)
    }

    private func verticalEdgeSentinel(isTop: Bool) -> some View {
        Color.clear
            .frame(height: 1)
            .background {
                GeometryReader { proxy in
                    Color.clear.preference(
                        key: ReaderVerticalEdgePreferenceKey.self,
                        value: ReaderVerticalEdgeMetrics(
                            top: isTop ? proxy.frame(in: .named("readerVerticalScroll")).minY : nil,
                            bottom: isTop ? nil : proxy.frame(in: .named("readerVerticalScroll")).maxY
                        )
                    )
                }
            }
    }
    
    private func updateCurrentPage(using frames: [ReaderPageFrame], viewportHeight: CGFloat) {
        guard !frames.isEmpty else { return }
        let targetY = viewportHeight * 0.35
        let visibleFrames = frames.filter { $0.frame.maxY > 0 && $0.frame.minY < viewportHeight }
        let candidates = visibleFrames.isEmpty ? frames : visibleFrames
        guard let nearest = candidates.min(by: {
            abs($0.frame.midY - targetY) < abs($1.frame.midY - targetY)
        }) else { return }

        if nearest.index != viewModel.currentPageIndex {
            viewModel.applyUserScrollPage(nearest.index)
        }
    }
}

/// Horizontally paged reader driven by programmatic selection.
struct HorizontalReader: View {
    @ObservedObject var viewModel: ReaderViewModel
    @State private var dragStartPage: Int?
    
    var body: some View {
        TabView(
            selection: Binding(
                get: { viewModel.currentPageIndex },
                set: { newValue in
                    viewModel.applyUserScrollPage(newValue)
                }
            )
        ) {
            ForEach(Array(viewModel.images.enumerated()), id: \.element.uid) { index, image in
                ZoomableComicImage(
                    url: image.url,
                    comicID: viewModel.comic.id,
                    chapterID: viewModel.currentChapter?.id,
                    expectedImageCount: viewModel.images.count,
                    forceOffline: viewModel.offlineOnly,
                    maximumPixelDimension: 4_096
                ) {
                    viewModel.toggleToolbar()
                }
                .tag(index)
            }
        }
        #if os(iOS)
        .tabViewStyle(.page(indexDisplayMode: .never))
        #endif
        .ignoresSafeArea()
        .simultaneousGesture(
            DragGesture(minimumDistance: 8)
                .onChanged { _ in
                    if viewModel.showToolbar {
                        viewModel.hideToolbar()
                    }
                }
        )
        .simultaneousGesture(
            DragGesture(minimumDistance: 24)
                .onChanged { _ in
                    if dragStartPage == nil {
                        dragStartPage = viewModel.currentPageIndex
                    }
                }
                .onEnded { value in
                    let startPage = dragStartPage ?? viewModel.currentPageIndex
                    dragStartPage = nil
                    let dx = value.translation.width
                    let dy = value.translation.height
                    guard abs(dx) > 60,
                          abs(dx) > abs(dy) * 1.2,
                          !viewModel.isLoading,
                          !viewModel.images.isEmpty else { return }

                    if dx < 0,
                       startPage >= viewModel.images.count - 1,
                       !viewModel.isLastChapter {
                        #if os(iOS)
                        UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
                        #endif
                        Task { await viewModel.goNextChapter() }
                    } else if dx > 0,
                              startPage == 0,
                              !viewModel.isFirstChapter {
                        #if os(iOS)
                        UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
                        #endif
                        Task { await viewModel.goPreviousChapter(startingPage: .max) }
                    }
                }
        )
    }
}

/// Loads an offline-aware comic image and supports pinch zoom.
struct ZoomableComicImage: View {
    let url: String
    let comicID: String
    let chapterID: String?
    let expectedImageCount: Int
    let forceOffline: Bool
    let maximumPixelDimension: Int
    let onSingleTap: () -> Void
    
    @State private var scale: CGFloat = 1.0
    @State private var lastScale: CGFloat = 1.0
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero
    
    var body: some View {
        GeometryReader { _ in
            ComicAsyncImage(
                url: url,
                offlineComicID: comicID,
                offlineChapterID: chapterID,
                expectedOfflineImageCount: expectedImageCount,
                forceOffline: forceOffline,
                maximumPixelDimension: maximumPixelDimension
            )
                .aspectRatio(contentMode: .fit)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .scaleEffect(scale)
                .offset(offset)
                .gesture(
                    MagnificationGesture()
                        .onChanged { value in
                            scale = lastScale * value
                        }
                        .onEnded { _ in
                            if scale < 1.0 {
                                withAnimation(.spring()) {
                                    scale = 1.0
                                    offset = .zero
                                }
                            }
                            lastScale = scale
                        }
                )
                .simultaneousGesture(
                    DragGesture()
                        .onChanged { value in
                            if scale > 1.0 {
                                offset = CGSize(
                                    width: lastOffset.width + value.translation.width,
                                    height: lastOffset.height + value.translation.height
                                )
                            }
                        }
                        .onEnded { _ in
                            lastOffset = offset
                        }
                )
                .simultaneousGesture(
                    TapGesture(count: 2)
                        .onEnded {
                            withAnimation(.spring(response: 0.3)) {
                                if scale > 1.0 {
                                    scale = 1.0
                                    offset = .zero
                                    lastOffset = .zero
                                } else {
                                    scale = 2.5
                                }
                                lastScale = scale
                            }
                        }
                )
                .simultaneousGesture(
                    TapGesture()
                        .onEnded(onSingleTap)
                )
        }
    }
}

/// Reader header containing navigation and settings controls.
struct ReaderTopToolbar: View {
    @EnvironmentObject private var appearance: AppAppearanceStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var viewModel: ReaderViewModel
    let topInset: CGFloat
    let isVisible: Bool
    let onBack: () -> Void
    let onSettings: () -> Void
    
    private var chapterText: String {
        if !viewModel.currentChapterTitle.isEmpty {
            return viewModel.currentChapterTitle
        }
        return viewModel.currentChapter?.title ?? viewModel.comic.title
    }
    
    var body: some View {
        let profile = appearance.motionProfile(systemReduceMotion: reduceMotion)
        let usesSpatialMotion = profile.mode == .standard
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                ReaderToolbarIconButton(systemImage: "chevron.left", action: onBack)

                ReaderGlassPanel(horizontalPadding: 16, verticalPadding: 6) {
                    VStack(spacing: 2) {
                        Text(viewModel.comic.title)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)

                        Text(chapterText)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.white.opacity(0.72))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 46)

                HStack(spacing: 10) {
                    Menu {
                        ForEach(ReadMode.allCases) { mode in
                            Button {
                                viewModel.readMode = mode
                            } label: {
                                Label(mode.displayName, systemImage: viewModel.readMode == mode ? "checkmark" : "")
                            }
                        }
                    } label: {
                        ReaderToolbarOrb(systemImage: "book.pages")
                    }

                    ReaderToolbarIconButton(systemImage: "gearshape.fill", action: onSettings)
                        .accessibilityIdentifier("readerSettingsButton")
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, topInset + 4)
            .frame(height: topInset + ReaderLayout.topToolbarHeight, alignment: .top)

            Spacer()
        }
        .offset(y: isVisible || !usesSpatialMotion ? 0 : -(topInset + ReaderLayout.topToolbarHeight + 16))
        .opacity(isVisible ? 1 : 0)
        .scaleEffect(isVisible || !usesSpatialMotion ? 1 : 0.96, anchor: .top)
        .animation(profile.readerToolbarAnimation, value: isVisible)
    }
}

/// Reader footer containing progress, chapter, and playback controls.
struct ReaderBottomToolbar: View {
    @EnvironmentObject private var appearance: AppAppearanceStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var viewModel: ReaderViewModel
    let bottomInset: CGFloat
    let isVisible: Bool
    let onChapterTap: () -> Void
    
    var body: some View {
        let profile = appearance.motionProfile(systemReduceMotion: reduceMotion)
        let usesSpatialMotion = profile.mode == .standard
        VStack {
            Spacer()
            
            if !viewModel.images.isEmpty {
                ReaderGlassPanel(horizontalPadding: 18, verticalPadding: 14) {
                    VStack(spacing: 12) {
                        HStack {
                            Text("\(viewModel.currentPageIndex + 1)")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(.white)
                            Spacer()
                            Text("/ \(viewModel.images.count)")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.72))
                        }

                        if viewModel.images.count > 1 {
                            Slider(
                                value: Binding(
                                    get: { Double(viewModel.currentPageIndex) },
                                    set: { viewModel.seekToPage(Int($0.rounded())) }
                                ),
                                in: 0...Double(viewModel.images.count - 1),
                                step: 1
                            )
                            .tint(.white)
                        } else {
                            Capsule()
                                .fill(Color.white.opacity(0.14))
                                .frame(height: 6)
                                .overlay(alignment: .leading) {
                                    Capsule()
                                        .fill(Color.white)
                                        .frame(width: 44, height: 6)
                                }
                        }
                        
                        HStack(spacing: 14) {
                            ReaderToolbarIconButton(
                                systemImage: "backward.end.fill",
                                isDisabled: viewModel.isFirstChapter
                            ) {
                                Task { await viewModel.goPreviousChapter() }
                            }
                            
                            ReaderToolbarIconButton(systemImage: "list.bullet", action: onChapterTap)
                                .accessibilityIdentifier("readerChapterButton")
                            
                            ReaderToolbarIconButton(
                                systemImage: viewModel.isAutoTurning ? "pause.fill" : "play.fill"
                            ) {
                                if viewModel.isAutoTurning {
                                    viewModel.stopAutoTurn()
                                } else {
                                    viewModel.startAutoTurn()
                                }
                            }
                            
                            ReaderToolbarIconButton(
                                systemImage: viewModel.isMenuLocked ? "lock.fill" : "lock.open.fill",
                                tint: viewModel.isMenuLocked ? .blue : .white
                            ) {
                                viewModel.toggleLockMenu()
                            }
                            
                            ReaderToolbarIconButton(
                                systemImage: "forward.end.fill",
                                isDisabled: viewModel.isLastChapter
                            ) {
                                Task { await viewModel.goNextChapter() }
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, bottomInset + 12)
            }
        }
        .offset(y: isVisible || !usesSpatialMotion ? 0 : ReaderLayout.bottomToolbarHeight)
        .opacity(isVisible ? 1 : 0)
        .scaleEffect(isVisible || !usesSpatialMotion ? 1 : 0.96, anchor: .bottom)
        .animation(profile.readerToolbarAnimation, value: isVisible)
    }
}

/// Selectable chapter catalog with offline and download indicators.
struct ChapterListSheet: View {
    @ObservedObject var viewModel: ReaderViewModel
    @Environment(\.dismiss) private var dismiss
    
    var body: some View {
        NavigationStack {
            List {
                ForEach(Array(viewModel.chapters.enumerated()), id: \.element.uid) { index, chapter in
                    Button {
                        Task {
                            await viewModel.goToChapter(index)
                            dismiss()
                        }
                    } label: {
                        HStack(spacing: 10) {
                            Text(chapter.title)
                                .foregroundStyle(viewModel.currentChapterIndex == index ? Color.accentColor : .primary)
                            Spacer()
                            ReaderChapterDownloadIndicator(
                                state: viewModel.chapterDownloadState(for: chapter)
                            )
                            if viewModel.currentChapterIndex == index {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .navigationTitle(AppLocalization.text("reader.chapterList"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.large)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(AppLocalization.text("common.done")) { dismiss() }
                }
            }
        }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("readerChapterSheet")
    }
}

private struct ReaderChapterDownloadIndicator: View {
    let state: ReaderChapterDownloadState

    var body: some View {
        Group {
            switch state {
            case .notDownloaded:
                Image(systemName: "icloud.and.arrow.down")
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(AppLocalization.text("reader.chapter.onlineOnly"))
            case .downloaded:
                Image(systemName: "arrow.down.circle.fill")
                    .foregroundStyle(.green)
                    .accessibilityLabel(AppLocalization.text("reader.chapter.downloaded"))
            case .downloading(let progress):
                ZStack {
                    if let fraction = progress.fraction {
                        Circle()
                            .stroke(Color.orange.opacity(0.22), lineWidth: 2.5)
                        Circle()
                            .trim(from: 0, to: fraction)
                            .stroke(.orange, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                    } else {
                        ProgressView()
                            .controlSize(.mini)
                            .tint(.orange)
                    }
                    Image(systemName: "arrow.down")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.orange)
                }
                .frame(width: 22, height: 22)
                .accessibilityLabel(AppLocalization.text("reader.chapter.downloading"))
            }
        }
        .font(.system(size: 15, weight: .semibold))
    }
}

/// Controls reading mode, page labels, locking, and automatic downloads.
struct ReaderSettingsSheet: View {
    @ObservedObject var viewModel: ReaderViewModel
    @Environment(\.dismiss) private var dismiss
    
    var body: some View {
        NavigationStack {
            Form {
                Section(AppLocalization.text("reader.settings.direction")) {
                    Picker(AppLocalization.text("reader.settings.direction.label"), selection: $viewModel.readMode) {
                        ForEach(ReadMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                }
                
                Section(AppLocalization.text("reader.settings.display")) {
                    Toggle(AppLocalization.text("reader.settings.showPageNumbers"), isOn: $viewModel.showPageNumbers)
                    Toggle(AppLocalization.text("reader.settings.lockMenu"), isOn: $viewModel.isMenuLocked)
                }

                Section(AppLocalization.text("reader.settings.imageQuality")) {
                    Picker(AppLocalization.text("reader.settings.imageQuality.label"), selection: $viewModel.imageQuality) {
                        ForEach(AppImageQuality.allCases) { quality in
                            Text(quality.displayName).tag(quality)
                        }
                    }
                }
                
                Section(AppLocalization.text("reader.settings.autoTurn")) {
                    if viewModel.isAutoTurning {
                        Button(AppLocalization.text("reader.settings.autoTurn.stop")) {
                            viewModel.stopAutoTurn()
                        }
                        .foregroundStyle(.red)
                    } else {
                        Button(AppLocalization.text("reader.settings.autoTurn.start")) {
                            viewModel.startAutoTurn()
                        }
                    }
                    
                    HStack {
                        Text(AppLocalization.text("reader.settings.autoTurn.interval"))
                        Spacer()
                        Slider(value: $viewModel.autoTurnInterval, in: 2...60, step: 1)
                            .frame(width: 180)
                        Text("\(Int(viewModel.autoTurnInterval))s")
                            .font(.system(size: 14, weight: .medium))
                            .monospacedDigit()
                            .frame(width: 40, alignment: .trailing)
                    }
                }
            }
            .navigationTitle(AppLocalization.text("reader.settings.title"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.large)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(AppLocalization.text("common.done")) { dismiss() }
                }
            }
        }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("readerSettingsSheet")
    }
}

private struct ReaderErrorState: View {
    let message: String
    let retry: () -> Void
    let onClose: () -> Void
    
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 34))
                .foregroundStyle(.white)
            Text(message)
                .font(.system(size: 14))
                .foregroundStyle(.white.opacity(0.75))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
            HStack(spacing: 12) {
                Button(AppLocalization.text("reader.close"), action: onClose)
                    .buttonStyle(.bordered)
                Button(AppLocalization.text("common.reload"), action: retry)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(28)
        .background(ReaderGlassPanelBackground())
        .padding(.horizontal, 24)
    }
}

private struct ReaderLoadingState: View {
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 18) {
            ProgressView()
                .tint(.white)
                .scaleEffect(1.25)
            Text(AppLocalization.text("reader.loading.title"))
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(.white)
            Text(AppLocalization.text("reader.loading.subtitle"))
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.white.opacity(0.72))
            Button(AppLocalization.text("reader.close"), action: onClose)
                .buttonStyle(.bordered)
                .tint(.white)
        }
        .padding(28)
        .background(ReaderGlassPanelBackground())
        .padding(.horizontal, 24)
    }
}

private struct ReaderGlassPanel<Content: View>: View {
    let horizontalPadding: CGFloat
    let verticalPadding: CGFloat
    let content: Content

    init(
        horizontalPadding: CGFloat = 14,
        verticalPadding: CGFloat = 12,
        @ViewBuilder content: () -> Content
    ) {
        self.horizontalPadding = horizontalPadding
        self.verticalPadding = verticalPadding
        self.content = content()
    }

    var body: some View {
        content
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .background(ReaderGlassPanelBackground())
    }
}

private struct ReaderGlassPanelBackground: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 28, style: .continuous)
            .fill(.clear)
            .almaGlassEffect(
                in: RoundedRectangle(cornerRadius: 28, style: .continuous),
                fallbackStroke: Color.white.opacity(0.12)
            )
            .shadow(color: .black.opacity(0.24), radius: 20, x: 0, y: 8)
    }
}

private struct ReaderToolbarOrb: View {
    let systemImage: String
    var tint: Color = .white
    var isDisabled = false

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: 18, weight: .semibold))
            .foregroundStyle((isDisabled ? Color.white.opacity(0.28) : tint))
            .frame(width: 46, height: 46)
            .almaGlassEffect(
                in: Circle(),
                interactive: true,
                fallbackStroke: Color.white.opacity(0.12)
            )
    }
}

private struct ReaderToolbarIconButton: View {
    let systemImage: String
    var tint: Color = .white
    var isDisabled = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ReaderToolbarOrb(systemImage: systemImage, tint: tint, isDisabled: isDisabled)
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
    }
}
