import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Continuous iMessage-style bubble shape that tightens inner corners within a
/// consecutive sender group and adds a subtle tail corner on the group's final item.
nonisolated struct AgentBubbleShape: InsettableShape {
    let sender: AgentChatSender
    let isFirstInGroup: Bool
    let isLastInGroup: Bool
    var insetAmount: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        let standard: CGFloat = 18
        let groupedInner: CGFloat = 6
        let tailCorner: CGFloat = 5

        let topLeading = sender == .agent ? (isFirstInGroup ? standard : groupedInner) : standard
        let bottomLeading = sender == .agent ? (isLastInGroup ? tailCorner : groupedInner) : standard
        let topTrailing = sender == .user ? (isFirstInGroup ? standard : groupedInner) : standard
        let bottomTrailing = sender == .user ? (isLastInGroup ? tailCorner : groupedInner) : standard

        let insetRect = rect.insetBy(dx: insetAmount, dy: insetAmount)
        return UnevenRoundedRectangle(
            topLeadingRadius: max(0, topLeading - insetAmount),
            bottomLeadingRadius: max(0, bottomLeading - insetAmount),
            bottomTrailingRadius: max(0, bottomTrailing - insetAmount),
            topTrailingRadius: max(0, topTrailing - insetAmount),
            style: .continuous
        )
        .path(in: insetRect)
    }

    func inset(by amount: CGFloat) -> AgentBubbleShape {
        var copy = self
        copy.insetAmount += amount
        return copy
    }
}

/// Centered timestamp divider rendered at session start and across day/time gaps.
struct AgentChatTimestampHeaderView: View {
    let label: String

    var body: some View {
        Text(label)
            .font(.caption2.weight(.medium))
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity)
            .padding(.top, 10)
            .padding(.bottom, 6)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Renders one iMessage-aligned row for either the user or Yuki.
struct AgentChatBubbleRow: View {
    let item: AgentChatBubbleItem
    let transientImageData: Data?
    let onOpenComic: (String) -> Void

    @ObservedObject private var localization = AppLocalization.shared
    @Environment(\.colorScheme) private var colorScheme

    private var bubbleShape: AgentBubbleShape {
        AgentBubbleShape(
            sender: item.sender,
            isFirstInGroup: item.isFirstInGroup,
            isLastInGroup: item.isLastInGroup
        )
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            if item.sender == .user {
                Spacer(minLength: 52)
                bubbleContainer
            } else {
                AgentChatLeadingAvatarSlot(showsAvatar: item.isLastInGroup)
                VStack(alignment: .leading, spacing: 3) {
                    if item.showsSenderName {
                        Text(localization.text("agent.title"))
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.leading, 8)
                            .accessibilityIdentifier("agentSenderLabel.\(item.id)")
                    }
                    bubbleContainer
                }
                Spacer(minLength: 36)
            }
        }
    }

    @ViewBuilder
    private var bubbleContainer: some View {
        let isImageOnly: Bool = {
            if case .imageThumbnail = item.content { return true }
            return false
        }()

        Group {
            if isImageOnly {
                bubbleContent
            } else {
                bubbleContent
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .foregroundStyle(
                        item.sender == .user
                            ? AgentChatPalette.outgoingBubbleForeground
                            : AgentChatPalette.incomingBubbleForeground
                    )
                    .tint(item.sender == .user ? .white : Color.almaMint)
                    .background(
                        item.sender == .user
                            ? AgentChatPalette.outgoingBubbleFill
                            : AgentChatPalette.incomingBubbleFill(for: colorScheme),
                        in: bubbleShape
                    )
            }
        }
        // Keep child StaticTexts accessible for XCUITest while exposing a rich bubble summary.
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilitySummary)
        .accessibilityIdentifier("agentBubble.\(item.id)")
    }

    @ViewBuilder
    private var bubbleContent: some View {
        switch item.content {
        case let .text(text):
            AgentChatTextBubbleContent(
                bubbleID: item.id,
                text: text,
                sender: item.sender
            )
        case let .imageThumbnail(_, url, caption):
            AgentChatThumbnailBubbleView(
                bubbleID: item.id,
                shape: bubbleShape,
                imageData: transientImageData,
                url: url,
                caption: caption
            )
        case let .toolGroup(invocations):
            AgentChatToolBubbleContent(
                bubbleID: item.id,
                invocations: invocations
            )
        case let .searchResults(rows, rawContent):
            AgentChatSearchBubbleContent(
                bubbleID: item.id,
                rows: rows,
                rawContent: rawContent,
                onOpenComic: onOpenComic
            )
        }
    }

    private var accessibilitySummary: String {
        let contentText: String
        switch item.content {
        case let .text(text):
            contentText = text
        case let .imageThumbnail(_, _, caption):
            let base = localization.text("agent.tool.imageCaptured")
            contentText = caption.map { "\($0), \(base)" } ?? base
        case let .toolGroup(invocations):
            contentText = AgentChatToolBubbleContent.summaryText(
                for: invocations,
                language: localization.language
            )
        case let .searchResults(rows, _):
            contentText = rows.isEmpty
                ? localization.text("chat.search.empty")
                : localization.text("chat.search.results", rows.count)
        }

        let key = item.sender == .user
            ? "agent.bubble.accessibility.user"
            : "agent.bubble.accessibility.agent"
        return localization.text(key, contentText)
    }
}

