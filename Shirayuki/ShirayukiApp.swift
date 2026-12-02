import SwiftUI

/// Application entry point and sole composition root.
@main
struct ShirayukiApp: App {
    @StateObject private var appState: AppState
    @StateObject private var localization: AppLocalization
    @StateObject private var navigation: AppNavigationCoordinator
    @StateObject private var agentUIState: AgentUIState
    @StateObject private var appearance: AppAppearanceStore
    @StateObject private var blockedWords: UserDefaultsBlockedWordRepository
    @StateObject private var agentPageContent: AgentPageContentStore
    @StateObject private var agentRuntime: AgentRuntime

    init() {
        let appState = AppState.shared
        let localization = AppLocalization.shared
        let navigation = AppNavigationCoordinator.shared
        let agentUIState = AgentUIState.shared
        let appearance = AppAppearanceStore()
        let blockedWords = UserDefaultsBlockedWordRepository()
        let agentPageContent = AgentPageContentStore()
        let llmSettings = LLMSettingsStore.shared
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--ui-test-agent-unconfigured") {
            llmSettings.resetToDefaults()
            llmSettings.clearAPIKey()
        } else if ProcessInfo.processInfo.arguments.contains("--ui-test-agent-failing-provider") {
            _ = llmSettings.apply(
                provider: .openAICompatible,
                model: "deepseek-chat",
                baseURL: "https://127.0.0.1:1",
                apiKey: "ui-test-api-key",
                privacyConfirmed: true
            )
        } else if ProcessInfo.processInfo.arguments.contains("--ui-test-agent-configured-key") {
            llmSettings.resetToDefaults()
            _ = llmSettings.apply(
                provider: .openAICompatible,
                model: LLMSettingsStore.defaultModel,
                baseURL: LLMSettingsStore.defaultEndpoint.absoluteString,
                apiKey: "ui-test-api-key"
            )
        }
        if ProcessInfo.processInfo.arguments.contains("--ui-test-home-layout") {
            FeedAutoPreviewStore.shared.isEnabled = true
            AppRankDisplayStore.shared.setDisplay(.tags)
            AppRankDisplayStore.shared.setMaxTagCount(3)
        }
        if ProcessInfo.processInfo.arguments.contains(ScreenshotMockMode.uiTestResetAgentPositionArgument) {
            UserDefaults.standard.removeObject(forKey: "agent_floating_button_x")
            UserDefaults.standard.removeObject(forKey: "agent_floating_button_y")
        }
        if ScreenshotMockMode.isShowcaseCapture {
            localization.setLanguage(ScreenshotMockMode.preferredLanguage)
            appearance.setThemeMode(ScreenshotMockMode.preferredTheme)
        }
        if ScreenshotMockMode.isEnabled {
            FeedAutoPreviewStore.shared.isEnabled = false
            AppRankDisplayStore.shared.setDisplay(.tags)
            AppRankDisplayStore.shared.setMaxTagCount(3)
            AppReaderSettingsStore.shared.setReadMode(.vertical)
            AppReaderSettingsStore.shared.setShowPageNumbers(true)
            AppReaderSettingsStore.shared.setMenuLocked(false)
            FeedPreferenceStore.shared.isPersonalizationEnabled = true
            for comic in ScreenshotMockFixtures.recommendedComics {
                ReaderProgressStore.shared.clearProgress(for: comic.id)
            }
        }
        #endif
        let sessions = FileAgentSessionRepository()
        let commands = AgentCommandService(
            navigation: navigation,
            blockedWords: blockedWords,
            pageContent: agentPageContent,
            sessionIsLoggedIn: { appState.isLoggedIn },
            sessionGenerationProvider: { appState.sessionGeneration },
            llmConfiguration: { llmSettings.configuration },
            llmHasAPIKey: { llmSettings.hasAPIKey },
            riskAuthorizationEnabled: { llmSettings.riskAuthorizationEnabled }
        )
        let runtime = AgentRuntime(
            sessions: sessions,
            commands: commands,
            appState: appState,
            llmSettings: llmSettings
        )
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--ui-test-agent-showcase") {
            runtime.seedShowcaseConversationForTesting(
                includeTyping: !ProcessInfo.processInfo.arguments.contains("--ui-test-agent-no-typing")
            )
            navigation.requestTab(.chat)
        }
        #endif

        _appState = StateObject(wrappedValue: appState)
        _localization = StateObject(wrappedValue: localization)
        _navigation = StateObject(wrappedValue: navigation)
        _agentUIState = StateObject(wrappedValue: agentUIState)
        _appearance = StateObject(wrappedValue: appearance)
        _blockedWords = StateObject(wrappedValue: blockedWords)
        _agentRuntime = StateObject(wrappedValue: runtime)
        _agentPageContent = StateObject(wrappedValue: agentPageContent)
    }

    var body: some Scene {
        WindowGroup {
            rootView
                .privacyScreenOverlay()
                .environmentObject(appState)
                .environmentObject(localization)
                .environmentObject(navigation)
                .environmentObject(agentUIState)
                .environmentObject(appearance)
                .environmentObject(blockedWords)
                .environmentObject(agentRuntime)
                .environmentObject(agentPageContent)
                .environment(\.locale, localization.locale)
                .preferredColorScheme(appearance.themeMode.colorScheme)
                .tint(Color.almaMint)
                #if DEBUG
                .modifier(DebugDynamicTypeOverrideModifier())
                #endif
        }
    }

    @ViewBuilder
    private var rootView: some View {
        #if DEBUG
        if NSClassFromString("XCTestCase") != nil {
            Color.clear
        } else if ProcessInfo.processInfo.arguments.contains("--ui-test-agent-surfaces") {
            AgentUITestSurfaceHost()
        } else {
            MainTabView()
        }
        #else
        MainTabView()
        #endif
    }
}

#if DEBUG
private struct DebugDynamicTypeOverrideModifier: ViewModifier {
    private var usesAccessibility2: Bool {
        ProcessInfo.processInfo.arguments.contains("--ui-test-dynamic-type-accessibility2")
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if usesAccessibility2 {
            content.environment(\.dynamicTypeSize, .accessibility2)
        } else {
            content
        }
    }
}
#endif
