import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// One comic row parsed from the Agent's projected `search` tool output.
nonisolated struct AgentSearchResultRow: Identifiable, Equatable, Sendable {
    let comicID: String
    let title: String
    let author: String
    let chapterCount: Int

    var id: String { comicID }

    static func parse(_ content: String) -> [AgentSearchResultRow] {
        var result: [AgentSearchResultRow] = []
        var seen: Set<String> = []
        for line in content.split(whereSeparator: \.isNewline) {
            var fields: [String: String] = [:]
            for part in line.split(separator: ";") {
                let pair = part.split(separator: "=", maxSplits: 1)
                guard pair.count == 2 else { continue }
                let key = String(pair[0]).trimmingCharacters(in: .whitespaces)
                let value = String(pair[1]).trimmingCharacters(in: .whitespaces)
                fields[key] = value
            }
            guard let comicID = fields["comicID"], !comicID.isEmpty,
                  let title = fields["title"], !title.isEmpty,
                  !seen.contains(comicID) else { continue }
            seen.insert(comicID)
            result.append(
                AgentSearchResultRow(
                    comicID: comicID,
                    title: title,
                    author: fields["author"] ?? "",
                    chapterCount: Int(fields["chapterCount"] ?? "") ?? 0
                )
            )
        }
        return result
    }
}

nonisolated enum AgentMessageMarkdown {
    static func attributedString(from value: String) throws -> AttributedString {
        try AttributedString(
            markdown: value,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        )
    }
}

/// Where the conversation is being shown.
enum AgentConversationPresentation {
    /// Floating panel above another surface, presented by `AgentOverlayHost`.
    case overlay
    /// Full tab surface with its own header and Liquid Glass composer.
    case tab
}

/// iMessage-inspired conversation surface backed by the persistent `AgentRuntime`.
struct AgentConversationView: View {
    let presentation: AgentConversationPresentation
    let onOpenComic: ((String) -> Void)?

    @EnvironmentObject private var runtime: AgentRuntime
    @EnvironmentObject private var uiState: AgentUIState
    @EnvironmentObject private var navigation: AppNavigationCoordinator
    @ObservedObject private var localization = AppLocalization.shared
    @Environment(\.glassTabBarReservedHeight) private var tabBarReserved
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var showsHistory = false
    @State private var isKeyboardVisible = false

    init(
        presentation: AgentConversationPresentation = .overlay,
        onOpenComic: ((String) -> Void)? = nil
    ) {
        self.presentation = presentation
        self.onOpenComic = onOpenComic
    }