/// Three-dot pulsing indicator shown in Yuki's incoming style while generating.
struct AgentTypingBubbleView: View {
    let showsSenderName: Bool

    @ObservedObject private var localization = AppLocalization.shared
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var bubbleShape: AgentBubbleShape {
        AgentBubbleShape(
            sender: .agent,
            isFirstInGroup: showsSenderName,
            isLastInGroup: true
        )
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            AgentChatLeadingAvatarSlot(showsAvatar: true)
            VStack(alignment: .leading, spacing: 3) {
                if showsSenderName {
                    Text(localization.text("agent.title"))
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 8)
                        .accessibilityIdentifier("agentSenderLabel.typing")
                }

                TimelineView(.animation(minimumInterval: 1.0 / 24.0, paused: reduceMotion)) { context in
                    let time = context.date.timeIntervalSinceReferenceDate
                    HStack(spacing: 5) {
                        ForEach(0..<3, id: \.self) { index in
                            let phase = time * 4.2 - Double(index) * 0.65
                            let wave = reduceMotion ? 0.5 : (sin(phase) + 1) * 0.5
                            Circle()
                                .fill(AgentChatPalette.typingDotFill(for: colorScheme))
                                .frame(width: 7, height: 7)
                                .scaleEffect(0.84 + 0.22 * wave)
                                .opacity(0.35 + 0.65 * wave)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .background(
                        AgentChatPalette.incomingBubbleFill(for: colorScheme),
                        in: bubbleShape
                    )
                }
            }
            Spacer(minLength: 36)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(localization.text("agent.typing.accessibility"))
        .accessibilityIdentifier("agentTypingIndicator")
    }
}

// MARK: - Subcomponents

private struct AgentChatLeadingAvatarSlot: View {
    let showsAvatar: Bool

    var body: some View {
        Group {
            if showsAvatar {
                Image("BrandTabChat")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 26, height: 26)
                    .clipShape(Circle())
            } else {
                Color.clear
                    .frame(width: 26, height: 26)
            }
        }
        .accessibilityHidden(true)
    }
}

private struct AgentChatTextBubbleContent: View {
    let bubbleID: String
    let text: String
    let sender: AgentChatSender

    @ObservedObject private var localization = AppLocalization.shared
    @State private var isExpanded = false

    private var isCollapsible: Bool {
        AgentChatTextCollapser.shouldCollapse(text)
    }

