import SwiftUI

/// Switches between authentication, restoration, and the primary tab hierarchy.
struct MainTabView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var navigation: AppNavigationCoordinator
    @EnvironmentObject private var agentUIState: AgentUIState
    @EnvironmentObject private var appearance: AppAppearanceStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    #if DEBUG
    @State private var selectedTab: AppTab = ProcessInfo.processInfo.arguments.contains("--ui-test-agent-showcase")
        ? .chat
        : .home
    #else
    @State private var selectedTab: AppTab = .home
    #endif
    @State private var isKeyboardVisible = false
    @State private var isContextSuppressingAgent = false

    var body: some View {
        shellContent
            .animation(
                appearance.motionProfile(systemReduceMotion: reduceMotion).agentAnimation,
                value: appState.startupState
            )
            .animation(.easeOut(duration: 0.20), value: isKeyboardVisible)
            .animation(.easeOut(duration: 0.22), value: showsTabBar)
            .observeKeyboardVisibility($isKeyboardVisible)
            .onAppear {
                navigation.setRootContext(rootContext)
                if case .tab(let tab) = rootContext {
                    navigation.setSelectedTab(tab)
                }
                consumeRequestedTab()
                syncFloatingAgentAllowlist()
            }
            .onChange(of: selectedTab) { _, tab in
                navigation.setSelectedTab(tab.rawValue)
                if case .readyAuthenticated = appState.startupState {
                    navigation.setRootContext(.tab(tab.rawValue))
                }
            }
            .onChange(of: appState.startupState) { _, state in
                navigation.setRootContext(rootContext)
                if case .readyAuthenticated = state {
                    consumeRequestedTab()
                    Task { await autoRefreshMemoryIfNeeded() }
                }
                syncFloatingAgentAllowlist()
            }
            .onChange(of: shouldAllowFloatingAgent) { _, _ in
                syncFloatingAgentAllowlist()
            }
            .onDisappear {
                if isContextSuppressingAgent {
                    isContextSuppressingAgent = false
                    agentUIState.restore()
                }
            }
            .onChange(of: scenePhase) { _, phase in
                guard phase == .active else { return }
                Task {
                    await appState.ensureUserProfileLoadedIfNeeded()
                    await autoRefreshMemoryIfNeeded()
                }
            }
            .task {
                await appState.ensureUserProfileLoadedIfNeeded()
                await autoRefreshMemoryIfNeeded()
            }
            .onChange(of: navigation.requestedTab) { _, _ in
                consumeRequestedTab()
            }
            .onChange(of: navigation.pendingComicID) { _, comicID in
                guard comicID != nil else { return }
                if selectedTab == .profile {
                    selectedTab = .home
                }
            }
            .onChange(of: navigation.pendingReaderRequest) { _, request in
                guard request != nil else { return }
                if selectedTab == .profile {
                    selectedTab = .home
                }
            }
    }

    private var usesNativeTabs: Bool {
        #if os(iOS) || os(macOS) || os(visionOS)
        if #available(iOS 26.0, macOS 26.0, visionOS 26.0, *) {
            return true
        }
        #endif
        return false
    }

    @ViewBuilder
    private var shellContent: some View {
        switch appState.startupState {
        case .loading(let phase):
            StartupStatusView(phase: phase)
                .transition(appearance.motionProfile(systemReduceMotion: reduceMotion).sessionTransition)
        case .readyAuthenticated:
            AgentOverlayHost(context: .tab(selectedTab.rawValue), isRoot: true) {
                authenticatedShell
            }
            .transition(appearance.motionProfile(systemReduceMotion: reduceMotion).sessionTransition)
        case .readyUnauthenticated:
            LoginView()
                .transition(appearance.motionProfile(systemReduceMotion: reduceMotion).sessionTransition)
        case .failed(let message):
            StartupFailureView(
                message: message,
                retry: appState.retryStartup,
                login: appState.logout
            )
            .transition(appearance.motionProfile(systemReduceMotion: reduceMotion).sessionTransition)
        }
    }

    @ViewBuilder
    private var authenticatedShell: some View {
        if usesNativeTabs {
            // Native TabView owns its safe area; do not reserve a second tab bar.
            authenticatedRoot
                .environment(\.glassTabBarReservedHeight, 0)
        } else {
            ZStack(alignment: .bottom) {
                authenticatedRoot
                    .environment(
                        \.glassTabBarReservedHeight,
                        showsTabBar ? GlassTabBarMetrics.reservedHeight : 0
                    )

                if showsTabBar {
                    GlassTabBar(selection: $selectedTab)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .zIndex(2)
                        .ignoresSafeArea(.keyboard, edges: .bottom)
                }
            }
        }
    }

    @ViewBuilder
    private var authenticatedRoot: some View {
        #if os(iOS) || os(macOS) || os(visionOS)
        if #available(iOS 26.0, macOS 26.0, visionOS 26.0, *) {
            nativeTabView
        } else {
            legacyTabContent
        }
        #else
        legacyTabContent
        #endif
    }

    #if os(iOS) || os(macOS) || os(visionOS)
    @available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
    private var nativeTabView: some View {
        TabView(selection: $selectedTab) {
            Tab(value: AppTab.home) {
                HomeView()
            } label: {
                Label(AppTab.home.title, systemImage: AppTab.home.icon)
            }

            Tab(value: AppTab.chat) {
                ChatTabView()
            } label: {
                Label(AppTab.chat.title, systemImage: AppTab.chat.icon)
            }

            Tab(value: AppTab.profile) {
                ProfileView()
            } label: {
                Label(AppTab.profile.title, systemImage: AppTab.profile.icon)
            }
        }
        .tabViewStyle(.tabBarOnly)
        #if os(iOS)
        .tabBarMinimizeBehavior(.never)
        #endif
    }
    #endif

    @ViewBuilder
    private var legacyTabContent: some View {
        switch selectedTab {
        case .home:
            HomeView()
        case .chat:
            ChatTabView()
        case .profile:
            ProfileView()
        }
    }

    private var isAuthenticated: Bool {
        if case .readyAuthenticated = appState.startupState {
            return true
        }
        return false
    }

    /// The floating fallback bar belongs to the three root tabs only.
    private var showsTabBar: Bool {
        guard isAuthenticated, !isKeyboardVisible else { return false }
        if navigation.currentContext.isHomeTabSurface {
            return true
        }
        guard case .tab(let rawValue) = navigation.currentContext else { return false }
        return AppTab(rawValue: rawValue) != nil
    }

    private var shouldAllowFloatingAgent: Bool {
        isAuthenticated && navigation.currentContext.allowsFloatingAgent
    }

    private func syncFloatingAgentAllowlist() {
        let shouldSuppress = !shouldAllowFloatingAgent
        if shouldSuppress && !isContextSuppressingAgent {
            isContextSuppressingAgent = true
            agentUIState.suppress()
        } else if !shouldSuppress && isContextSuppressingAgent {
            isContextSuppressingAgent = false
            agentUIState.restore()
        }
    }

    private var rootContext: AgentPageContext {
        switch appState.startupState {
        case .loading(let phase): return .startup(phase)
        case .failed: return .failed
        case .readyUnauthenticated: return .login
        case .readyAuthenticated: return .tab(selectedTab.rawValue)
        }
    }

    private func autoRefreshMemoryIfNeeded() async {
        guard isAuthenticated else { return }
        #if DEBUG
        if ScreenshotMockMode.isEnabled { return }
        #endif
        let memory = UserMemoryStore.shared
        guard memory.autoRefreshEnabled else { return }
        let language = AppLocalization.shared.language.promptName
        await memory.autoRefreshIfNeeded(
            behaviorDigest: FeedPreferenceStore.shared.behaviorDigest(languageName: language),
            languageName: language,
            llmSettings: LLMSettingsStore.shared
        )
    }

    private func consumeRequestedTab() {
        guard isAuthenticated else { return }
        guard let requested = navigation.consumeRequestedTab() else { return }
        selectedTab = requested
    }
}


