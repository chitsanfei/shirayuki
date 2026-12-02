import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

private enum HomeSurface: Hashable {
    case mode(HomeDisplayMode)
    case categories
}

/// Home container: "推荐" uses the immersive vertical feed, every other mode
/// keeps the original grid design. It also owns shared routing, Agent page
/// content, and the direct-to-reader launch animation.
struct HomeView: View {
    @StateObject private var viewModel = HomeViewModel()
    @StateObject private var categoriesViewModel = CategoriesViewModel()
    @ObservedObject private var appState = AppState.shared
    @ObservedObject private var localization = AppLocalization.shared
    @ObservedObject private var preferences = FeedPreferenceStore.shared
    @EnvironmentObject private var navigation: AppNavigationCoordinator
    @EnvironmentObject private var blockedWords: UserDefaultsBlockedWordRepository
    @EnvironmentObject private var agentPageContent: AgentPageContentStore
    @Environment(\.glassTabBarReservedHeight) private var tabBarReserved

    @State private var pageContentOwnerID = UUID()
    @State private var selectedComicId: String?
    @State private var showsSearch = false
    @State private var showsMemory = false
    @State private var activeSurface: HomeSurface = .mode(.recommended)
    @State private var readerLaunch: ReaderLaunchState?
    @State private var readerSession: FeedReaderSession?
    @State private var readerTask: Task<Void, Never>?
    @State private var toastMessage: String?

    private var visibleComics: [ComicSummary] {
        viewModel.visibleComics(for: blockedWords.currentSnapshot)
    }

    private var isReaderActive: Bool {
        readerLaunch != nil || readerSession != nil
    }

