import SwiftUI
import XCTest
@testable import Shirayuki

@MainActor
final class AgentUITests: XCTestCase {
    func testAgentMessageMarkdownPreservesLineBreaksAndInlineFormatting() throws {
        let attributed = try AgentMessageMarkdown.attributedString(
            from: "first line\nsecond **bold** line"
        )

        XCTAssertEqual(String(attributed.characters), "first line\nsecond bold line")
        XCTAssertTrue(
            attributed.runs.contains {
                $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true
            }
        )
    }

    func testFloatingButtonPositionClampsInsideSafeArea() {
        let position = AgentUIState.shared.clamped(
            CGPoint(x: -100, y: 1_000),
            in: CGRect(x: 0, y: 0, width: 320, height: 640),
            safeArea: EdgeInsets(top: 44, leading: 0, bottom: 34, trailing: 0),
            buttonSize: 56
        )

        XCTAssertEqual(position.x, 36)
        XCTAssertEqual(position.y, 570)
    }
 
    func testReaderPlacementReservesToolbarZones() {
        let position = AgentUIState.shared.clamped(
            CGPoint(x: 200, y: 1_000),
            in: CGRect(x: 0, y: 0, width: 320, height: 640),
            safeArea: EdgeInsets(top: 44, leading: 0, bottom: 34, trailing: 0),
            buttonSize: 56,
            reservedTop: 64,
            reservedBottom: 190
        )

        XCTAssertEqual(position.x, 200)
        XCTAssertEqual(position.y, 380)
    }

    func testToolCallParserProducesTypedOpenComicCommand() throws {
        let parsed = try AgentToolCatalog().parse(.init(
            id: "call-1",
            name: "openComic",
            arguments: #"{"comic_id":"comic-42"}"#
        )).get()

        XCTAssertEqual(parsed.command, .openComic(comicID: "comic-42"))
    }

