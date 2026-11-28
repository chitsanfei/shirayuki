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

/// Codex-style conversation surface backed by the persistent AgentRuntime.
struct AgentConversationView: View {
    let presentation: AgentConversationPresentation
    let onOpenComic: ((String) -> Void)?

    @EnvironmentObject private var runtime: AgentRuntime
    @EnvironmentObject private var uiState: AgentUIState
    @EnvironmentObject private var navigation: AppNavigationCoordinator
    @ObservedObject private var localization = AppLocalization.shared
    @Environment(\.glassTabBarReservedHeight) private var tabBarReserved
    @State private var showsHistory = false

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
        .sheet(isPresented: $showsHistory) {
            NavigationStack { AgentSessionHistoryView() }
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
        GeometryReader { geometry in
            let topInset = max(geometry.safeAreaInsets.top, 10)
            let bottomInset = max(geometry.safeAreaInsets.bottom, 8)
            let panelWidth = min(max(geometry.size.width - 20, 320), 680)
            let panelHeight = max(
                min(geometry.size.height - topInset - bottomInset, 760),
                360
            )
            VStack(spacing: 0) {
                header
                Divider()
                messages
                if let suspension = runtime.pendingConfirmation {
                    confirmation(suspension)
                }
                composer
            }
            .frame(width: panelWidth, height: panelHeight)
            .background(.regularMaterial)
            .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 26, style: .continuous)
                    .stroke(Color.primary.opacity(0.08), lineWidth: 1)
            }
            .shadow(color: .black.opacity(0.20), radius: 30, x: 0, y: 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .padding(.horizontal, 10)
            .padding(.top, topInset)
            .padding(.bottom, bottomInset)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("agentConversationPanel")
        }
    }

    private var tabBody: some View {
        ZStack {
            AppGlassBackdrop()
            VStack(spacing: 0) {
                header
                messages
                if let suspension = runtime.pendingConfirmation {
                    confirmation(suspension)
                }
                composer
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("agentConversationPanel")
    }

    @ViewBuilder
    private var header: some View {
        if presentation == .tab {
            tabHeader
        } else {
            overlayHeader
        }
    }

    private var tabHeader: some View {
        AppTabHeader(
            tab: .chat,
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
        .padding(.horizontal, 18)
    }

    private var overlayHeader: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(Color.accentColor.opacity(0.12))
                Image(systemName: "sparkles")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(Color.accentColor)
            }
            .frame(width: 38, height: 38)

            Text(localization.text("agent.title"))
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.primary)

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
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 40, height: 40)
                .almaGlassEffect(
                    in: Circle(),
                    interactive: true,
                    fallbackStroke: Color.white.opacity(0.16)
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private var messages: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    if runtime.activeSession?.messages.isEmpty ?? true {
                        emptyConversation
                    }

                    ForEach(
                        Array((runtime.activeSession?.messages ?? []).enumerated()),
                        id: \.offset
                    ) { index, record in
                        message(record)
                            .id(index)
                    }

                    if runtime.isLoading {
                        AgentThinkingRow(title: localization.text("agent.loading"))
                            .padding(.leading, 44)
                    }

                    if let stateCode = runtime.stateCode {
                        Label(
                            localization.text("agent.state.\(stateCode)"),
                            systemImage: "exclamationmark.circle"
                        )
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        .padding(.leading, 44)
                        .accessibilityIdentifier("agentState-\(stateCode)")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 20)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: runtime.activeSession?.messages.count ?? 0) { _, count in
                guard count > 0 else { return }
                withAnimation(.easeOut(duration: 0.18)) {
                    proxy.scrollTo(count - 1, anchor: .bottom)
                }
            }
        }
    }

    private var emptyConversation: some View {
        VStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [
                                Color.accentColor.opacity(0.92),
                                Color(red: 0.98, green: 0.55, blue: 0.72).opacity(0.78)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                Image("KubaiChat")
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 28, height: 28)
                    .foregroundStyle(.white)
            }
            .frame(width: 64, height: 64)
            .overlay {
                Circle().stroke(Color.white.opacity(0.28), lineWidth: 0.8)
            }
            .shadow(color: .black.opacity(0.16), radius: 10, y: 4)

            if presentation == .tab {
                Text(localization.text("chat.empty.title"))
                    .font(.system(size: 20, weight: .bold, design: .rounded))
            }

            Text(localization.text("agent.empty"))
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            if presentation == .tab {
                FlowLayout(spacing: 8) {
                    ForEach(suggestionKeys, id: \.self) { key in
                        Button {
                            sendSuggestion(localization.text(key))
                        } label: {
                            Text(localization.text(key))
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(.primary)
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

    private func toolPresentation(_ name: String) -> (title: String, icon: String) {
        switch name {
        case "search": return (localization.text("agent.tool.search"), "magnifyingglass")
        case "openComic": return (localization.text("agent.tool.open"), "book.closed")
        case "startReading": return (localization.text("agent.tool.open"), "play.fill")
        case "goToReaderPage": return (localization.text("agent.tool.readerPage"), "book.pages")
        case "goToReaderChapter": return (localization.text("agent.tool.readerChapter"), "list.bullet")
        case "currentPageContent": return (localization.text("agent.tool.currentPage"), "doc.text.magnifyingglass")
        case "startDownload": return (localization.text("agent.tool.download"), "arrow.down.circle")
        case "cancelDownload": return (localization.text("agent.tool.cancelDownload"), "xmark.circle")
        case "setLiked": return (humanizedToolName(name), "heart")
        case "setFavorited": return (humanizedToolName(name), "star")
        case "commentPage", "mutateComment": return (humanizedToolName(name), "bubble.left")
        case "favoritePage": return (humanizedToolName(name), "heart.text.square")
        case "currentContext": return (humanizedToolName(name), "info.circle")
        case "currentUser": return (humanizedToolName(name), "person.crop.circle")
        case "offlineLibrary": return (humanizedToolName(name), "internaldrive")
        case "downloadStatus": return (humanizedToolName(name), "arrow.down.circle")
        case "deleteOfflineComic": return (humanizedToolName(name), "trash")
        default: return (humanizedToolName(name), "wrench.and.screwdriver")
        }
    }

    private func humanizedToolName(_ name: String) -> String {
        var result = ""
        for character in name {
            if character.isUppercase, !result.isEmpty {
                result.append(" ")
            }
            result.append(character)
        }
        guard let first = result.first else { return name }
        return first.uppercased() + result.dropFirst()
    }

    @ViewBuilder
    private func message(_ record: AgentProtocolMessageRecord) -> some View {
        switch record {
        case let .user(_, text, _):
            HStack(alignment: .top) {
                Spacer(minLength: 52)
                Text(text)
                    .textSelection(.enabled)
                    .font(.body)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 17))
            }

        case let .assistant(_, envelope, _):
            VStack(alignment: .leading, spacing: 9) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 32, height: 32)
                        .background(Color.accentColor.opacity(0.10), in: Circle())
                    if let text = envelope.text, !text.isEmpty {
                        markdownText(text)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 5)
                    }
                }

                if !envelope.toolCalls.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(localization.text("agent.toolCalls", envelope.toolCalls.count))
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.tertiary)
                        FlowLayout(spacing: 6) {
                            ForEach(envelope.toolCalls, id: \.id) { call in
                                let presentation = toolPresentation(call.name)
                                Label(presentation.title, systemImage: presentation.icon)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 6)
                                    .almaGlassEffect(
                                        in: Capsule(),
                                        fallbackStroke: Color.white.opacity(0.10)
                                    )
                            }
                        }
                    }
                    .padding(.leading, 42)
                }
            }

        case let .tool(_, callID, content, _):
            if toolNamesByCallID[callID] == "search" {
                searchResultsView(content)
            } else {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "terminal")
                        .foregroundStyle(.secondary)
                    Text(content)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(10)
                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                .padding(.leading, 42)
            }
        }
    }

    private var toolNamesByCallID: [String: String] {
        var names: [String: String] = [:]
        for record in runtime.activeSession?.messages ?? [] {
            guard case let .assistant(_, envelope, _) = record else { continue }
            for call in envelope.toolCalls {
                names[call.id] = call.name
            }
        }
        return names
    }

    @ViewBuilder
    private func searchResultsView(_ content: String) -> some View {
        let rows = AgentSearchResultRow.parse(content)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "sparkle.magnifyingglass")
                    .font(.system(size: 12, weight: .semibold))
                Text(rows.isEmpty
                     ? localization.text("chat.search.empty")
                     : localization.text("chat.search.results", rows.count))
                    .font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(.secondary)

            if !rows.isEmpty {
                ForEach(rows.prefix(8)) { row in
                    Button {
                        openToolComic(row.comicID)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "book.closed")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Color.accentColor)
                                .frame(width: 30, height: 30)
                                .background(Color.accentColor.opacity(0.10), in: Circle())

                            VStack(alignment: .leading, spacing: 1) {
                                Text(row.title)
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .lineLimit(1)
                                Text(row.author.isEmpty
                                     ? "\(row.chapterCount)"
                                     : "\(row.author) · \(row.chapterCount)")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }

                            Spacer(minLength: 4)

                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(9)
                        .background(
                            Color.secondary.opacity(0.07),
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 42)
    }

    private func openToolComic(_ comicID: String) {
        if let onOpenComic {
            onOpenComic(comicID)
            return
        }
        uiState.isConversationPresented = false
        navigation.routeToComic(comicID)
    }

    @ViewBuilder
    private func markdownText(_ value: String) -> some View {
        if let attributed = try? AgentMessageMarkdown.attributedString(from: value) {
            Text(attributed)
                .textSelection(.enabled)
                .font(.body)
                .foregroundStyle(.primary)
        } else {
            Text(value)
                .textSelection(.enabled)
                .font(.body)
                .foregroundStyle(.primary)
        }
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
                        .font(.system(size: 15, weight: .semibold))
                    Text(localization.text("agent.confirm.subtitle"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            confirmationDetails(suspension.preview)
                .font(.footnote)
                .foregroundStyle(.secondary)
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
                .tint(Color.accentColor)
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
    private var composer: some View {
        VStack(spacing: 0) {
            if presentation == .overlay {
                Divider()
            }
            HStack(alignment: .bottom, spacing: 10) {
                TextField(
                    localization.text("agent.input.placeholder"),
                    text: $runtime.input,
                    axis: .vertical
                )
                .lineLimit(1...5)
                .submitLabel(.send)
                .padding(.horizontal, 15)
                .padding(.vertical, 11)
                .modifier(AgentComposerFieldBackground(isTab: presentation == .tab))
                .accessibilityIdentifier("agentInput")
                .onSubmit { sendCurrentInput() }

                if runtime.isLoading {
                    Button(action: runtime.stop) {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 14, weight: .bold))
                            .frame(width: 42, height: 42)
                            .background(Color.secondary.opacity(0.12), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("agentStopButton")
                    .accessibilityLabel(localization.text("agent.stop"))
                } else {
                    Button(action: sendCurrentInput) {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 17, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 42, height: 42)
                            .background(
                                runtime.input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                    ? AnyShapeStyle(Color.secondary.opacity(0.24))
                                    : AnyShapeStyle(Color.accentColor),
                                in: Circle()
                            )
                            .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
                    }
                    .buttonStyle(.plain)
                    .disabled(runtime.input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("agentSendButton")
                    .accessibilityLabel(localization.text("agent.send"))
                }
            }
            .padding(.horizontal, presentation == .tab ? 16 : 12)
            .padding(.top, presentation == .tab ? 8 : 12)
            .padding(.bottom, presentation == .tab ? tabBarReserved + 6 : 12)
        }
        .background(presentation == .tab ? Color.clear : Color.secondary.opacity(0.04))
    }

}

private struct AgentComposerFieldBackground: ViewModifier {
    let isTab: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if isTab {
            content.almaGlassEffect(
                in: RoundedRectangle(cornerRadius: 21, style: .continuous),
                fallbackStroke: Color.white.opacity(0.26)
            )
        } else {
            content.background(
                Color.secondary.opacity(0.08),
                in: RoundedRectangle(cornerRadius: 18, style: .continuous)
            )
        }
    }
}

/// Compact "thinking" primitive: animated agent mark, label, and elapsed time.
private struct AgentThinkingRow: View {
    let title: String
    @State private var startedAt = Date()
    @State private var pulsing = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            HStack(spacing: 10) {
                ZStack {
                    Circle().fill(Color.accentColor.opacity(0.12))
                    Image("KubaiChat")
                        .renderingMode(.template)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 15, height: 15)
                        .foregroundStyle(Color.accentColor)
                        .opacity(pulsing ? 0.55 : 1)
                        .animation(
                            .easeInOut(duration: 0.9).repeatForever(autoreverses: true),
                            value: pulsing
                        )
                }
                .frame(width: 30, height: 30)

                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 12.5, weight: .semibold))
                    Text(String(format: "%.1fs", max(0, context.date.timeIntervalSince(startedAt))))
                        .font(.system(size: 10.5, weight: .medium, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .almaGlassEffect(
                in: Capsule(),
                fallbackStroke: Color.white.opacity(0.12)
            )
        }
        .onAppear { pulsing = true }
    }
}