    var body: some View {
        NavigationStack {
            Group {
                switch activeSurface {
                case .categories:
                    HomeCategoriesView(
                        homeViewModel: viewModel,
                        viewModel: categoriesViewModel,
                        onSearch: { showsSearch = true },
                        onShowMemory: { showsMemory = true },
                        onModeSelected: selectHomeMode,
                        onStepMode: stepHomeMode
                    )
                case .mode(.recommended):
                    HomeRecommendedFeedView(
                        viewModel: viewModel,
                        onOpenReader: beginReader,
                        onOpenDetail: openDetail,
                        onSearch: { showsSearch = true },
                        onShowCategories: { activeSurface = .categories },
                        onShowMemory: { showsMemory = true },
                        isCategoriesActive: false,
                        onModeSelected: selectHomeMode,
                        onStepMode: stepHomeMode
                    )
                case .mode:
                    HomeLegacyGridView(
                        viewModel: viewModel,
                        onOpenDetail: openDetail,
                        onSearch: { showsSearch = true },
                        onShowCategories: { activeSurface = .categories },
                        onShowMemory: { showsMemory = true },
                        isCategoriesActive: false,
                        onModeSelected: selectHomeMode,
                        onStepMode: stepHomeMode
                    )
                }
            }
            #if os(iOS)
            .toolbar(.hidden, for: .navigationBar)
            .toolbar(isReaderActive ? .hidden : .visible, for: .tabBar)
            #endif
            .navigationDestination(item: $selectedComicId) { comicId in
                ComicDetailView(comicId: comicId)
            }
        }
        .overlay {
            readerLayer
        }
        .sheet(isPresented: $showsSearch) {
            SearchView(showsCloseButton: true)
                .agentSurfaceHost(
                    context: .nonSettingsSheet(
                        parent: .tab(AppTab.home.rawValue),
                        kind: "search"
                    )
                )
        }
        .sheet(isPresented: $showsMemory) {
            NavigationStack {
                MemorySettingsView()
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(localization.text("common.close")) {
                                showsMemory = false
                            }
                        }
                    }
            }
            .agentSurfaceHost(
                context: .nonSettingsSheet(
                    parent: .tab(AppTab.home.rawValue),
                    kind: "memory"
                )
            )
        }
        .glassToast(
            message: toastMessage,
            systemImage: "exclamationmark.triangle.fill",
            bottomPadding: tabBarReserved + 96
        )
        .agentPageContext(.tab(AppTab.home.rawValue))
        .task {
            guard viewModel.comics.isEmpty else { return }
            await viewModel.loadHome()
        }
        .onChange(of: appState.accountScope) { _, newScope in
            guard newScope != nil else { return }
            Task {
                await viewModel.reloadForActiveScopeIfNeeded(ensureLoadedIfMounted: true)
            }
        }
        .onAppear {
            routePendingReader()
            consumeAgentComicRoute()
            publishAgentPageContent()
        }
        .onChange(of: navigation.pendingComicID) { _, _ in
            consumeAgentComicRoute()
        }
        .onChange(of: navigation.pendingReaderRequest) { _, _ in
            routePendingReader()
        }
        .onChange(of: navigation.currentContext) { _, context in
            if context.isHomeTabSurface {
                routePendingReader()
                consumeAgentComicRoute()
            }
        }
        .onChange(of: blockedWords.currentSnapshot.revision) { _, revision in
            viewModel.recordBlockedRevision(revision)
            publishAgentPageContent()
        }
        .onChange(of: visibleComics.map(\.id)) { _, _ in
            publishAgentPageContent()
        }
        .onChange(of: viewModel.selectedMode) { _, mode in
            if activeSurface != .categories {
                activeSurface = .mode(mode)
            }
            publishAgentPageContent()
        }
        .onChange(of: activeSurface) { _, _ in
            publishAgentPageContent()
        }
        .onDisappear {
            readerTask?.cancel()
            agentPageContent.clear(ownerID: pageContentOwnerID)
        }
    }

    // MARK: - Reader layer

    @ViewBuilder
    private var readerLayer: some View {
        if isReaderActive {
            ZStack {
                Color.black
                    .ignoresSafeArea()

                if let session = readerSession {
                    ReaderView(
                        viewModel: session.viewModel,
                        onClose: closeReader
                    )
                    .id(session.id)
                    .transition(.opacity)
                    .zIndex(1)
                }

                if let launch = readerLaunch {
                    ReaderLaunchOverlay(
                        comic: launch.comic,
                        onCancel: { cancelReaderLaunch(showError: false) }
                    )
                    .transition(.opacity)
                    .zIndex(2)
                }
            }
            .agentPageContext(
                .nonSettingsSheet(parent: .tab(AppTab.home.rawValue), kind: "readerLaunch")
            )
            .zIndex(50)
        }
    }

    private func beginReader(_ comic: ComicSummary) {
        guard readerLaunch == nil, readerSession == nil else { return }
        preferences.record(.open, comic: comic)
        #if os(iOS)
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        #endif

        let launch = ReaderLaunchState(comic: comic)
        withAnimation(.spring(response: 0.52, dampingFraction: 0.88)) {
            readerLaunch = launch
        }

        readerTask?.cancel()
        readerTask = Task { @MainActor in
            let startedAt = Date()
            let detailViewModel = ComicDetailViewModel(comicId: comic.id)
            await detailViewModel.loadDetail()
            guard !Task.isCancelled, readerLaunch?.id == launch.id else { return }
            guard let detail = detailViewModel.comic else {
                cancelReaderLaunch(showError: true)
                return
            }

            let chapters = detailViewModel.chapters
            let progress = ReaderProgressStore.shared.progress(for: comic.id)
            let chapterIndex = progress.flatMap { saved in
                chapters.firstIndex(where: { $0.id == saved.chapterId })
            } ?? 0
            let chapter = chapters.indices.contains(chapterIndex) ? chapters[chapterIndex] : nil
            let readerViewModel = ReaderViewModel(
                comic: detail,
                initialChapters: chapters,
                initialChapterIndex: chapterIndex,
                initialChapterId: progress?.chapterId ?? chapter?.id,
                initialChapterOrder: chapter?.order,
                initialPageIndex: progress?.pageIndex ?? 0
            )

            let elapsed = Date().timeIntervalSince(startedAt)
            if elapsed < 0.60 {
                try? await Task.sleep(nanoseconds: UInt64((0.60 - elapsed) * 1_000_000_000))
            }
            guard !Task.isCancelled, readerLaunch?.id == launch.id else { return }

            readerSession = FeedReaderSession(viewModel: readerViewModel)
            readerTask = nil
            withAnimation(.easeOut(duration: 0.26)) {
                readerLaunch = nil
            }
        }
    }

    private func cancelReaderLaunch(showError: Bool) {
        readerTask?.cancel()
        withAnimation(.easeInOut(duration: 0.24)) {
            readerLaunch = nil
        }
        if showError {
            showReaderError()
        }
    }

    private func closeReader() {
        readerTask?.cancel()
        readerTask = nil
        withAnimation(.easeInOut(duration: 0.25)) {
            readerSession = nil
        }
    }

    private func showReaderError() {
        toastMessage = localization.text("feed.readerFailed")
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if toastMessage == localization.text("feed.readerFailed") {
                toastMessage = nil
            }
        }
    }

    // MARK: - Routing & Agent content

    private func selectHomeMode(_ mode: HomeDisplayMode) {
        if activeSurface == .mode(mode) {
            Task { await viewModel.refresh() }
            return
        }
        let needsLoad = viewModel.switchModeSynchronously(mode)
        activeSurface = .mode(mode)
        if needsLoad {
            Task { await viewModel.loadComics(reset: true) }
        }
    }

    private func stepHomeMode(_ direction: Int) {
        let modes = HomeDisplayMode.allCases
        if activeSurface == .categories {
            let target: HomeDisplayMode = direction < 0 ? .recommended : .latest
            #if os(iOS)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            #endif
            selectHomeMode(target)
            return
        }
        guard let index = modes.firstIndex(of: viewModel.selectedMode) else { return }
        let nextIndex = min(max(index + direction, 0), modes.count - 1)
        guard nextIndex != index else { return }
        #if os(iOS)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        #endif
        selectHomeMode(modes[nextIndex])
    }

    private func openDetail(_ comic: ComicSummary) {
        preferences.record(.open, comic: comic)
        selectedComicId = comic.id
    }

    private func publishAgentPageContent() {
        agentPageContent.publish(
            PicaAgentAdapters.pageContent(
                source: "home.\(viewModel.selectedMode.rawValue)",
                title: viewModel.navigationTitle,
                comics: visibleComics,
                itemLimit: AgentPageContentSnapshot.maximumComicItems
            ),
            ownerID: pageContentOwnerID
        )
    }

    private func routePendingReader() {
        guard navigation.currentContext.isHomeTabSurface else { return }
        guard let request = navigation.pendingReaderRequest else { return }
        selectedComicId = request.comicID
    }

    private func consumeAgentComicRoute() {
        guard navigation.currentContext.isHomeTabSurface,
              let comicID = navigation.consumePendingComic() else { return }
        if let comic = viewModel.comics.first(where: { $0.id == comicID }) {
            preferences.record(.open, comic: comic)
        }
        selectedComicId = comicID
    }
}