private struct StartupStatusView: View {
    let phase: StartupLoadingPhase

    var body: some View {
        ZStack {
            startupBackground
            VStack(spacing: 18) {
                AppBrandIcon(size: 88, cornerRadius: 24)
                ProgressView()
                Text(AppLocalization.text(localizationKey))
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(.primary)
            }
            .padding(28)
        }
    }

    private var localizationKey: String {
        switch phase {
        case .preparing: return "startup.preparing"
        case .validatingSession: return "startup.validatingSession"
        case .restoringCredentials: return "startup.restoringCredentials"
        case .loadingProfile: return "startup.loadingProfile"
        }
    }
}

private struct StartupFailureView: View {
    let message: String
    let retry: () -> Void
    let login: () -> Void

    var body: some View {
        ZStack {
            startupBackground
            VStack(spacing: 16) {
                AppBrandIcon(size: 88, cornerRadius: 24)
                Text(AppLocalization.text("startup.failed"))
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(.primary)
                Text(message.replacingOccurrences(of: "_", with: " "))
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                HStack {
                    Button(AppLocalization.text("startup.login"), action: login)
                        .buttonStyle(.bordered)
                    Button(AppLocalization.text("startup.retry"), action: retry)
                        .buttonStyle(.borderedProminent)
                }
            }
            .padding(28)
        }
    }
}

