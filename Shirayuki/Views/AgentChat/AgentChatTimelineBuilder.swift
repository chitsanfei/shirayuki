import CoreGraphics
import Foundation

/// Identifies who sent a rendered chat bubble.
nonisolated enum AgentChatSender: String, Equatable, Sendable {
    case user
    case agent
}

/// Paired tool call metadata and its resulting observation within a turn.
nonisolated struct AgentChatToolInvocation: Equatable, Identifiable, Sendable {
    let id: String
    let name: String
    let arguments: String
    let observation: String?
}

/// Visual payload rendered inside an iMessage-style conversation bubble.
nonisolated enum AgentChatBubbleContent: Equatable, Sendable {
    case text(String)
    case imageThumbnail(callID: String?, url: String?, caption: String?)
    case toolGroup([AgentChatToolInvocation])
    case searchResults(rows: [AgentSearchResultRow], rawContent: String)
}

/// Single rendered bubble item with precomputed sender grouping and spacing.
nonisolated struct AgentChatBubbleItem: Equatable, Identifiable, Sendable {
    let id: String
    let turnID: String
    let sender: AgentChatSender
    let content: AgentChatBubbleContent
    let timestamp: Date
    let isFirstInGroup: Bool
    let isLastInGroup: Bool
    let showsSenderName: Bool
    let topSpacing: CGFloat
}

/// Entry in the flat conversation timeline rendered by `AgentConversationView`.
nonisolated enum AgentChatTimelineEntry: Equatable, Identifiable, Sendable {
    case timestamp(id: String, date: Date, label: String)
    case bubble(AgentChatBubbleItem)

    var id: String {
        switch self {
        case let .timestamp(id, _, _): id
        case let .bubble(item): item.id
        }
    }

    var bubble: AgentChatBubbleItem? {
        guard case let .bubble(item) = self else { return nil }
        return item
    }
}

/// Long-text threshold and preview slicing helper for inline bubble expansion.
nonisolated enum AgentChatTextCollapser {
    static let maxCollapsedCharacters = 360
    static let maxCollapsedLines = 10
    static let previewMaxLines = 8
    static let previewMaxCharacters = 280

    /// Returns true when text exceeds either the character or line limit.
    static func shouldCollapse(_ text: String) -> Bool {
        let lineCount = text.split(separator: "\n", omittingEmptySubsequences: false).count
        return text.count > maxCollapsedCharacters || lineCount > maxCollapsedLines
    }

    /// Returns a compact preview capped at `previewMaxLines` lines and `previewMaxCharacters` characters.
    static func preview(of text: String) -> String {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        var wasTruncated = lines.count > previewMaxLines
        var sliced = lines.prefix(previewMaxLines).joined(separator: "\n")
        if sliced.count > previewMaxCharacters {
            sliced = String(sliced.prefix(previewMaxCharacters))
            wasTruncated = true
        }
        let trimmed = sliced.replacingOccurrences(
            of: #"\s+$"#,
            with: "",
            options: .regularExpression
        )
        if wasTruncated || shouldCollapse(text) {
            return trimmed + "…"
        }
        return trimmed
    }
}