// MARK: - Reader launch

private struct ReaderLaunchState: Identifiable {
    let id = UUID()
    let comic: ComicSummary
}

private struct FeedReaderSession: Identifiable {
    let id = UUID()
    let viewModel: ReaderViewModel
}

/// Cinematic push-in used when a recommended comic opens the reader directly.
private struct ReaderLaunchOverlay: View {
    let comic: ComicSummary
    let onCancel: () -> Void

    @ObservedObject private var localization = AppLocalization.shared
    @State private var expanded = false

    var body: some View {
        ZStack {
            Color.black
                .opacity(expanded ? 0.45 : 0.05)
                .ignoresSafeArea()

            FeedArtworkView(comic: comic)
                .scaleEffect(expanded ? 1.08 : 1.0)
                .opacity(expanded ? 1 : 0.55)
                .ignoresSafeArea()

            LinearGradient(
                colors: [
                    Color.black.opacity(0.45),
                    Color.black.opacity(0.05),
                    Color.black.opacity(0.55)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()
            .opacity(expanded ? 1 : 0)

            VStack(spacing: 12) {
                Text(comic.title)
                    .font(.system(size: 20, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 42)
                ProgressView()
                    .controlSize(.large)
                    .tint(.white)
                Text(localization.text("feed.readerLoading"))
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.88))
            }
            .opacity(expanded ? 1 : 0)

            VStack {
                HStack {
                    Spacer()
                    Button(action: onCancel) {
                        Image(systemName: "xmark")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(
                                width: AppIconTokens.compactActionButtonSize,
                                height: AppIconTokens.compactActionButtonSize
                            )
                            .almaGlassEffect(
                                in: Circle(),
                                variant: .clear,
                                interactive: true,
                                fallbackFill: AnyShapeStyle(Color.clear),
                                fallbackTint: .clear,
                                fallbackStroke: Color.white.opacity(0.26)
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(localization.text("common.close"))
                }
                Spacer()
            }
            .padding(.horizontal, 18)
            .padding(.top, 8)
        }
        .onAppear {
            withAnimation(.spring(response: 0.55, dampingFraction: 0.86)) {
                expanded = true
            }
        }
    }
}