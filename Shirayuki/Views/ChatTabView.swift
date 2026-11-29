import SwiftUI

/// The dedicated Agent conversation tab. It reuses `AgentConversationView` in
/// its full-surface presentation and turns Agent-opened comics into real
/// navigation inside this tab.
struct ChatTabView: View {
    @EnvironmentObject private var runtime: AgentRuntime
    @EnvironmentObject private var navigation: AppNavigationCoordinator
    @ObservedObject private var localization = AppLocalization.shared
    @State private var selectedComicId: String?

    var body: some View {
        NavigationStack {
            AgentConversationView(presentation: .tab) { comicID in
                selectedComicId = comicID
            }
            .navigationTitle(localization.text("agent.title"))
            #if os(iOS)
            .toolbar(.hidden, for: .navigationBar)
            #endif
            .navigationDestination(item: $selectedComicId) { comicId in
                ComicDetailView(comicId: comicId)
            }
        }
        .agentPageContext(.tab(AppTab.chat.rawValue))
        .onAppear {
            consumePendingPrompt()
            consumePendingComic()
            consumePendingReader()
        }
        .onChange(of: navigation.pendingComicID) { _, _ in
            consumePendingComic()
        }
        .onChange(of: navigation.pendingReaderRequest) { _, _ in
            consumePendingReader()
        }
        .onChange(of: navigation.pendingChatPrompt) { _, _ in
            consumePendingPrompt()
        }
        .onChange(of: navigation.currentContext) { _, context in
            guard context == .tab(AppTab.chat.rawValue) else { return }
            consumePendingComic()
            consumePendingReader()
        }
    }

    private func consumePendingPrompt() {
        guard let prompt = navigation.consumePendingChatPrompt() else { return }
        runtime.input = prompt
    }

    private func consumePendingComic() {
        guard navigation.currentContext == .tab(AppTab.chat.rawValue) else { return }
        guard let comicID = navigation.consumePendingComic() else { return }
        selectedComicId = comicID
    }

    private func consumePendingReader() {
        guard navigation.currentContext == .tab(AppTab.chat.rawValue) else { return }
        guard let request = navigation.pendingReaderRequest else { return }
        selectedComicId = request.comicID
    }
}