/// Tool icon and localized title resolver shared across Agent chat UI components.
nonisolated enum AgentChatToolPresentation {
    static func resolve(_ name: String, language: AppLanguage) -> (title: String, icon: String) {
        switch name {
        case "search":
            return (AppLocalization.text("agent.tool.search", language: language), "magnifyingglass")
        case "openComic":
            return (AppLocalization.text("agent.tool.open", language: language), "book.closed")
        case "startReading":
            return (AppLocalization.text("agent.tool.open", language: language), "play.fill")
        case "goToReaderPage":
            return (AppLocalization.text("agent.tool.readerPage", language: language), "book.pages")
        case "goToReaderChapter":
            return (AppLocalization.text("agent.tool.readerChapter", language: language), "list.bullet")
        case "currentPageContent":
            return (AppLocalization.text("agent.tool.currentPage", language: language), "doc.text.magnifyingglass")
        case "startDownload":
            return (AppLocalization.text("agent.tool.download", language: language), "arrow.down.circle")
        case "cancelDownload":
            return (AppLocalization.text("agent.tool.cancelDownload", language: language), "xmark.circle")
        case "setLiked":
            return (humanizedToolName(name), "heart")
        case "setFavorited":
            return (humanizedToolName(name), "star")
        case "commentPage", "mutateComment":
            return (humanizedToolName(name), "bubble.left")
        case "favoritePage":
            return (humanizedToolName(name), "heart.text.square")
        case "currentContext":
            return (humanizedToolName(name), "info.circle")
        case "currentUser":
            return (humanizedToolName(name), "person.crop.circle")
        case "offlineLibrary":
            return (humanizedToolName(name), "internaldrive")
        case "downloadStatus":
            return (humanizedToolName(name), "arrow.down.circle")
        case "deleteOfflineComic":
            return (humanizedToolName(name), "trash")
        default:
            return (humanizedToolName(name), "wrench.and.screwdriver")
        }
    }

    static func humanizedToolName(_ name: String) -> String {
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
}

/// Converts raw `AgentSession` protocol records into an iMessage timeline with
/// centered day/time-gap headers, paired tool cards, and sender group metadata.
nonisolated enum AgentChatTimelineBuilder {
    static let timestampGapSeconds: TimeInterval = 15 * 60
    static let groupedBubbleSpacing: CGFloat = 3
    static let switchedSenderSpacing: CGFloat = 12

    private struct DraftBubble {
        let id: String
        let turnID: String
        let sender: AgentChatSender
        let content: AgentChatBubbleContent
        let timestamp: Date
    }

    private struct ToolMatch {
        let index: Int
        let content: String
    }

    private enum MarkdownSegment {
        case text(String)
        case image(caption: String?, url: String)
    }

    /// MainActor convenience overload resolving the active UI language inside `@MainActor`.
    @MainActor
    static func build(
        session: AgentSession?,
        localization: AppLocalization? = nil,
        referenceDate: Date = Date(),
        calendar: Calendar = .current
    ) -> [AgentChatTimelineEntry] {
        let language = (localization ?? .shared).language
        return build(
            session: session,
            language: language,
            referenceDate: referenceDate,
            calendar: calendar
        )
    }

    /// Builds timeline entries purely from session records and explicit language/calendar inputs.
    static func build(
        session: AgentSession?,
        language: AppLanguage,
        referenceDate: Date = Date(),
        calendar: Calendar = .current
    ) -> [AgentChatTimelineEntry] {
        guard let session, !session.messages.isEmpty else { return [] }

        let drafts = buildDraftBubbles(from: session)
        guard !drafts.isEmpty else { return [] }

        var needsTimestampBefore = Array(repeating: false, count: drafts.count)
        for index in drafts.indices {
            if index == 0 {
                needsTimestampBefore[index] = true
            } else {
                let previousDate = drafts[index - 1].timestamp
                let currentDate = drafts[index].timestamp
                let crossedDay = !calendar.isDate(previousDate, inSameDayAs: currentDate)
                let exceededGap = currentDate.timeIntervalSince(previousDate) >= timestampGapSeconds
                needsTimestampBefore[index] = crossedDay || exceededGap
            }
        }

        var entries: [AgentChatTimelineEntry] = []
        entries.reserveCapacity(drafts.count + 4)

        for index in drafts.indices {
            let draft = drafts[index]
            let isFirstInGroup: Bool
            if index == 0 || needsTimestampBefore[index] {
                isFirstInGroup = true
            } else {
                isFirstInGroup = drafts[index - 1].sender != draft.sender
            }

            let isLastInGroup: Bool
            if index == drafts.count - 1 || needsTimestampBefore[index + 1] {
                isLastInGroup = true
            } else {
                isLastInGroup = drafts[index + 1].sender != draft.sender
            }

            let topSpacing: CGFloat
            if needsTimestampBefore[index] {
                let label = formatTimestamp(
                    draft.timestamp,
                    language: language,
                    referenceDate: referenceDate,
                    calendar: calendar
                )
                entries.append(.timestamp(
                    id: "ts:\(draft.id)",
                    date: draft.timestamp,
                    label: label
                ))
                topSpacing = 0
            } else {
                topSpacing = isFirstInGroup ? switchedSenderSpacing : groupedBubbleSpacing
            }

            let item = AgentChatBubbleItem(
                id: draft.id,
                turnID: draft.turnID,
                sender: draft.sender,
                content: draft.content,
                timestamp: draft.timestamp,
                isFirstInGroup: isFirstInGroup,
                isLastInGroup: isLastInGroup,
                showsSenderName: draft.sender == .agent && isFirstInGroup,
                topSpacing: topSpacing
            )
            entries.append(.bubble(item))
        }

        return entries
    }

    static func formatTimestamp(
        _ date: Date,
        language: AppLanguage,
        referenceDate: Date = Date(),
        calendar: Calendar = .current
    ) -> String {
        let timeFormatter = DateFormatter()
        timeFormatter.locale = language.locale
        timeFormatter.calendar = calendar
        timeFormatter.dateStyle = .none
        timeFormatter.timeStyle = .short
        let timeString = timeFormatter.string(from: date)

        if calendar.isDate(date, inSameDayAs: referenceDate) {
            return AppLocalization.text("agent.timestamp.today", language: language, timeString)
        }

        if let yesterday = calendar.date(byAdding: .day, value: -1, to: referenceDate),
           calendar.isDate(date, inSameDayAs: yesterday) {
            return AppLocalization.text("agent.timestamp.yesterday", language: language, timeString)
        }

        let startOfDate = calendar.startOfDay(for: date)
        let startOfRef = calendar.startOfDay(for: referenceDate)
        let dayDiff = calendar.dateComponents([.day], from: startOfDate, to: startOfRef).day ?? Int.max

        if dayDiff > 1 && dayDiff < 7 {
            let weekdayFormatter = DateFormatter()
            weekdayFormatter.locale = language.locale
            weekdayFormatter.calendar = calendar
            weekdayFormatter.dateFormat = "EEEE"
            return "\(weekdayFormatter.string(from: date)) \(timeString)"
        }

        let dateFormatter = DateFormatter()
        dateFormatter.locale = language.locale
        dateFormatter.calendar = calendar
        dateFormatter.setLocalizedDateFormatFromTemplate("Mdjm")
        return dateFormatter.string(from: date)
    }

    // MARK: - Draft Construction

    private static func buildDraftBubbles(from session: AgentSession) -> [DraftBubble] {
        var toolMatchesByTurnAndCall: [String: ToolMatch] = [:]
        for (index, record) in session.messages.enumerated() {
            guard case let .tool(turnID, callID, content, _) = record else { continue }
            toolMatchesByTurnAndCall[matchKey(turnID: turnID, callID: callID)] = ToolMatch(
                index: index,
                content: content
            )
        }

        var consumedToolIndices = Set<Int>()
        var drafts: [DraftBubble] = []
        var userCountsByTurn: [String: Int] = [:]
        var assistantStepsByTurn: [String: Int] = [:]
        var orphanToolCountsByTurn: [String: Int] = [:]

        for (index, record) in session.messages.enumerated() {
            let timestamp = session.turnTimestamps?[record.turnID] ?? session.createdAt

            switch record {
            case let .user(turnID, text, _):
                let ordinal = userCountsByTurn[turnID, default: 0]
                userCountsByTurn[turnID] = ordinal + 1
                drafts.append(DraftBubble(
                    id: "turn:\(turnID):u:\(ordinal)",
                    turnID: turnID,
                    sender: .user,
                    content: .text(text),
                    timestamp: timestamp
                ))

            case let .assistant(turnID, envelope, _):
                let step = assistantStepsByTurn[turnID, default: 0]
                assistantStepsByTurn[turnID] = step + 1

                if let text = envelope.text,
                   !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let segments = extractMarkdownSegments(from: text)
                    for (segmentIndex, segment) in segments.enumerated() {
                        switch segment {
                        case let .text(chunk):
                            drafts.append(DraftBubble(
                                id: "turn:\(turnID):a:\(step):t:\(segmentIndex)",
                                turnID: turnID,
                                sender: .agent,
                                content: .text(chunk),
                                timestamp: timestamp
                            ))
                        case let .image(caption, url):
                            drafts.append(DraftBubble(
                                id: "turn:\(turnID):a:\(step):img:\(segmentIndex)",
                                turnID: turnID,
                                sender: .agent,
                                content: .imageThumbnail(callID: nil, url: url, caption: caption),
                                timestamp: timestamp
                            ))
                        }
                    }
                }

                var pendingTools: [AgentChatToolInvocation] = []
                func flushPendingTools() {
                    guard !pendingTools.isEmpty, let firstCallID = pendingTools.first?.id else { return }
                    drafts.append(DraftBubble(
                        id: "turn:\(turnID):a:\(step):tools:\(firstCallID)",
                        turnID: turnID,
                        sender: .agent,
                        content: .toolGroup(pendingTools),
                        timestamp: timestamp
                    ))
                    pendingTools.removeAll()
                }

                for call in envelope.toolCalls {
                    let key = matchKey(turnID: turnID, callID: call.id)
                    let observation: String?
                    if let match = toolMatchesByTurnAndCall[key] {
                        consumedToolIndices.insert(match.index)
                        observation = match.content
                    } else {
                        observation = nil
                    }

                    if call.name == "search", let observation {
                        flushPendingTools()
                        drafts.append(DraftBubble(
                            id: "turn:\(turnID):a:\(step):search:\(call.id)",
                            turnID: turnID,
                            sender: .agent,
                            content: .searchResults(
                                rows: AgentSearchResultRow.parse(observation),
                                rawContent: observation
                            ),
                            timestamp: timestamp
                        ))
                    } else if call.name == "currentPageContent",
                              observation == "current_page_image_ready" {
                        flushPendingTools()
                        drafts.append(DraftBubble(
                            id: "turn:\(turnID):a:\(step):page:\(call.id)",
                            turnID: turnID,
                            sender: .agent,
                            content: .imageThumbnail(callID: call.id, url: nil, caption: nil),
                            timestamp: timestamp
                        ))
                    } else {
                        pendingTools.append(AgentChatToolInvocation(
                            id: call.id,
                            name: call.name,
                            arguments: call.arguments,
                            observation: observation
                        ))
                    }
                }
                flushPendingTools()

            case let .tool(turnID, callID, content, _):
                guard !consumedToolIndices.contains(index) else { continue }
                let ordinal = orphanToolCountsByTurn[turnID, default: 0]
                orphanToolCountsByTurn[turnID] = ordinal + 1
                drafts.append(DraftBubble(
                    id: "turn:\(turnID):orphan:\(callID):\(ordinal)",
                    turnID: turnID,
                    sender: .agent,
                    content: .toolGroup([
                        AgentChatToolInvocation(
                            id: callID,
                            name: callID,
                            arguments: "{}",
                            observation: content
                        )
                    ]),
                    timestamp: timestamp
                ))
            }
        }

        return drafts
    }

    private static func matchKey(turnID: String, callID: String) -> String {
        "\(turnID)\u{0}\(callID)"
    }

    private static func extractMarkdownSegments(from text: String) -> [MarkdownSegment] {
        guard text.contains("![") else { return [.text(text)] }
        let pattern = #"!\[([^\]]*)\]\((https?://[^\s)]+)\)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return [.text(text)]
        }

        let nsText = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
        guard !matches.isEmpty else { return [.text(text)] }

        var segments: [MarkdownSegment] = []
        var cursor = 0

        for match in matches {
            let matchRange = match.range(at: 0)
            if matchRange.location > cursor {
                let prefix = nsText.substring(
                    with: NSRange(location: cursor, length: matchRange.location - cursor)
                )
                let trimmed = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    segments.append(.text(trimmed))
                }
            }

            let caption = nsText.substring(with: match.range(at: 1))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let url = nsText.substring(with: match.range(at: 2))
            segments.append(.image(caption: caption.isEmpty ? nil : caption, url: url))
            cursor = matchRange.location + matchRange.length
        }

        if cursor < nsText.length {
            let suffix = nsText.substring(from: cursor)
            let trimmed = suffix.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                segments.append(.text(trimmed))
            }
        }

        return segments.isEmpty ? [.text(text)] : segments
    }
}