    private var displayedText: String {
        if isCollapsible && !isExpanded {
            return AgentChatTextCollapser.preview(of: text)
        }
        return text
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            renderedMarkdown(displayedText)

            if isCollapsible {
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        isExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(localization.text(
                            isExpanded ? "agent.message.collapse" : "agent.message.expand"
                        ))
                        Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                            .font(.caption2.weight(.semibold))
                    }
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(sender == .user ? Color.white.opacity(0.92) : Color.almaMint)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("agentTextCollapseButton.\(bubbleID)")
            }
        }
    }

    @ViewBuilder
    private func renderedMarkdown(_ value: String) -> some View {
        if let attributed = try? AgentMessageMarkdown.attributedString(from: value) {
            Text(attributed)
                .textSelection(.enabled)
                .font(.body)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Text(value)
                .textSelection(.enabled)
                .font(.body)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct AgentChatThumbnailBubbleView: View {
    let bubbleID: String
    let shape: AgentBubbleShape
    let imageData: Data?
    let url: String?
    let caption: String?

    @ObservedObject private var localization = AppLocalization.shared
    @Environment(\.colorScheme) private var colorScheme
    @State private var showsPreview = false

    var body: some View {
        Button {
            showsPreview = true
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                thumbnailImage
                    .frame(maxWidth: 168, maxHeight: 196)
                    .clipped()

                if let caption, !caption.isEmpty {
                    Text(caption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .frame(maxWidth: 168, alignment: .leading)
                        .background(AgentChatPalette.incomingBubbleFill(for: colorScheme))
                }
            }
            .clipShape(shape)
            .overlay {
                shape.stroke(AgentChatPalette.thumbnailBorder(for: colorScheme), lineWidth: 0.8)
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("agentThumbnailBubble.\(bubbleID)")
        .sheet(isPresented: $showsPreview) {
            NavigationStack {
                ScrollView([.vertical, .horizontal]) {
                    fullSizePreviewImage
                        .padding()
                }
                .navigationTitle(caption ?? localization.text("agent.tool.imageCaptured"))
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(localization.text("common.close")) {
                            showsPreview = false
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var thumbnailImage: some View {
        if let imageData, let decoded = decodedImage(from: imageData) {
            decoded
                .resizable()
                .scaledToFill()
                .frame(width: 168, height: 124)
        } else if let url {
            ComicAsyncImage(
                url: url,
                maximumPixelDimension: 480,
                contentMode: .fill
            )
            .frame(width: 168, height: 124)
        } else {
            Label(
                localization.text("agent.tool.imageCaptured"),
                systemImage: "photo"
            )
            .font(.footnote.weight(.medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(AgentChatPalette.incomingBubbleFill(for: colorScheme))
        }
    }

    @ViewBuilder
    private var fullSizePreviewImage: some View {
        if let imageData, let decoded = decodedImage(from: imageData) {
            decoded
                .resizable()
                .scaledToFit()
                .frame(maxWidth: .infinity)
        } else if let url {
            ComicAsyncImage(
                url: url,
                maximumPixelDimension: 1_600,
                contentMode: .fit
            )
        } else {
            Label(
                localization.text("agent.tool.imageCaptured"),
                systemImage: "photo"
            )
            .foregroundStyle(.secondary)
        }
    }

    private func decodedImage(from data: Data) -> Image? {
        #if canImport(UIKit)
        guard let image = UIImage(data: data) else { return nil }
        return Image(uiImage: image)
        #elseif canImport(AppKit)
        guard let image = NSImage(data: data) else { return nil }
        return Image(nsImage: image)
        #else
        return nil
        #endif
    }
}

private struct AgentChatToolBubbleContent: View {
    let bubbleID: String
    let invocations: [AgentChatToolInvocation]

    @ObservedObject private var localization = AppLocalization.shared
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var isExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: leadIcon)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Color.almaMint)

                    Text(Self.summaryText(for: invocations, language: localization.language))
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                        .fixedSize(horizontal: false, vertical: true)

                    Spacer(minLength: 4)

                    Image(systemName: isExpanded ? "chevron.up" : "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("agentToolBubble.\(bubbleID)")

            if isExpanded {
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(invocations) { invocation in
                        let presentation = AgentChatToolPresentation.resolve(
                            invocation.name,
                            language: localization.language
                        )
                        VStack(alignment: .leading, spacing: 4) {
                            Label(presentation.title, systemImage: presentation.icon)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.primary)
                                .fixedSize(horizontal: false, vertical: true)

                            let trimmedArgs = invocation.arguments.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !trimmedArgs.isEmpty && trimmedArgs != "{}" {
                                Text(trimmedArgs)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .textSelection(.enabled)
                            }

                            if let observation = invocation.observation, !observation.isEmpty {
                                Text(observation)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .textSelection(.enabled)
                                    .padding(8)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(
                                        AgentChatPalette.incomingCardSurface(for: colorScheme),
                                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    )
                            }
                        }
                    }
                }
            }
        }
    }

    private var leadIcon: String {
        guard let first = invocations.first else { return "wrench.and.screwdriver" }
        return AgentChatToolPresentation.resolve(first.name, language: localization.language).icon
    }

    static func summaryText(
        for invocations: [AgentChatToolInvocation],
        language: AppLanguage
    ) -> String {
        let titles = invocations.map {
            AgentChatToolPresentation.resolve($0.name, language: language).title
        }
        if titles.count <= 1 {
            let title = titles.first ?? ""
            return AppLocalization.text("agent.tool.summary.single", language: language, title)
        }
        let joined = Array(titles.prefix(2)).joined(separator: " · ")
        return AppLocalization.text("agent.tool.summary.multiple", language: language, titles.count, joined)
    }
}

private struct AgentChatSearchBubbleContent: View {
    let bubbleID: String
    let rows: [AgentSearchResultRow]
    let rawContent: String
    let onOpenComic: (String) -> Void

    @ObservedObject private var localization = AppLocalization.shared
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var showsRaw = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "sparkle.magnifyingglass")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color.almaMint)
                Text(rows.isEmpty
                     ? localization.text("chat.search.empty")
                     : localization.text("chat.search.results", rows.count))
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !rows.isEmpty {
                ForEach(rows.prefix(8)) { row in
                    Button {
                        onOpenComic(row.comicID)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "book.closed")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(Color.almaMint)
                                .frame(width: 28, height: 28)
                                .background(Color.almaMint.opacity(0.12), in: Circle())

                            VStack(alignment: .leading, spacing: 2) {
                                Text(row.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                                    .fixedSize(horizontal: false, vertical: true)
                                Text(row.author.isEmpty
                                     ? "\(row.chapterCount)"
                                     : "\(row.author) · \(row.chapterCount)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                                    .fixedSize(horizontal: false, vertical: true)
                            }

                            Spacer(minLength: 4)

                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(9)
                        .background(
                            AgentChatPalette.incomingCardSurface(for: colorScheme),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                    }
                    .buttonStyle(.plain)
                }
            } else if !rawContent.isEmpty {
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        showsRaw.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(localization.text(showsRaw ? "agent.message.collapse" : "agent.message.expand"))
                        Image(systemName: showsRaw ? "chevron.up" : "chevron.right")
                            .font(.caption2.weight(.semibold))
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("agentSearchRawToggle.\(bubbleID)")

                if showsRaw {
                    Text(rawContent)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
        }
    }
}