    func testToolCallParserRejectsUnknownAndMalformedCalls() {
        let catalog = AgentToolCatalog()
        XCTAssertEqual(
            catalog.parse(.init(id: "call-2", name: "rawHTTP", arguments: #"{"url":"https://example.com"}"#)),
            .failure(.unknownTool)
        )
        XCTAssertEqual(
            catalog.parse(.init(id: "call-3", name: "openComic", arguments: "not-json")),
            .failure(.invalidJSON)
        )
    }

    func testToolCallParserDefaultsOnlyMissingSortAndRejectsInvalidSort() throws {
        let catalog = AgentToolCatalog()
        XCTAssertEqual(
            try catalog.parse(.init(
                id: "call-missing-sort",
                name: "search",
                arguments: #"{"keyword":"comic"}"#
            )).get().command,
            .search(keyword: "comic", sort: .dd)
        )
        XCTAssertEqual(
            catalog.parse(.init(
                id: "call-invalid-sort",
                name: "search",
                arguments: #"{"keyword":"comic","sort":"not-a-sort"}"#
            )),
            .failure(.invalidValue)
        )
    }

    func testAgentTitleIsYukiAcrossAllSupportedLanguages() {
        for language in AppLanguage.allCases {
            XCTAssertEqual(
                AppLocalization.text("agent.title", language: language),
                "Yuki",
                "Expected Yuki title for \(language.rawValue)"
            )
        }
    }

    func testTimelineBuilderGroupsConsecutiveMessagesAndControlsYukiSenderLabel() {
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current

        let session = AgentSession(
            id: UUID(),
            ownerKey: AgentSessionOwner.anonymous,
            title: "Test",
            createdAt: baseDate,
            updatedAt: baseDate.addingTimeInterval(1_200),
            messages: [
                .user(turnID: "t1", text: "u1", closesTurn: true),
                .user(turnID: "t2", text: "u2", closesTurn: false),
                .assistant(
                    turnID: "t2",
                    envelope: AgentAssistantEnvelope(text: "a1", toolCalls: []),
                    closesTurn: false
                ),
                .assistant(
                    turnID: "t2",
                    envelope: AgentAssistantEnvelope(text: "a2", toolCalls: []),
                    closesTurn: true
                ),
                .assistant(
                    turnID: "t3",
                    envelope: AgentAssistantEnvelope(text: "a3-after-gap", toolCalls: []),
                    closesTurn: true
                )
            ],
            turnTimestamps: [
                "t1": baseDate,
                "t2": baseDate.addingTimeInterval(60),
                "t3": baseDate.addingTimeInterval(60 + 16 * 60)
            ]
        )

        let entries = AgentChatTimelineBuilder.build(
            session: session,
            language: .english,
            referenceDate: baseDate.addingTimeInterval(1_200),
            calendar: calendar
        )

        let timestamps = entries.compactMap { entry -> String? in
            if case let .timestamp(_, _, label) = entry { return label }
            return nil
        }
        XCTAssertEqual(timestamps.count, 2)

        let bubbles = entries.compactMap(\.bubble)
        XCTAssertEqual(bubbles.count, 5)

        // User 1 (after initial timestamp) & User 2 (grouped, 3pt spacing, no sender name)
        XCTAssertEqual(bubbles[0].sender, .user)
        XCTAssertTrue(bubbles[0].isFirstInGroup)
        XCTAssertFalse(bubbles[0].isLastInGroup)
        XCTAssertFalse(bubbles[0].showsSenderName)
        XCTAssertEqual(bubbles[0].topSpacing, 0)

        XCTAssertEqual(bubbles[1].sender, .user)
        XCTAssertFalse(bubbles[1].isFirstInGroup)
        XCTAssertTrue(bubbles[1].isLastInGroup)
        XCTAssertFalse(bubbles[1].showsSenderName)
        XCTAssertEqual(bubbles[1].topSpacing, AgentChatTimelineBuilder.groupedBubbleSpacing)

        // Agent 1 (switched sender -> 12pt spacing, shows "Yuki" name) & Agent 2 (3pt spacing, no name)
        XCTAssertEqual(bubbles[2].sender, .agent)
        XCTAssertTrue(bubbles[2].isFirstInGroup)
        XCTAssertFalse(bubbles[2].isLastInGroup)
        XCTAssertTrue(bubbles[2].showsSenderName)
        XCTAssertEqual(bubbles[2].topSpacing, AgentChatTimelineBuilder.switchedSenderSpacing)

        XCTAssertEqual(bubbles[3].sender, .agent)
        XCTAssertFalse(bubbles[3].isFirstInGroup)
        XCTAssertTrue(bubbles[3].isLastInGroup)
        XCTAssertFalse(bubbles[3].showsSenderName)
        XCTAssertEqual(bubbles[3].topSpacing, AgentChatTimelineBuilder.groupedBubbleSpacing)

        // Agent 3 (after >= 15 min timestamp separator -> starts new group and shows "Yuki" again)
        XCTAssertEqual(bubbles[4].sender, .agent)
        XCTAssertTrue(bubbles[4].isFirstInGroup)
        XCTAssertTrue(bubbles[4].isLastInGroup)
        XCTAssertTrue(bubbles[4].showsSenderName)
        XCTAssertEqual(bubbles[4].topSpacing, 0)
    }

    func testTimelineBuilderInsertsDayBoundaryTimestampAndSkipsShortSameDayGap() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current

        let beforeMidnight = Date(timeIntervalSince1970: 1_700_006_280) // 2023-11-14 23:58:00 UTC
        let tenMinutesSameGroup = beforeMidnight.addingTimeInterval(-10 * 60)
        let afterMidnight = beforeMidnight.addingTimeInterval(4 * 60) // +4 min, crosses midnight

        let session = AgentSession(
            id: UUID(),
            ownerKey: AgentSessionOwner.anonymous,
            title: "DayBoundary",
            createdAt: tenMinutesSameGroup,
            updatedAt: afterMidnight,
            messages: [
                .user(turnID: "t1", text: "msg1", closesTurn: true),
                .user(turnID: "t2", text: "msg2", closesTurn: true),
                .user(turnID: "t3", text: "msg3", closesTurn: true)
            ],
            turnTimestamps: [
                "t1": tenMinutesSameGroup,
                "t2": beforeMidnight,
                "t3": afterMidnight
            ]
        )

        let entries = AgentChatTimelineBuilder.build(
            session: session,
            language: .simplifiedChinese,
            referenceDate: afterMidnight,
            calendar: calendar
        )

        // Expected: [ts(t1), bubble(t1), bubble(t2), ts(t3), bubble(t3)]
        XCTAssertEqual(entries.count, 5)
        if case .timestamp = entries[0] {} else { XCTFail("Expected initial timestamp") }
        XCTAssertNotNil(entries[1].bubble)
        XCTAssertNotNil(entries[2].bubble)
        if case .timestamp = entries[3] {} else { XCTFail("Expected day-boundary timestamp even under 15 minutes") }
        XCTAssertTrue(entries[4].bubble?.isFirstInGroup == true)
    }

    func testTimelineBuilderPairsToolsSearchResultsAndImagesAndCollapsesLongText() {
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
        let searchPayload = "comicID=c1;title=Snow;author=Yuki;chapterCount=3"
        let session = AgentSession(
            id: UUID(),
            ownerKey: AgentSessionOwner.anonymous,
            title: "Tools",
            createdAt: baseDate,
            updatedAt: baseDate,
            messages: [
                .user(turnID: "t1", text: "search & inspect", closesTurn: false),
                .assistant(
                    turnID: "t1",
                    envelope: AgentAssistantEnvelope(
                        text: nil,
                        toolCalls: [
                            AgentLLMToolCall(id: "c-ctx", name: "currentContext", arguments: "{}"),
                            AgentLLMToolCall(id: "c-search", name: "search", arguments: #"{"keyword":"snow"}"#),
                            AgentLLMToolCall(id: "c-page", name: "currentPageContent", arguments: "{}")
                        ]
                    ),
                    closesTurn: false
                ),
                .tool(turnID: "t1", callID: "c-ctx", content: "surface=home", closesTurn: false),
                .tool(turnID: "t1", callID: "c-search", content: searchPayload, closesTurn: false),
                .tool(turnID: "t1", callID: "c-page", content: "current_page_image_ready", closesTurn: true)
            ],
            turnTimestamps: ["t1": baseDate]
        )

        let bubbles = AgentChatTimelineBuilder.build(
            session: session,
            language: .english,
            referenceDate: baseDate
        ).compactMap(\.bubble)

        XCTAssertEqual(bubbles.count, 4)
        guard case let .toolGroup(tools) = bubbles[1].content else {
            return XCTFail("Expected toolGroup bubble")
        }
        XCTAssertEqual(tools.count, 1)
        XCTAssertEqual(tools[0].name, "currentContext")
        XCTAssertEqual(tools[0].observation, "surface=home")

        guard case let .searchResults(rows, rawContent) = bubbles[2].content else {
            return XCTFail("Expected searchResults bubble")
        }
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0].title, "Snow")
        XCTAssertEqual(rawContent, searchPayload)

        guard case let .imageThumbnail(callID, url, _) = bubbles[3].content else {
            return XCTFail("Expected imageThumbnail bubble")
        }
        XCTAssertEqual(callID, "c-page")
        XCTAssertNil(url)

        let shortText = String(repeating: "a", count: 360)
        XCTAssertFalse(AgentChatTextCollapser.shouldCollapse(shortText))
        XCTAssertTrue(AgentChatTextCollapser.shouldCollapse(shortText + "b"))

        let multilineText = (1...11).map { "line \($0)" }.joined(separator: "\n")
        XCTAssertTrue(AgentChatTextCollapser.shouldCollapse(multilineText))
        let preview = AgentChatTextCollapser.preview(of: multilineText)
        XCTAssertTrue(preview.hasSuffix("…"))
        XCTAssertEqual(preview.split(separator: "\n").count, AgentChatTextCollapser.previewMaxLines)
    }
}