private var startupBackground: some View {
    AppGlassBackdrop()
}

#if DEBUG
@MainActor
struct AgentUITestSurfaceHost: View {
    private enum PresentedSurface: String, Identifiable {
        case searchFilters
        case downloadOptions
        case offlineDownload
        case comicActions
        case settings

        var id: String { rawValue }
    }

    @StateObject private var searchViewModel: SearchViewModel
    @StateObject private var readerViewModel: ReaderViewModel
    @State private var presentedSurface: PresentedSurface?
    @State private var isReaderPresented = false

    init() {
        let record = Self.fixtureRecord
        let chapter = PicaChapter(uid: "fixture-chapter", title: "Fixture Chapter", order: 1, id: "fixture-chapter")
        let reader = ReaderViewModel(
            comic: ComicDetail(offlineRecord: record),
            initialChapters: [chapter],
            initialChapterId: chapter.id,
            offlineOnly: true
        )
        reader.images = [
            ChapterImage(uid: "fixture-image-1", id: "fixture-image-1", offlineURL: HomeUITestFixtures.portraitURL),
            ChapterImage(uid: "fixture-image-2", id: "fixture-image-2", offlineURL: HomeUITestFixtures.landscapeURL),
            ChapterImage(uid: "fixture-image-3", id: "fixture-image-3", offlineURL: HomeUITestFixtures.squareURL)
        ]
        reader.currentChapterTitle = chapter.title
        reader.showToolbar = true
        _searchViewModel = StateObject(wrappedValue: SearchViewModel())
        _readerViewModel = StateObject(wrappedValue: reader)
    }

    var body: some View {
        AgentOverlayHost(context: .tab("ui-test"), isRoot: true) {
            NavigationStack {
                VStack(spacing: 14) {
                    Text("Agent surface fixture")
                        .font(.headline)

                    Button("Search filters") {
                        presentedSurface = .searchFilters
                    }
                    .accessibilityIdentifier("searchFiltersButton")

                    Button("Download options") {
                        presentedSurface = .downloadOptions
                    }
                    .accessibilityIdentifier("downloadOptionsButton")

                    Button("Offline download") {
                        presentedSurface = .offlineDownload
                    }
                    .accessibilityIdentifier("offlineDownloadButton")

                    Button("Comic actions") {
                        presentedSurface = .comicActions
                    }
                    .accessibilityIdentifier("comicActionsButton")

                    Button("Reader") {
                        isReaderPresented = true
                    }
                    .accessibilityIdentifier("readerFixtureButton")

                    Button("Settings") {
                        presentedSurface = .settings
                    }
                    .accessibilityIdentifier("settingsFixtureButton")
                }
                .padding(24)
            }
            .task {
                await HomeUITestFixtures.ensureImagesSeeded()
            }
            .sheet(item: $presentedSurface) { surface in
                switch surface {
                case .searchFilters:
                    SearchFiltersSheet(viewModel: searchViewModel)
                        .agentSurfaceHost(
                            context: .nonSettingsSheet(parent: .tab("ui-test"), kind: surface.rawValue)
                        )
                case .downloadOptions:
                    DownloadOptionsSheet(
                        chapters: Self.fixtureChapters,
                        downloadedChapterIDs: []
                    ) { _, _ in }
                    .agentSurfaceHost(
                        context: .nonSettingsSheet(parent: .tab("ui-test"), kind: surface.rawValue)
                    )
                case .offlineDownload:
                    OfflineDownloadSheet(record: Self.fixtureRecord) { _ in }
                        .agentSurfaceHost(
                            context: .nonSettingsSheet(parent: .tab("ui-test"), kind: surface.rawValue)
                        )
                case .comicActions:
                    ComicActionUITestSurface()
                case .settings:
                    SettingsSheet()
                }
            }
            #if os(iOS)
            .fullScreenCover(isPresented: $isReaderPresented) {
                ReaderView(viewModel: readerViewModel)
            }
            #else
            .sheet(isPresented: $isReaderPresented) {
                ReaderView(viewModel: readerViewModel)
            }
            #endif
        }
    }

    private static let fixtureChapters = [
        PicaChapter(uid: "fixture-chapter", title: "Fixture Chapter", order: 1, id: "fixture-chapter")
    ]

    private static let fixtureRecord = OfflineComicRecord(
        id: "ui-test-comic",
        title: "Agent UI Fixture",
        thumbURL: "",
        createdAt: "",
        updatedAt: "",
        downloadedAt: Date(timeIntervalSince1970: 0),
        quality: .high,
        chapters: [
            OfflineChapterRecord(
                id: "fixture-chapter",
                title: "Fixture Chapter",
                order: 1,
                quality: .high,
                images: []
            )
        ]
    )
}
#endif