    var body: some View {
        Group {
            if presentation == .tab {
                tabBody
            } else {
                overlayBody
            }
        }
        .observeKeyboardVisibility($isKeyboardVisible)
        .sheet(isPresented: $showsHistory) {
            NavigationStack {
                AgentSessionHistoryView()
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(localization.text("common.close")) {
                                showsHistory = false
                            }
                        }
                    }
            }
        }
        .alert(
            localization.text("settings.agent.history.cancelActive"),
            isPresented: Binding(
                get: { runtime.pendingHistoryAction != nil },
                set: { if !$0 { runtime.cancelHistoryAction() } }
            )
        ) {
            Button(localization.text("common.cancel"), role: .cancel) {
                runtime.cancelHistoryAction()
            }
            Button(localization.text("common.continue"), role: .destructive) {
                runtime.confirmHistoryAction()
            }
        }
    }

    private var overlayBody: some View {
        VStack(spacing: 0) {
            overlayHeader
            Divider()
            messagesScrollView
            if let suspension = runtime.pendingConfirmation {
                confirmation(suspension)
            }
            AgentChatComposerBar(
                text: $runtime.input,
                isLoading: runtime.isLoading,
                onSend: sendCurrentInput,
                onStop: runtime.stop
            )
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Color.secondary.opacity(0.04))
        }
        .frame(maxWidth: 680, maxHeight: 760)
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.20), radius: 30, x: 0, y: 12)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("agentConversationPanel")
    }

    private var tabBody: some View {
        ZStack {
            AppTabBackground()
            messagesScrollView
                .almaTopBar {
                    tabHeader
                        .padding(.bottom, 6)
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    tabBottomDock
                }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("agentConversationPanel")
    }

    private var tabBottomDock: some View {
        VStack(spacing: 0) {
            if let suspension = runtime.pendingConfirmation {
                confirmation(suspension)
            }
            AgentChatComposerBar(
                text: $runtime.input,
                isLoading: runtime.isLoading,
                onSend: sendCurrentInput,
                onStop: runtime.stop
            )
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, bottomComposerPadding)
        }
        .background {
            Rectangle()
                .fill(.ultraThinMaterial)
                .opacity(colorScheme == .dark ? 0.50 : 0.78)
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0),
                            .init(color: .black, location: 0.20),
                            .init(color: .black, location: 1)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .ignoresSafeArea(.container, edges: .bottom)
        }
    }

    private var bottomComposerPadding: CGFloat {
        if !isKeyboardVisible && tabBarReserved > 0 {
            return tabBarReserved + 8
        }
        return 8
    }

    private var tabHeader: some View {
        AppTabHeader(
            tab: .chat,
            title: localization.text("agent.title"),
            subtitle: localization.text("chat.subtitle")
        ) {
            LiquidGlassGroup(spacing: 10) {
                HStack(spacing: 10) {
                    toolbarButton(
                        systemImage: "square.and.pencil",
                        label: localization.text("chat.history.new")
                    ) {
                        runtime.requestNewSession()
                    }
                    .disabled(runtime.isSideEffectExecuting)

                    toolbarButton(
                        systemImage: "clock.arrow.circlepath",
                        label: localization.text("settings.agent.history")
                    ) {
                        showsHistory = true
                    }
                }
            }
        }
        .padding(.horizontal, ComicGridLayout.horizontalPadding)
    }

    private var overlayHeader: some View {
        HStack(spacing: 12) {
            Image("BrandTabChat")
                .resizable()
                .scaledToFit()
                .frame(
                    width: AppIconTokens.compactActionButtonSize,
                    height: AppIconTokens.compactActionButtonSize
                )
                .clipShape(Circle())
                .accessibilityHidden(true)

            Text(localization.text("agent.title"))
                .font(.headline)
                .foregroundStyle(.primary)
                .lineLimit(1)

            Spacer()

            toolbarButton(
                systemImage: "square.and.pencil",
                label: localization.text("settings.agent.history.new")
            ) {
                runtime.requestNewSession()
            }
            .disabled(runtime.isSideEffectExecuting)

            toolbarButton(
                systemImage: "clock.arrow.circlepath",
                label: localization.text("settings.agent.history")
            ) {
                showsHistory = true
            }

            toolbarButton(
                systemImage: "xmark",
                label: localization.text("common.close")
            ) {
                uiState.isConversationPresented = false
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 64)
    }

    private func toolbarButton(
        systemImage: String,
        label: String,
        action: @escaping () -> Void
    ) -> some View {
        GlassIconButton(
            systemImage: systemImage,
            size: presentation == .tab
                ? AppIconTokens.headerActionButtonSize
                : AppIconTokens.compactActionButtonSize,
            action: action
        )
        .accessibilityLabel(label)
    }

    private var timelineEntries: [AgentChatTimelineEntry] {
        AgentChatTimelineBuilder.build(
            session: runtime.activeSession,
            localization: localization
        )
    }

    private var lastBubbleSender: AgentChatSender? {
        timelineEntries.last(where: { $0.bubble != nil })?.bubble?.sender
    }

    private var typingTopSpacing: CGFloat {
        guard let lastBubbleSender else { return 0 }
        return lastBubbleSender == .agent
            ? AgentChatTimelineBuilder.groupedBubbleSpacing
            : AgentChatTimelineBuilder.switchedSenderSpacing
    }

    private var timelineAnimationKey: [String] {
        var keys = timelineEntries.map(\.id)
        if runtime.isLoading {
            keys.append("typing")
        }
        if let stateCode = runtime.stateCode {
            keys.append("state:\(stateCode)")
        }
        return keys
    }

    private var messageInsertionTransition: AnyTransition {
        reduceMotion
            ? .opacity
            : .opacity.combined(with: .move(edge: .bottom))
    }

    private var messagesScrollView: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if timelineEntries.isEmpty && !runtime.isLoading {
                        emptyConversation
                    }

                    ForEach(timelineEntries) { entry in
                        timelineRow(for: entry)
                            .id(entry.id)
                            .transition(messageInsertionTransition)
                    }

                    if runtime.isLoading {
                        AgentTypingBubbleView(showsSenderName: lastBubbleSender != .agent)
                            .padding(.top, typingTopSpacing)
                            .id("agentChatTypingIndicatorRow")
                            .transition(messageInsertionTransition)
                    }

                    if let stateCode = runtime.stateCode {
                        Label(
                            localization.text("agent.state.\(stateCode)"),
                            systemImage: "exclamationmark.circle"
                        )
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 34)
                        .padding(.top, 8)
                        .accessibilityIdentifier("agentState-\(stateCode)")
                    }

                    Color.clear
                        .frame(height: 1)
                        .id("agentChatBottomAnchor")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.top, presentation == .tab ? 10 : 14)
                .padding(.bottom, 10)
                .animation(
                    reduceMotion ? nil : .easeOut(duration: 0.20),
                    value: timelineAnimationKey
                )
            }
            .defaultScrollAnchor(
                (timelineEntries.isEmpty && !runtime.isLoading) ? .center : .bottom
            )
            .almaScrollDismissesKeyboardInteractively()
            .onAppear {
                scrollToBottomIfActive(proxy: proxy, animated: false)
            }
            .onChange(of: timelineEntries.count) { _, _ in
                scrollToBottomIfActive(proxy: proxy, animated: !reduceMotion)
            }
            .onChange(of: runtime.isLoading) { _, isLoading in
                if isLoading {
                    scrollToBottomIfActive(proxy: proxy, animated: !reduceMotion)
                }
            }
            .onChange(of: isKeyboardVisible) { _, visible in
                if visible {
                    scrollToBottomIfActive(proxy: proxy, animated: !reduceMotion)
                }
            }
        }
    }

    @ViewBuilder
    private func timelineRow(for entry: AgentChatTimelineEntry) -> some View {
        switch entry {
        case let .timestamp(_, _, label):
            AgentChatTimestampHeaderView(label: label)
        case let .bubble(item):
            let transientData: Data? = {
                if case let .imageThumbnail(callID, _, _) = item.content,
                   let callID {
                    return runtime.transientImageData(for: callID)
                }
                return nil
            }()
            AgentChatBubbleRow(
                item: item,
                transientImageData: transientData,
                onOpenComic: openToolComic
            )
            .padding(.top, item.topSpacing)
        }
    }

    private func scrollToBottomIfActive(proxy: ScrollViewProxy, animated: Bool) {
        guard !timelineEntries.isEmpty || runtime.isLoading || runtime.stateCode != nil else {
            return
        }
        if animated {
            withAnimation(.easeOut(duration: 0.20)) {
                proxy.scrollTo("agentChatBottomAnchor", anchor: .bottom)
            }
        } else {
            proxy.scrollTo("agentChatBottomAnchor", anchor: .bottom)
        }
    }

    private var emptyConversation: some View {
        VStack(spacing: 14) {
            Image("BrandChatHero")
                .resizable()
                .scaledToFit()
                .frame(
                    width: AppIconTokens.heroIllustrationSize,
                    height: AppIconTokens.heroIllustrationSize
                )
                .background(Color.clear)

            if presentation == .tab {
                Text(localization.text("chat.empty.title"))
                    .font(.title3.weight(.bold))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text(localization.text("agent.empty"))
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            if presentation == .tab {
                FlowLayout(spacing: 8) {
                    ForEach(suggestionKeys, id: \.self) { key in
                        Button {
                            sendSuggestion(localization.text(key))
                        } label: {
                            Text(localization.text(key))
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(.primary)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .almaGlassEffect(
                                    in: Capsule(),
                                    interactive: true,
                                    fallbackStroke: Color.white.opacity(0.24)
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(runtime.isLoading)
                    }
                }
                .padding(.top, 6)
                .padding(.horizontal, 8)
            }
        }
        .frame(maxWidth: .infinity, minHeight: presentation == .tab ? 320 : 260)
    }

    private var suggestionKeys: [String] {
        [
            "chat.suggestion.1",
            "chat.suggestion.2",
            "chat.suggestion.3",
            "chat.suggestion.4"
        ]
    }

    private func sendSuggestion(_ text: String) {
        guard !runtime.isLoading else { return }
        runtime.input = text
        sendCurrentInput()
    }

    private func sendCurrentInput() {
        let trimmed = runtime.input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !runtime.isLoading else { return }
        #if os(iOS)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        #endif
        runtime.send()
    }

    private func openToolComic(_ comicID: String) {
        if let onOpenComic {
            onOpenComic(comicID)
            return
        }
        uiState.isConversationPresented = false
        navigation.routeToComic(comicID)
    }

    private func confirmation(_ suspension: AgentLoopSuspension) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "checkmark.shield.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.orange)
                    .frame(width: 34, height: 34)
                    .background(Color.orange.opacity(0.14), in: Circle())

                VStack(alignment: .leading, spacing: 2) {
                    Text(localization.text("agent.confirm.title"))
                        .font(.subheadline.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    Text(localization.text("agent.confirm.subtitle"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
            }

            confirmationDetails(suspension.preview)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 44)

            HStack {
                Button(localization.text("common.cancel"), role: .cancel) {
                    runtime.rejectPending()
                }
                .buttonStyle(.bordered)

                Spacer()

                Button(localization.text("common.confirm")) {
                    runtime.confirmPending()
                }
                .buttonStyle(.borderedProminent)
                .tint(AgentChatPalette.outgoingBubbleFill)
            }
            .padding(.leading, 44)
        }
        .padding(14)
        .almaGlassEffect(
            in: RoundedRectangle(cornerRadius: 20, style: .continuous),
            fallbackStroke: Color.white.opacity(0.14)
        )
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .accessibilityIdentifier("agentConfirmationCard")
    }

    @ViewBuilder
    private func confirmationDetails(_ preview: AgentConfirmationPreview) -> some View {
        switch preview {
        case let .download(_, title, chapters, quality, pages):
            Text("\(title) · \(chapters.count) · \(quality.displayName) · \(pages ?? 0)")
        case let .cancelDownload(_, title, completed, total, state):
            Text("\(title) · \(completed)/\(total) · \(state.rawValue)")
        case let .desiredState(_, title, action, desired):
            Text("\(title) · \(action.rawValue) · \(desired ? "true" : "false")")
        case let .currentPage(host):
            Text(localization.text("agent.confirm.currentPage.provider", host))
        case let .blockedWordAdd(display, normalized),
             let .includedWordAdd(display, normalized):
            Text("\(display) (\(normalized))")
        case let .blockedWordUpdate(oldDisplay, oldNormalized, newDisplay, newNormalized),
             let .includedWordUpdate(oldDisplay, oldNormalized, newDisplay, newNormalized):
            Text("\(oldDisplay) (\(oldNormalized)) → \(newDisplay) (\(newNormalized))")
        case let .blockedWordRemove(display, normalized),
             let .includedWordRemove(display, normalized):
            Text("\(display) (\(normalized))")
        case let .deleteOfflineComic(_, title):
            Text(title)
        case let .commentMutation(comicID, commentID, operation, content, targetExcerpt):
            VStack(alignment: .leading, spacing: 4) {
                Text(localization.text("comments.action.\(operation)"))
                Text(verbatim: "comicID: \(comicID)")
                if let commentID {
                    Text(verbatim: "commentID: \(commentID)")
                }
                if let content {
                    Text(verbatim: "content: \(content)")
                }
                if let targetExcerpt {
                    Text(verbatim: "target: \(targetExcerpt)")
                }
            }
        }
    }
}
