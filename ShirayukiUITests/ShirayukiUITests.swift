import XCTest

/// Exercises the deterministic unauthenticated Agent and Settings surfaces.
final class ShirayukiUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testAgentButtonOpensConversationOnLaunch() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-uitest-mock-session",
            "-uitest-reset-agent-position"
        ]
        app.launch()

        waitUntil(element(app, id: "feedPage.mock-comic-1"), predicate: "exists == true", timeout: 15)
        XCTAssertFalse(
            app.buttons["agentFloatingButton"].exists,
            "Floating agent button must be suppressed on immersive recommended feed"
        )

        tapModeChip(app, chipID: "homeModeChip.latest")
        assertSectionTitle(app, expectedText: "最新", expectedModeRawValue: "latest")

        let button = app.buttons["agentFloatingButton"]
        safeTap(button, in: app, timeout: 12)
        waitUntil(app.otherElements["agentConversationPanel"], predicate: "exists == true", timeout: 10)
    }

    @MainActor
    func testAgentSendShowsUserMessageImmediately() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-uitest-mock-session",
            "--ui-test-agent-failing-provider"
        ]
        app.launch()

        waitUntil(element(app, id: "feedPage.mock-comic-1"), predicate: "exists == true", timeout: 15)
        tapModeChip(app, chipID: "homeModeChip.latest")
        assertSectionTitle(app, expectedText: "最新", expectedModeRawValue: "latest")

        let agentButton = app.buttons["agentFloatingButton"]
        safeTap(agentButton, in: app, timeout: 12)
        let input = app.descendants(matching: .any).matching(identifier: "agentInput").firstMatch
        safeTap(input, in: app, timeout: 12)
        input.typeText("hello-live")
        let sendButton = app.buttons.matching(identifier: "agentSendButton").firstMatch
        safeTap(sendButton, in: app, timeout: 10)
        waitUntil(app.staticTexts["hello-live"], predicate: "exists == true", timeout: 10)
        waitUntil(
            app.descendants(matching: .any)
                .matching(identifier: "agentState-transport_networkFailed")
                .firstMatch,
            predicate: "exists == true",
            timeout: 10
        )
        attachScreenshot(app, name: "Agent conversation with visible user message")
    }

    @MainActor
    func testChatTabSendShowsUserMessageImmediately() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-uitest-mock-session",
            "--ui-test-agent-failing-provider"
        ]
        app.launch()

        waitUntil(element(app, id: "feedPage.mock-comic-1"), predicate: "exists == true", timeout: 15)
        selectRootTab(app, index: 1, fallbackID: "glassTabBar.chat")

        let chatPanel = element(app, id: "agentConversationPanel")
        waitUntil(chatPanel, predicate: "exists == true", timeout: 10)

        let input = app.descendants(matching: .any).matching(identifier: "agentInput").firstMatch
        safeTap(input, in: app, timeout: 12)
        input.typeText("hello-mint")

        let sendButton = app.buttons.matching(identifier: "agentSendButton").firstMatch
        safeTap(sendButton, in: app, timeout: 10)

        waitUntil(app.staticTexts["hello-mint"], predicate: "exists == true", timeout: 10)
        waitUntil(
            app.descendants(matching: .any)
                .matching(identifier: "agentState-transport_networkFailed")
                .firstMatch,
            predicate: "exists == true",
            timeout: 10
        )
        attachScreenshot(app, name: "Chat tab user bubble mint")
    }

    @MainActor
    func testAgentConversationIMessageLightDarkAndAccessibility2() throws {
        XCUIDevice.shared.orientation = .portrait

        // 1. Light mode showcase
        let lightApp = XCUIApplication()
        lightApp.launchArguments = ["--screenshot-mock", "--ui-test-agent-showcase"]
        lightApp.launchEnvironment["SHIRAYUKI_SCREENSHOT_MOCK"] = "1"
        lightApp.launchEnvironment["SHIRAYUKI_SCREENSHOT_THEME"] = "light"
        lightApp.launchEnvironment["SHIRAYUKI_SCREENSHOT_LANGUAGE"] = "zh-Hans"
        lightApp.launch()

        waitUntil(element(lightApp, id: "agentConversationPanel"), predicate: "exists == true", timeout: 12)
        let header = element(lightApp, id: "appTabHeader.chat")
        waitUntil(header, predicate: "exists == true", timeout: 8)
        XCTAssertTrue(header.staticTexts["Yuki"].waitForExistence(timeout: 5), "Top header must show Yuki")

        let lightUserText = lightApp.staticTexts["画风好柔和！今晚就看这部"]
        waitUntil(lightUserText, predicate: "exists == true", timeout: 8)
        let lightUserFrame = waitForValidFrame(lightUserText, timeout: 6)

        let typingIndicator = element(lightApp, id: "agentTypingIndicator")
        waitUntil(typingIndicator, predicate: "exists == true", timeout: 8)

        let lightInput = lightApp.descendants(matching: .any).matching(identifier: "agentInput").firstMatch
        let lightInputFrame = waitForValidFrame(lightInput, timeout: 6)

        // Turn 1 consecutive Yuki group renders only one "Yuki" sender label.
        let turn1SenderLabels = lightApp.staticTexts.matching(
            NSPredicate(format: "identifier BEGINSWITH 'agentSenderLabel.turn:showcase-turn-1'")
        )
        XCTAssertLessThanOrEqual(turn1SenderLabels.count, 1)
        if turn1SenderLabels.count == 1 {
            XCTAssertEqual(turn1SenderLabels.firstMatch.label, "Yuki")
        }

        // Native tab bar or fallback bar keeps "对话".
        if lightApp.tabBars.firstMatch.exists {
            XCTAssertTrue(lightApp.tabBars.buttons["对话"].exists)
        } else {
            XCTAssertTrue(lightApp.buttons["glassTabBar.chat"].exists)
        }

        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        attachScreenshot(lightApp, name: "agent-chat-light.png")
        lightApp.terminate()

        // 2. Dark mode showcase
        let darkApp = XCUIApplication()
        darkApp.launchArguments = ["--screenshot-mock", "--ui-test-agent-showcase"]
        darkApp.launchEnvironment["SHIRAYUKI_SCREENSHOT_MOCK"] = "1"
        darkApp.launchEnvironment["SHIRAYUKI_SCREENSHOT_THEME"] = "dark"
        darkApp.launchEnvironment["SHIRAYUKI_SCREENSHOT_LANGUAGE"] = "zh-Hans"
        darkApp.launch()

        waitUntil(element(darkApp, id: "agentConversationPanel"), predicate: "exists == true", timeout: 12)
        waitUntil(element(darkApp, id: "agentTypingIndicator"), predicate: "exists == true", timeout: 8)
        waitUntil(darkApp.staticTexts["画风好柔和！今晚就看这部"], predicate: "exists == true", timeout: 8)
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        attachScreenshot(darkApp, name: "agent-chat-dark.png")
        darkApp.terminate()

        // 3. Dynamic Type accessibility2 verification (no clipping or truncation)
        let a11yApp = XCUIApplication()
        a11yApp.launchArguments = [
            "--screenshot-mock",
            "--ui-test-agent-showcase",
            "--ui-test-dynamic-type-accessibility2"
        ]
        a11yApp.launchEnvironment["SHIRAYUKI_SCREENSHOT_MOCK"] = "1"
        a11yApp.launchEnvironment["SHIRAYUKI_SCREENSHOT_THEME"] = "light"
        a11yApp.launchEnvironment["SHIRAYUKI_SCREENSHOT_LANGUAGE"] = "zh-Hans"
        a11yApp.launch()

        waitUntil(element(a11yApp, id: "agentConversationPanel"), predicate: "exists == true", timeout: 12)
        let a11yHeader = element(a11yApp, id: "appTabHeader.chat")
        waitUntil(a11yHeader, predicate: "exists == true", timeout: 8)
        XCTAssertTrue(a11yHeader.staticTexts["Yuki"].waitForExistence(timeout: 5))

        let a11yUserText = a11yApp.staticTexts["画风好柔和！今晚就看这部"]
        waitUntil(a11yUserText, predicate: "exists == true", timeout: 8)
        let a11yUserFrame = waitForValidFrame(a11yUserText, timeout: 6)
        let a11yAppFrame = waitForValidFrame(a11yApp, timeout: 6)

        XCTAssertGreaterThanOrEqual(a11yUserFrame.minX, a11yAppFrame.minX)
        XCTAssertLessThanOrEqual(a11yUserFrame.maxX, a11yAppFrame.maxX)
        XCTAssertGreaterThan(
            a11yUserFrame.height,
            lightUserFrame.height * 1.25,
            "User bubble text should scale vertically under accessibility2 Dynamic Type"
        )

        let a11yInput = a11yApp.descendants(matching: .any).matching(identifier: "agentInput").firstMatch
        let a11yInputFrame = waitForValidFrame(a11yInput, timeout: 6)
        XCTAssertGreaterThanOrEqual(a11yInputFrame.minX, a11yAppFrame.minX)
        XCTAssertLessThanOrEqual(a11yInputFrame.maxX, a11yAppFrame.maxX)
        XCTAssertGreaterThanOrEqual(a11yInputFrame.height, lightInputFrame.height)

        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        attachScreenshot(a11yApp, name: "agent-chat-accessibility2.png")
    }

    @MainActor
    func testAgentSettingsUseUnifiedDeepSeekProviderForm() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-uitest-unauthenticated",
            "--ui-test-agent-configured-key"
        ]
        app.launch()

        let settingsButton = app.buttons["settingsButton"]
        waitUntil(settingsButton, predicate: "exists == true", timeout: 12)
        XCTAssertFalse(app.buttons["agentFloatingButton"].exists)
        safeTap(settingsButton, in: app, timeout: 12)
        let agentLink = app.buttons["agentSettingsLink"]
        safeTap(agentLink, in: app, timeout: 8)

        let model = app.textFields["agentModelField"]
        let endpoint = app.textFields["agentBaseURLField"]
        XCTAssertTrue(model.waitForExistence(timeout: 6))
        XCTAssertEqual(model.value as? String, "deepseek-chat")
        XCTAssertEqual(
            endpoint.value as? String,
            "https://api.deepseek.com"
        )
        let apiKey = app.secureTextFields["agentAPIKeyField"]
        XCTAssertTrue(apiKey.waitForExistence(timeout: 6))
        XCTAssertTrue((apiKey.value as? String)?.contains("•") == true)
        XCTAssertTrue(
            app.buttons.matching(identifier: "agentProviderFormatPicker").firstMatch.exists
        )
        XCTAssertTrue(
            app.buttons.matching(identifier: "agentExecutionModePicker").firstMatch.exists
        )
        XCTAssertTrue(app.switches["agentRiskAuthorizationToggle"].exists)
        XCTAssertEqual(app.switches["agentRiskAuthorizationToggle"].value as? String, "1")
        attachScreenshot(app, name: "Agent sessions and risk authorization")
        let toolCallLimit = app.steppers["agentToolCallLimitStepper"]
        scrollSettingsFormUntilOnScreen(toolCallLimit, in: app)
        XCTAssertTrue(toolCallLimit.waitForExistence(timeout: 6))
        XCTAssertTrue((toolCallLimit.value as? String)?.contains("10") == true)
        let autoCompactToggle = app.switches["agentAutoCompactToggle"]
        scrollSettingsFormUntilOnScreen(autoCompactToggle, in: app)
        XCTAssertTrue(autoCompactToggle.waitForExistence(timeout: 6))
        let thresholdPicker = app.buttons.matching(identifier: "agentAutoCompactThresholdPicker").firstMatch
        scrollSettingsFormUntilOnScreen(thresholdPicker, in: app)
        XCTAssertTrue(thresholdPicker.waitForExistence(timeout: 6))

        let apply = app.buttons.matching(identifier: "agentSettingsApplyButton").firstMatch
        scrollSettingsFormUntilOnScreen(apply, in: app)
        XCTAssertTrue(apply.waitForExistence(timeout: 6))
        let clearToken = app.buttons.matching(identifier: "agentSettingsClearButton").firstMatch
        scrollSettingsFormUntilOnScreen(clearToken, in: app)
        XCTAssertTrue(clearToken.waitForExistence(timeout: 6))
        safeTap(apply, in: app, timeout: 8)
        let resultAlert = app.alerts.firstMatch
        XCTAssertTrue(resultAlert.waitForExistence(timeout: 6))
        attachScreenshot(app, name: "Agent settings applied result")
        safeTap(
            app.buttons.matching(identifier: "agentSettingsNoticeDismissButton").firstMatch,
            in: app,
            timeout: 8
        )

        scrollSettingsFormUntilOnScreen(clearToken, in: app)
        XCTAssertTrue(clearToken.waitForExistence(timeout: 6))
        safeTap(clearToken, in: app, timeout: 8)
        let confirmClear = app.buttons.matching(identifier: "agentSettingsConfirm-clearToken").firstMatch
        XCTAssertTrue(confirmClear.waitForExistence(timeout: 6))
        safeTap(confirmClear, in: app, timeout: 8)
        let clearedNotice = app.buttons.matching(
            identifier: "agentSettingsNoticeDismissButton"
        ).firstMatch
        XCTAssertTrue(clearedNotice.waitForExistence(timeout: 6))
        safeTap(clearedNotice, in: app, timeout: 8)

        let reset = app.buttons.matching(identifier: "agentSettingsResetButton").firstMatch
        scrollSettingsFormUntilOnScreen(reset, in: app)
        XCTAssertTrue(reset.waitForExistence(timeout: 6))
        safeTap(reset, in: app, timeout: 8)
        let confirmReset = app.buttons.matching(identifier: "agentSettingsConfirm-reset").firstMatch
        XCTAssertTrue(confirmReset.waitForExistence(timeout: 6))
        safeTap(confirmReset, in: app, timeout: 8)
        XCTAssertTrue(
            app.buttons.matching(identifier: "agentSettingsNoticeDismissButton")
                .firstMatch.waitForExistence(timeout: 6)
        )
        attachScreenshot(app, name: "Unified Agent provider settings")
    }

    @MainActor
    func testAgentSessionDeletionRequiresConfirmationAndShowsNotice() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-uitest-unauthenticated"]
        app.launch()

        let settingsButton = app.buttons["settingsButton"]
        waitUntil(settingsButton, predicate: "exists == true", timeout: 12)
        XCTAssertFalse(app.buttons["agentFloatingButton"].exists)
        safeTap(settingsButton, in: app, timeout: 12)
        let agentLink = app.buttons["agentSettingsLink"]
        safeTap(agentLink, in: app, timeout: 8)

        let deleteSessions = app.buttons["agentSettingsDeleteAllSessionsButton"]
        safeTap(deleteSessions, in: app, timeout: 8)
        let confirm = app.buttons.matching(
            identifier: "agentSettingsConfirm-deleteSessions"
        ).firstMatch
        safeTap(confirm, in: app, timeout: 10)
        waitUntil(
            app.buttons["agentSettingsNoticeDismissButton"],
            predicate: "exists == true",
            timeout: 8
        )
    }

    @MainActor
    func testOfflineCleanupRequiresConfirmationAndShowsNotice() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-uitest-unauthenticated"]
        app.launch()

        let settingsButton = app.buttons["settingsButton"]
        safeTap(settingsButton, in: app, timeout: 12)
        let storage = app.buttons["storageSettingsLink"]
        scrollSettingsFormUntilOnScreen(storage, in: app)
        safeTap(storage, in: app, timeout: 8)

        let clearOffline = app.buttons["storageSettingsClearOfflineButton"]
        safeTap(clearOffline, in: app, timeout: 8)
        let confirm = app.buttons.matching(
            identifier: "storageSettingsConfirm-clearOffline"
        ).firstMatch
        safeTap(confirm, in: app, timeout: 10)
        waitUntil(
            app.buttons["storageSettingsNoticeDismissButton"],
            predicate: "exists == true",
            timeout: 8
        )
    }

    @MainActor
    func testSettingsSuppressesAgentButton() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-test-agent-surfaces"]
        app.launch()

        let agentButton = app.buttons["agentFloatingButton"]
        waitUntil(agentButton, predicate: "exists == true", timeout: 10)

        let settingsButton = app.buttons["settingsFixtureButton"]
        safeTap(settingsButton, in: app, timeout: 8)
        waitUntil(element(app, id: "settingsSheet"), predicate: "exists == true", timeout: 6)
        waitUntil(agentButton, predicate: "exists == false", timeout: 6)

        let doneButton = app.buttons.matching(identifier: "settingsDoneButton").firstMatch
        safeTap(doneButton, in: app, timeout: 8)
        waitUntil(element(app, id: "settingsSheet"), predicate: "exists == false", timeout: 6)
        waitUntil(agentButton, predicate: "exists == true", timeout: 6)
    }

    @MainActor
    func testContentFilterAndAppearanceSettings() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-uitest-unauthenticated"]
        app.launch()

        let settingsButton = app.buttons["settingsButton"]
        safeTap(settingsButton, in: app, timeout: 12)
        let contentFilter = app.buttons["contentFilterSettingsLink"]
        safeTap(contentFilter, in: app, timeout: 8)

        safeTap(app.buttons["addBlockedWordButton"], in: app, timeout: 8)
        let editor = app.alerts.textFields.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 6))
        editor.typeText("v005-ui-filter")
        safeTap(
            app.buttons.matching(identifier: "saveBlockedWordButton").firstMatch,
            in: app,
            timeout: 8
        )
        let blockedWords = app.buttons["viewBlockedWordsButton"]
        safeTap(blockedWords, in: app, timeout: 8)
        XCTAssertTrue(app.staticTexts["v005-ui-filter"].waitForExistence(timeout: 6))

        safeTap(app.navigationBars.buttons.element(boundBy: 0), in: app, timeout: 8)
        safeTap(app.navigationBars.buttons.element(boundBy: 0), in: app, timeout: 8)
        let appearance = app.buttons["appearanceSettingsLink"]
        safeTap(appearance, in: app, timeout: 8)
        let opacity = app.sliders["agentButtonOpacitySlider"]
        XCTAssertTrue(opacity.waitForExistence(timeout: 6))
        opacity.adjust(toNormalizedSliderPosition: 0)
    }

    @MainActor
    func testComicActionsAreEqualWidthAcrossScreen() throws {
        let app = XCUIApplication()
        app.launchArguments.append("--ui-test-agent-surfaces")
        app.launch()

        safeTap(app.buttons["comicActionsButton"], in: app, timeout: 10)
        XCTAssertTrue(app.otherElements["comicActionsFixture"].waitForExistence(timeout: 6))
        let buttons = [
            app.buttons.matching(identifier: "comicLikeActionButton").firstMatch,
            app.buttons.matching(identifier: "comicFavoriteActionButton").firstMatch,
            app.buttons.matching(identifier: "comicDownloadActionButton").firstMatch,
            app.buttons.matching(identifier: "comicReadActionButton").firstMatch
        ]
        XCTAssertTrue(buttons.allSatisfy(\.exists))
        let widths = buttons.map(\.frame.width)
        XCTAssertLessThan((widths.max() ?? 0) - (widths.min() ?? 0), 1)
        let leftMargin = buttons.first?.frame.minX ?? 0
        let rightMargin = app.frame.maxX - (buttons.last?.frame.maxX ?? 0)
        XCTAssertEqual(leftMargin, rightMargin, accuracy: 1)
        attachScreenshot(app, name: "Equal-width comic action buttons")
    }

    @MainActor
    func testDebugAgentSurfaceFixturePresentsOneSurfaceAtATime() throws {
        let app = XCUIApplication()
        app.launchArguments.append("--ui-test-agent-surfaces")
        app.launch()

        waitUntil(app.buttons["agentFloatingButton"], predicate: "exists == true", timeout: 10)
        for (buttonID, sheetID) in [
            ("searchFiltersButton", "searchFiltersSheet"),
            ("downloadOptionsButton", "downloadOptionsSheet"),
            ("offlineDownloadButton", "offlineDownloadSheet")
        ] {
            let trigger = app.buttons[buttonID]
            safeTap(trigger, in: app, timeout: 8)
            let sheet = app.otherElements[sheetID]
            waitUntil(sheet, predicate: "exists == true", timeout: 6)
            XCTAssertEqual(app.buttons.matching(identifier: "agentFloatingButton").count, 1)
            dismiss(sheet)
            waitUntil(trigger, predicate: "exists == true", timeout: 6)
        }

        safeTap(app.buttons["readerFixtureButton"], in: app, timeout: 8)
        waitUntil(app.otherElements["readerSurface"], predicate: "exists == true", timeout: 6)
        XCTAssertEqual(app.buttons.matching(identifier: "agentFloatingButton").count, 1)

        let chapterButton = app.buttons["readerChapterButton"]
        safeTap(chapterButton, in: app, timeout: 8)
        let chapterSheet = app.otherElements["readerChapterSheet"]
        waitUntil(chapterSheet, predicate: "exists == true", timeout: 6)
        XCTAssertEqual(app.buttons.matching(identifier: "agentFloatingButton").count, 1)
        dismiss(chapterSheet)

        let readerSettingsButton = app.buttons["readerSettingsButton"]
        safeTap(readerSettingsButton, in: app, timeout: 8)
        waitUntil(app.otherElements["readerSettingsSheet"], predicate: "exists == true", timeout: 6)
        XCTAssertEqual(app.buttons.matching(identifier: "agentFloatingButton").count, 1)
    }

    @MainActor
    func testFloatingAgentAllowlistDragPersistenceAndReaderAvoidance() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-uitest-mock-session",
            "-uitest-reset-agent-position"
        ]
        app.launch()

        // 1. 首页-推荐 (full-screen immersive): floating orb must be hidden.
        waitUntil(element(app, id: "feedPage.mock-comic-1"), predicate: "exists == true", timeout: 15)
        XCTAssertFalse(app.buttons["agentFloatingButton"].exists)

        // 2. 首页-最新 (grid): floating orb visible (single instance) and draggable.
        tapModeChip(app, chipID: "homeModeChip.latest")
        assertSectionTitle(app, expectedText: "最新", expectedModeRawValue: "latest")
        let agentButton = app.buttons["agentFloatingButton"]
        let (initialFrame, initialAppFrame) = waitForStableFrame(agentButton, in: app, timeout: 12)
        XCTAssertEqual(app.buttons.matching(identifier: "agentFloatingButton").count, 1)

        let initialMidX = initialFrame.midX
        let start = app.coordinate(withNormalizedOffset: .zero).withOffset(
            CGVector(dx: initialFrame.midX - initialAppFrame.minX, dy: initialFrame.midY - initialAppFrame.minY)
        )
        let dragTarget = app.coordinate(withNormalizedOffset: CGVector(dx: 0.16, dy: 0.55))
        start.press(forDuration: 0.15, thenDragTo: dragTarget)
        let (draggedFrame, _) = waitForStableFrame(agentButton, in: app, timeout: 8)
        let draggedMidX = draggedFrame.midX
        XCTAssertGreaterThan(abs(draggedMidX - initialMidX), 80, "Floating button should drag across screen")

        // 3. 首页-分类: floating orb stays visible at dragged position.
        tapModeChip(app, chipID: "homeModeChip.categories")
        waitUntil(element(app, id: "homeCategoriesTitle"), predicate: "exists == true", timeout: 10)
        waitUntil(agentButton, predicate: "exists == true", timeout: 8)
        XCTAssertEqual(app.buttons.matching(identifier: "agentFloatingButton").count, 1)
        XCTAssertEqual(agentButton.frame.midX, draggedMidX, accuracy: 16)

        // 4. 漫画详情: floating orb visible and unique.
        tapModeChip(app, chipID: "homeModeChip.latest")
        let comicCard = element(app, id: "comicGridCard.mock-comic-2")
        safeTap(comicCard, in: app, timeout: 8)
        waitUntil(element(app, id: "comicDetailHeader"), predicate: "exists == true", timeout: 8)
        waitUntil(agentButton, predicate: "exists == true", timeout: 6)
        XCTAssertEqual(app.buttons.matching(identifier: "agentFloatingButton").count, 1)
        let backButton = app.navigationBars.buttons.element(boundBy: 0)
        if backButton.waitForExistence(timeout: 4) && isElementOnScreen(backButton, in: app) {
            safeTap(backButton, in: app, timeout: 5)
        }

        // 5. 对话 & 我的 tabs: floating orb explicitly suppressed.
        selectRootTab(app, index: 1, fallbackID: "glassTabBar.chat")
        waitUntil(element(app, id: "agentConversationPanel"), predicate: "exists == true", timeout: 8)
        waitUntil(agentButton, predicate: "exists == false", timeout: 6)

        selectRootTab(app, index: 2, fallbackID: "glassTabBar.profile")
        waitUntil(element(app, id: "profileHeaderCard"), predicate: "exists == true", timeout: 8)
        waitUntil(agentButton, predicate: "exists == false", timeout: 6)

        // 6. Relaunch without resetting position: verify dragged position persisted.
        app.terminate()
        let relaunched = XCUIApplication()
        relaunched.launchArguments = ["-uitest-mock-session"]
        relaunched.launch()
        waitUntil(element(relaunched, id: "feedPage.mock-comic-1"), predicate: "exists == true", timeout: 15)
        XCTAssertFalse(relaunched.buttons["agentFloatingButton"].exists)

        tapModeChip(relaunched, chipID: "homeModeChip.latest")
        let persistedButton = relaunched.buttons["agentFloatingButton"]
        waitUntil(persistedButton, predicate: "exists == true", timeout: 10)
        XCTAssertEqual(persistedButton.frame.midX, draggedMidX, accuracy: 16)

        // 7. Return to 首页-推荐 (suppressed again) then open 阅读器 (visible, count == 1, avoids controls).
        tapModeChip(relaunched, chipID: "homeModeChip.recommended")
        waitUntil(element(relaunched, id: "feedPage.mock-comic-1"), predicate: "exists == true", timeout: 15)
        waitUntil(persistedButton, predicate: "exists == false", timeout: 8)

        let readButton = relaunched.buttons.matching(identifier: "feedPrimaryReadButton").firstMatch
        safeTap(readButton, in: relaunched, timeout: 12)
        waitUntil(element(relaunched, id: "readerSurface"), predicate: "exists == true", timeout: 10)
        waitUntil(persistedButton, predicate: "exists == true", timeout: 10)
        XCTAssertEqual(relaunched.buttons.matching(identifier: "agentFloatingButton").count, 1)
        XCTAssertGreaterThanOrEqual(persistedButton.frame.minY, relaunched.frame.minY + 60)
        XCTAssertLessThanOrEqual(persistedButton.frame.maxY, relaunched.frame.maxY - 180)
    }

    @MainActor
    func testHomeRecommendedLayoutFullBleedNoOverlapNoBleedPortraitAndLandscape() throws {
        addTeardownBlock {
            MainActor.assumeIsolated {
                XCUIDevice.shared.orientation = .portrait
            }
        }

        // 1. Verify preview loading pill ("正在加载预览...") sits cleanly below mode chips.
        XCUIDevice.shared.orientation = .portrait
        let loadingApp = XCUIApplication()
        loadingApp.launchArguments = ["--ui-test-home-layout", "--ui-test-preview-loading"]
        loadingApp.launch()

        let loadingBadge = element(loadingApp, id: "feedPreviewLoadingBadge")
        let loadingModeSelector = element(loadingApp, id: "homeModeSelector")
        XCTAssertTrue(loadingBadge.waitForExistence(timeout: 5))
        XCTAssertTrue(loadingModeSelector.waitForExistence(timeout: 3))
        XCTAssertGreaterThanOrEqual(
            loadingBadge.frame.minY,
            loadingModeSelector.frame.maxY + 2,
            "Loading preview badge overlapped home mode selector in portrait"
        )
        attachScreenshot(loadingApp, name: "Home Recommended Loading Badge Portrait")

        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(waitForLandscapeStability(loadingApp))
        let landscapeLoadingBadge = element(loadingApp, id: "feedPreviewLoadingBadge")
        let landscapeModeSelector = element(loadingApp, id: "homeModeSelector")
        XCTAssertTrue(landscapeLoadingBadge.waitForExistence(timeout: 3))
        XCTAssertGreaterThanOrEqual(
            landscapeLoadingBadge.frame.minY,
            landscapeModeSelector.frame.maxY + 2,
            "Loading preview badge overlapped home mode selector in landscape"
        )
        attachScreenshot(loadingApp, name: "Home Recommended Loading Badge Landscape")
        loadingApp.terminate()

        // 2. Verify full-bleed cover/preview, zero next-page bleed, and zero UI overlap.
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--ui-test-home-layout"]
        app.launch()

        assertRecommendedPageFitsFullScreenWithoutBleedOrOverlap(
            app: app,
            activeComicID: "fixture-comic-1",
            neighborComicIDs: ["fixture-comic-2"],
            label: "Portrait Page 1"
        )
        attachScreenshot(app, name: "Home Recommended Full-Bleed Portrait Page 1")

        // Swipe up cleanly across the paging threshold and wait for page 2 to settle.
        advanceRecommendedFeedToPage("fixture-comic-2", in: app)
        assertRecommendedPageFitsFullScreenWithoutBleedOrOverlap(
            app: app,
            activeComicID: "fixture-comic-2",
            neighborComicIDs: ["fixture-comic-1", "fixture-comic-3"],
            label: "Portrait Page 2"
        )
        attachScreenshot(app, name: "Home Recommended Full-Bleed Portrait Page 2")

        // Rotate to landscape and assert adaptive bottom chrome + full-bleed geometry.
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(waitForLandscapeStability(app))
        assertRecommendedPageFitsFullScreenWithoutBleedOrOverlap(
            app: app,
            activeComicID: "fixture-comic-2",
            neighborComicIDs: ["fixture-comic-1", "fixture-comic-3"],
            label: "Landscape Page 2"
        )
        attachScreenshot(app, name: "Home Recommended Full-Bleed Landscape")
    }

    @MainActor
    func testHomeModesHeaderAndGridRowAlignmentPortraitAndLandscape() throws {
        addTeardownBlock {
            MainActor.assumeIsolated {
                XCUIDevice.shared.orientation = .portrait
            }
        }

        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--ui-test-home-layout"]
        app.launch()

        let recommendedHeader = element(app, id: "homeHeaderBlock")
        XCTAssertTrue(recommendedHeader.waitForExistence(timeout: 5))
        let baselineHeaderFrame = recommendedHeader.frame

        // Switch to 最新 and verify identical header placement + equal-height 2-column row 0.
        tapModeChip(app, chipID: "homeModeChip.latest")
        let latestTitle = element(app, id: "homeGridSectionTitle")
        XCTAssertTrue(latestTitle.waitForExistence(timeout: 4))
        assertHeaderAligned(app, baseline: baselineHeaderFrame, modeName: "最新")
        assertComicGridRowAligned(
            app,
            cardIDs: ["fixture-comic-1", "fixture-comic-2"],
            modeName: "最新 Portrait"
        )
        attachScreenshot(app, name: "Home Latest Grid Portrait")

        // Switch to 日榜 (0-tag vs 3-tag cards) and verify identical row alignment.
        tapModeChip(app, chipID: "homeModeChip.daily")
        assertSectionTitle(app, expectedText: "日榜", expectedModeRawValue: "daily")
        assertHeaderAligned(app, baseline: baselineHeaderFrame, modeName: "日榜")
        assertComicGridRowAligned(
            app,
            cardIDs: ["fixture-comic-1", "fixture-comic-2"],
            modeName: "日榜 Portrait"
        )
        attachScreenshot(app, name: "Home Daily Rank Grid Portrait")

        // Switch to 分类 and verify header alignment + equal-height category tiles.
        tapModeChip(app, chipID: "homeModeChip.categories")
        let cat1 = element(app, id: "categoryGridCard.cat-1")
        let cat2 = element(app, id: "categoryGridCard.cat-2")
        let cat3 = element(app, id: "categoryGridCard.cat-3")
        XCTAssertTrue(cat1.waitForExistence(timeout: 4))
        XCTAssertTrue(cat2.waitForExistence(timeout: 3))
        XCTAssertTrue(cat3.waitForExistence(timeout: 3))
        assertHeaderAligned(app, baseline: baselineHeaderFrame, modeName: "分类")
        XCTAssertEqual(cat1.frame.minY, cat2.frame.minY, accuracy: 2.0)
        XCTAssertEqual(cat1.frame.minY, cat3.frame.minY, accuracy: 2.0)
        XCTAssertEqual(cat1.frame.height, cat2.frame.height, accuracy: 2.0)
        XCTAssertEqual(cat1.frame.height, cat3.frame.height, accuracy: 2.0)
        attachScreenshot(app, name: "Home Categories Grid Portrait")

        // Return to 最新, rotate to landscape, and verify multi-column alignment without distortion.
        tapModeChip(app, chipID: "homeModeChip.latest")
        assertSectionTitle(app, expectedText: "最新", expectedModeRawValue: "latest")
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(waitForLandscapeStability(app))
        assertComicGridRowAligned(
            app,
            cardIDs: ["fixture-comic-1", "fixture-comic-2", "fixture-comic-3"],
            modeName: "最新 Landscape"
        )
        attachScreenshot(app, name: "Home Latest Grid Landscape")
    }

    @MainActor
    func testTransparentHeaderIconsCenteredProfileAndFlatSettings() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--ui-test-home-layout"]
        app.launch()

        let header = element(app, id: "homeHeaderBlock")
        XCTAssertTrue(header.waitForExistence(timeout: 5))
        attachScreenshot(app, name: "After - Home Recommended")

        tapModeChip(app, chipID: "homeModeChip.latest")
        assertSectionTitle(app, expectedText: "最新", expectedModeRawValue: "latest")
        attachScreenshot(app, name: "After - Home Latest")

        selectRootTab(app, index: 1, fallbackID: "glassTabBar.chat")
        let chatPanel = element(app, id: "agentConversationPanel")
        waitUntil(chatPanel, predicate: "exists == true", timeout: 4)
        attachScreenshot(app, name: "After - Chat Tab")

        selectRootTab(app, index: 2, fallbackID: "glassTabBar.profile")
        let card = element(app, id: "profileHeaderCard")
        let stack = element(app, id: "profileIdentityStack")
        let avatar = element(app, id: "profileHeaderAvatar")
        let name = element(app, id: "profileHeaderName")
        waitUntil(card, predicate: "exists == true", timeout: 4)
        waitUntil(stack, predicate: "exists == true", timeout: 3)
        waitUntil(avatar, predicate: "exists == true", timeout: 3)
        waitUntil(name, predicate: "exists == true", timeout: 3)

        XCTAssertEqual(avatar.frame.midX, card.frame.midX, accuracy: 2.5, "Profile avatar not horizontally centered")
        XCTAssertEqual(name.frame.midX, card.frame.midX, accuracy: 2.5, "Profile name not horizontally centered")
        XCTAssertEqual(stack.frame.midX, card.frame.midX, accuracy: 2.5, "Profile identity stack not horizontally centered")
        XCTAssertEqual(stack.frame.midY, card.frame.midY, accuracy: 3.5, "Profile identity stack not vertically centered")
        attachScreenshot(app, name: "After - Profile Centered")

        let settingsButton = app.buttons.matching(identifier: "profileSettingsButton").firstMatch
        safeTap(settingsButton, in: app, timeout: 12)

        waitUntil(element(app, id: "settingsSheet"), predicate: "exists == true", timeout: 8)
        waitUntil(app.buttons["memorySettingsLink"], predicate: "exists == true", timeout: 6)
        waitUntil(app.buttons["feedPreviewSettingsLink"], predicate: "exists == true", timeout: 6)
        waitUntil(app.buttons["agentSettingsLink"], predicate: "exists == true", timeout: 6)
        XCTAssertFalse(
            app.staticTexts["推荐与记忆"].exists || app.staticTexts["Recommendations & Memory"].exists,
            "Settings should not have a separate 推荐与记忆 section header"
        )
        attachScreenshot(app, name: "After - Settings Flat List")
    }

    @MainActor
    func testReaderSingleImagePinchZoomFollowsAnchorWithoutScalingSiblings() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--ui-test-agent-surfaces"]
        app.launch()

        let readerButton = app.buttons["readerFixtureButton"]
        safeTap(readerButton, in: app, timeout: 10)
        XCTAssertTrue(app.otherElements["readerSurface"].waitForExistence(timeout: 8))

        let page0 = element(app, id: "readerZoomPage.0")
        let page1 = element(app, id: "readerZoomPage.1")
        XCTAssertTrue(page0.waitForExistence(timeout: 4))
        XCTAssertTrue(page1.waitForExistence(timeout: 4))
        XCTAssertEqual(page1.value as? String, "scale:1.00,dx:0.0,dy:0.0")

        // Double-tap near top-left corner and verify only page 0 zooms toward tap anchor.
        let topLeftTap = page0.coordinate(withNormalizedOffset: CGVector(dx: 0.22, dy: 0.24))
        topLeftTap.doubleTap()

        let zoomedPredicate = NSPredicate(format: "value BEGINSWITH 'scale:2.'")
        let zoomedExp = XCTNSPredicateExpectation(predicate: zoomedPredicate, object: page0)
        XCTAssertEqual(XCTWaiter().wait(for: [zoomedExp], timeout: 3), .completed)

        let metricsAfterTap = parseZoomMetrics(page0.value as? String)
        XCTAssertGreaterThan(metricsAfterTap.scale, 2.0)
        XCTAssertGreaterThan(metricsAfterTap.dx, 20.0)
        XCTAssertGreaterThan(metricsAfterTap.dy, 20.0)
        XCTAssertEqual(
            page1.value as? String,
            "scale:1.00,dx:0.0,dy:0.0",
            "Sibling comic image must remain unscaled when page 0 is zoomed"
        )
        attachScreenshot(app, name: "After - Reader Single Image Zoom")

        // Double-tap again to reset, then perform a two-finger pinch gesture on page 0.
        topLeftTap.doubleTap()
        let resetPredicate = NSPredicate(format: "value == 'scale:1.00,dx:0.0,dy:0.0'")
        let resetExp = XCTNSPredicateExpectation(predicate: resetPredicate, object: page0)
        XCTAssertEqual(XCTWaiter().wait(for: [resetExp], timeout: 3), .completed)

        page0.pinch(withScale: 1.9, velocity: 1.1)
        let pinchMetrics = parseZoomMetrics(page0.value as? String)
        XCTAssertGreaterThan(pinchMetrics.scale, 1.3)
        XCTAssertEqual(page1.value as? String, "scale:1.00,dx:0.0,dy:0.0")
    }

    @MainActor
    private func element(_ app: XCUIApplication, id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    @MainActor
    private func waitForLandscapeStability(_ app: XCUIApplication) -> Bool {
        let deadline = Date().addingTimeInterval(3.0)
        while Date() < deadline {
            if app.frame.width > app.frame.height {
                RunLoop.current.run(until: Date().addingTimeInterval(0.35))
                return true
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return app.frame.width > app.frame.height
    }

    @MainActor
    private func coversViewport(_ frame: CGRect, screen: CGRect) -> Bool {
        frame.minX <= screen.minX + 2.5
            && frame.maxX >= screen.maxX - 2.5
            && frame.minY <= screen.minY + 2.5
            && frame.maxY >= screen.maxY - 2.5
    }

    @MainActor
    private func pollFrame(
        _ target: XCUIElement,
        in app: XCUIApplication,
        timeout: TimeInterval,
        consecutiveMatchesRequired: Int = 2,
        condition: (CGRect, CGRect, CGRect?) -> Bool
    ) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        var previousFrame: CGRect?
        var consecutiveCount = 0

        while Date() < deadline {
            if let liveScreen = Self.snapshotFrame(app),
               let frame = Self.snapshotFrame(target),
               condition(frame, liveScreen, previousFrame) {
                consecutiveCount += 1
                if consecutiveCount >= consecutiveMatchesRequired {
                    return true
                }
                previousFrame = frame
            } else {
                consecutiveCount = 0
                previousFrame = nil
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return false
    }

    @MainActor
    private func advanceRecommendedFeedToPage(_ comicID: String, in app: XCUIApplication) {
        let scroll = element(app, id: "recommendedFeedScroll")
        XCTAssertTrue(scroll.waitForExistence(timeout: 3), "Recommended feed scroll missing before swipe")
        let targetPage = element(app, id: "feedPage.\(comicID)")

        for _ in 0..<2 {
            let appFrame = waitForValidFrame(app, timeout: 4)
            let dragX = appFrame.width * 0.35
            let start = app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: dragX, dy: appFrame.height * 0.64))
            let end = app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: dragX, dy: appFrame.height * 0.06))
            start.press(forDuration: 0.05, thenDragTo: end)

            let settled = pollFrame(targetPage, in: app, timeout: 2.5, consecutiveMatchesRequired: 2) { frame, liveAppFrame, prev in
                let inViewport = abs(frame.minY - liveAppFrame.minY) <= 2.5
                    && abs(frame.maxY - liveAppFrame.maxY) <= 2.5
                guard inViewport else { return false }
                guard let prev else { return true }
                return abs(prev.minY - frame.minY) <= 1.0
            }
            if settled {
                return
            }
        }
    }

    @MainActor
    private func assertRecommendedPageFitsFullScreenWithoutBleedOrOverlap(
        app: XCUIApplication,
        activeComicID: String,
        neighborComicIDs: [String],
        label: String
    ) {
        let feedScroll = element(app, id: "recommendedFeedScroll")
        XCTAssertTrue(feedScroll.waitForExistence(timeout: 4), "\(label): feed scroll missing")

        let activePage = element(app, id: "feedPage.\(activeComicID)")
        XCTAssertTrue(activePage.waitForExistence(timeout: 4), "\(label): active page missing")
        _ = pollFrame(activePage, in: app, timeout: 4.0, consecutiveMatchesRequired: 2) { frame, liveScreen, prev in
            let matchesViewport = abs(frame.minY - liveScreen.minY) <= 2.5
                && abs(frame.maxY - liveScreen.maxY) <= 2.5
                && coversViewport(frame, screen: liveScreen)
            guard matchesViewport else { return false }
            guard let prev else { return true }
            return abs(prev.minY - frame.minY) <= 1.0 && abs(prev.width - frame.width) <= 1.0
        }

        let screen = app.frame
        let scrollFrame = feedScroll.frame
        XCTAssertEqual(scrollFrame.minX, screen.minX, accuracy: 2.5, "\(label): feed scroll minX gap")
        XCTAssertEqual(scrollFrame.minY, screen.minY, accuracy: 2.5, "\(label): feed scroll minY gap")
        XCTAssertEqual(scrollFrame.width, screen.width, accuracy: 2.5, "\(label): feed scroll width not full screen")
        XCTAssertEqual(scrollFrame.height, screen.height, accuracy: 2.5, "\(label): feed scroll height not full screen")

        let pageFrame = activePage.frame
        XCTAssertLessThanOrEqual(pageFrame.minX, screen.minX + 2.5, "\(label): page leading edge inset")
        XCTAssertGreaterThanOrEqual(pageFrame.maxX, screen.maxX - 2.5, "\(label): page trailing edge inset")
        XCTAssertLessThanOrEqual(pageFrame.minY, screen.minY + 2.5, "\(label): page top gap")
        XCTAssertGreaterThanOrEqual(pageFrame.maxY, screen.maxY - 2.5, "\(label): page bottom gap")

        let previewMedia = element(app, id: "feedPreviewMedia")
        XCTAssertTrue(previewMedia.waitForExistence(timeout: 4), "\(label): preview media missing")
        _ = pollFrame(previewMedia, in: app, timeout: 2.0, consecutiveMatchesRequired: 1) { frame, liveScreen, _ in
            coversViewport(frame, screen: liveScreen)
        }
        let previewFrame = previewMedia.frame
        XCTAssertLessThanOrEqual(previewFrame.minX, screen.minX + 2.5, "\(label): preview leading edge inset")
        XCTAssertGreaterThanOrEqual(previewFrame.maxX, screen.maxX - 2.5, "\(label): preview trailing edge inset")
        XCTAssertLessThanOrEqual(previewFrame.minY, screen.minY + 2.5, "\(label): preview top gap")
        XCTAssertGreaterThanOrEqual(previewFrame.maxY, screen.maxY - 2.5, "\(label): preview bottom gap")

        for neighborID in neighborComicIDs {
            let neighbor = element(app, id: "feedPage.\(neighborID)")
            if neighbor.exists && neighbor.frame.height > 1 {
                let intersectsScreen = neighbor.frame.maxY > screen.minY + 2 && neighbor.frame.minY < screen.maxY - 2
                XCTAssertFalse(
                    intersectsScreen,
                    "\(label): neighbor \(neighborID) bled into screen (\(neighbor.frame) vs \(screen))"
                )
            }
        }

        let header = element(app, id: "homeHeaderBlock")
        let modeSelector = element(app, id: "homeModeSelector")
        let counterBadge = element(app, id: "feedPreviewCounterBadge")
        let bottomChrome = element(app, id: "feedBottomChrome")
        XCTAssertTrue(header.waitForExistence(timeout: 3))
        XCTAssertTrue(modeSelector.waitForExistence(timeout: 3))
        XCTAssertTrue(counterBadge.waitForExistence(timeout: 3))
        XCTAssertTrue(bottomChrome.waitForExistence(timeout: 3))

        XCTAssertGreaterThanOrEqual(
            counterBadge.frame.minY,
            modeSelector.frame.maxY + 2,
            "\(label): preview counter badge overlaps mode selector"
        )
        XCTAssertGreaterThan(
            bottomChrome.frame.minY,
            header.frame.maxY + 4,
            "\(label): bottom chrome overlaps top header"
        )
    }

    private nonisolated static func snapshotFrame(_ element: XCUIElement) -> CGRect? {
        MainActor.assumeIsolated {
            guard element.exists, let snapshot = try? element.snapshot() else { return nil }
            let frame = snapshot.frame
            guard !frame.isNull,
                  !frame.isEmpty,
                  frame.origin.x.isFinite,
                  frame.origin.y.isFinite,
                  frame.width > 1,
                  frame.height > 1 else {
                return nil
            }
            return frame
        }
    }

    private nonisolated static func hasValidFrame(_ element: XCUIElement) -> Bool {
        snapshotFrame(element) != nil
    }

    @MainActor
    private func isElementOnScreen(
        _ element: XCUIElement,
        in app: XCUIApplication,
        horizontalInset: CGFloat = 4,
        verticalInset: CGFloat = 20
    ) -> Bool {
        guard let appFrame = Self.snapshotFrame(app),
              let frame = Self.snapshotFrame(element) else {
            return false
        }
        return appFrame
            .insetBy(dx: horizontalInset, dy: verticalInset)
            .contains(CGPoint(x: frame.midX, y: frame.midY))
    }

    @MainActor
    private func scrollSettingsFormUntilOnScreen(
        _ target: XCUIElement,
        in app: XCUIApplication,
        maxSwipes: Int = 6
    ) {
        for _ in 0..<maxSwipes where !isElementOnScreen(target, in: app, verticalInset: 48) {
            let collectionView = app.collectionViews.firstMatch
            let containerFrame = Self.snapshotFrame(collectionView)
                ?? Self.snapshotFrame(element(app, id: "settingsSheet"))
                ?? Self.snapshotFrame(app)
            let appFrame = Self.snapshotFrame(app) ?? containerFrame
            guard let rect = containerFrame, let root = appFrame, !rect.isEmpty else {
                app.swipeUp()
                continue
            }
            // Drag along the inset grouped outer margin (x = minX + 10) so no
            // Menu Picker, Switch, Stepper, or TextField cell intercepts the pan.
            let dragX = rect.minX + 10 - root.minX
            let startY = rect.minY + rect.height * 0.78 - root.minY
            let endY = rect.minY + rect.height * 0.22 - root.minY
            let start = app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: dragX, dy: startY))
            let end = app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: dragX, dy: endY))
            start.press(forDuration: 0.05, thenDragTo: end)
            RunLoop.current.run(until: Date().addingTimeInterval(0.35))
        }
    }

    @MainActor
    @discardableResult
    private func waitForValidFrame(
        _ element: XCUIElement,
        timeout: TimeInterval = 10,
        message: String? = nil,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> CGRect {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let frame = Self.snapshotFrame(element) {
                return frame
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        if let frame = Self.snapshotFrame(element) {
            return frame
        }
        XCTFail(
            message ?? "Element frame remained invalid",
            file: file,
            line: line
        )
        return .zero
    }

    @MainActor
    @discardableResult
    private func waitForStableFrame(
        _ element: XCUIElement,
        in app: XCUIApplication,
        timeout: TimeInterval = 12,
        message: String? = nil,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> (elementFrame: CGRect, appFrame: CGRect) {
        let deadline = Date().addingTimeInterval(timeout)
        var previousFrame: CGRect?
        while Date() < deadline {
            if let appFrame = Self.snapshotFrame(app),
               let frame = Self.snapshotFrame(element),
               appFrame.insetBy(dx: 1, dy: 1).contains(CGPoint(x: frame.midX, y: frame.midY)) {
                if let prev = previousFrame,
                   abs(prev.midX - frame.midX) <= 2.0,
                   abs(prev.midY - frame.midY) <= 2.0,
                   abs(prev.width - frame.width) <= 2.0,
                   abs(prev.height - frame.height) <= 2.0 {
                    return (frame, appFrame)
                }
                previousFrame = frame
            } else {
                previousFrame = nil
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.12))
        }
        if let appFrame = Self.snapshotFrame(app),
           let frame = Self.snapshotFrame(element),
           appFrame.insetBy(dx: 1, dy: 1).contains(CGPoint(x: frame.midX, y: frame.midY)) {
            return (frame, appFrame)
        }
        XCTFail(
            message ?? "Element did not stabilize within \(timeout)s",
            file: file,
            line: line
        )
        return (.zero, .zero)
    }

    @MainActor
    private func safeTap(
        _ element: XCUIElement,
        in app: XCUIApplication,
        timeout: TimeInterval = 12,
        message: String? = nil,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let (frame, appFrame) = waitForStableFrame(
            element,
            in: app,
            timeout: timeout,
            message: message,
            file: file,
            line: line
        )
        guard !frame.isEmpty, !appFrame.isEmpty else { return }
        let coordinate = app.coordinate(withNormalizedOffset: .zero).withOffset(
            CGVector(dx: frame.midX - appFrame.minX, dy: frame.midY - appFrame.minY)
        )
        coordinate.tap()
    }

    @MainActor
    private func waitUntil(
        _ object: Any,
        predicate format: String,
        timeout: TimeInterval = 5,
        message: String? = nil,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        if format == "exists == true", let element = object as? XCUIElement {
            XCTAssertTrue(
                element.waitForExistence(timeout: timeout),
                message ?? "Predicate timed out: \(format)",
                file: file,
                line: line
            )
            return
        }
        if format == "exists == false", let element = object as? XCUIElement {
            XCTAssertTrue(
                element.waitForNonExistence(timeout: timeout),
                message ?? "Predicate timed out: \(format)",
                file: file,
                line: line
            )
            return
        }
        let predicate: NSPredicate
        if format.contains("isHittable") {
            predicate = NSPredicate { evaluatedObject, _ in
                guard let element = evaluatedObject as? XCUIElement else { return false }
                return Self.hasValidFrame(element)
            }
        } else {
            predicate = NSPredicate(format: format)
        }
        let expectation = XCTNSPredicateExpectation(
            predicate: predicate,
            object: object
        )
        XCTAssertEqual(
            XCTWaiter().wait(for: [expectation], timeout: timeout),
            .completed,
            message ?? "Predicate timed out: \(format)",
            file: file,
            line: line
        )
    }

    @MainActor
    private func selectRootTab(_ app: XCUIApplication, index: Int, fallbackID: String) {
        let tabBarButtons = app.tabBars.buttons
        if tabBarButtons.firstMatch.waitForExistence(timeout: 2),
           tabBarButtons.count > index {
            safeTap(tabBarButtons.element(boundBy: index), in: app, timeout: 8)
            return
        }
        let fallback = app.buttons.matching(identifier: fallbackID).firstMatch
        safeTap(fallback, in: app, timeout: 8)
    }

    private func parseZoomMetrics(_ rawValue: String?) -> (scale: Double, dx: Double, dy: Double) {
        guard let rawValue else { return (1, 0, 0) }
        var scale = 1.0
        var dx = 0.0
        var dy = 0.0
        for part in rawValue.split(separator: ",") {
            let pair = part.split(separator: ":")
            guard pair.count == 2, let number = Double(pair[1]) else { continue }
            switch pair[0] {
            case "scale": scale = number
            case "dx": dx = number
            case "dy": dy = number
            default: break
            }
        }
        return (scale, dx, dy)
    }

    @MainActor
    private func tapModeChip(_ app: XCUIApplication, chipID: String) {
        let chip = app.buttons.matching(identifier: chipID).firstMatch
        var chipFrame = waitForValidFrame(chip, timeout: 15, message: "Missing chip \(chipID)")
        var appFrame = waitForValidFrame(app, timeout: 10)
        if chipFrame.maxX > appFrame.maxX - 16 || chipFrame.minX < appFrame.minX + 16 {
            let modeSelector = element(app, id: "homeModeSelector")
            if modeSelector.waitForExistence(timeout: 3) {
                for _ in 0..<5 {
                    let selectorFrame = waitForValidFrame(modeSelector, timeout: 8)
                    guard !selectorFrame.isEmpty, !appFrame.isEmpty else { break }
                    let midY = selectorFrame.midY - appFrame.minY
                    let rightX = selectorFrame.minX + selectorFrame.width * 0.85 - appFrame.minX
                    let leftX = selectorFrame.minX + selectorFrame.width * 0.20 - appFrame.minX
                    if chipFrame.maxX > appFrame.maxX - 16 {
                        let start = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: rightX, dy: midY))
                        let end = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: leftX, dy: midY))
                        start.press(forDuration: 0.05, thenDragTo: end)
                    } else if chipFrame.minX < appFrame.minX + 16 {
                        let start = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: leftX, dy: midY))
                        let end = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: rightX, dy: midY))
                        start.press(forDuration: 0.05, thenDragTo: end)
                    } else {
                        break
                    }
                    RunLoop.current.run(until: Date().addingTimeInterval(0.35))
                    chipFrame = waitForValidFrame(chip, timeout: 12, message: "Chip \(chipID) lost frame")
                    appFrame = waitForValidFrame(app, timeout: 10)
                    if chipFrame.minX >= appFrame.minX + 16 && chipFrame.maxX <= appFrame.maxX - 16 {
                        break
                    }
                }
            }
        }
        safeTap(chip, in: app, timeout: 12, message: "Chip \(chipID) not tappable")
    }

    @MainActor
    private func assertSectionTitle(
        _ app: XCUIApplication,
        expectedText: String,
        expectedModeRawValue: String? = nil
    ) {
        let title = app.staticTexts.matching(identifier: "homeGridSectionTitle").firstMatch
        let format = expectedModeRawValue != nil
            ? "exists == true AND value == %@"
            : "exists == true AND label == %@"
        let arg: CVarArg = expectedModeRawValue ?? expectedText
        let exp = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: format, arg),
            object: title
        )
        XCTAssertEqual(
            XCTWaiter().wait(for: [exp], timeout: 10),
            .completed,
            "Expected section title \(expectedText)"
        )
    }

    @MainActor
    private func assertHeaderAligned(_ app: XCUIApplication, baseline: CGRect, modeName: String) {
        let header = element(app, id: "homeHeaderBlock")
        XCTAssertTrue(header.waitForExistence(timeout: 3))
        XCTAssertEqual(header.frame.minY, baseline.minY, accuracy: 2.5, "\(modeName): header minY drifted")
        XCTAssertEqual(header.frame.width, baseline.width, accuracy: 2.5, "\(modeName): header width drifted")
    }

    @MainActor
    private func assertComicGridRowAligned(
        _ app: XCUIApplication,
        cardIDs: [String],
        modeName: String
    ) {
        let cards = cardIDs.map { element(app, id: "comicGridCard.\($0)") }
        for (idx, card) in cards.enumerated() {
            XCTAssertTrue(card.waitForExistence(timeout: 4), "\(modeName): missing card \(cardIDs[idx])")
        }
        let first = cards[0].frame
        let rowCards = cards.filter { abs($0.frame.minY - first.minY) <= 2.0 }
        XCTAssertGreaterThanOrEqual(rowCards.count, 2, "\(modeName): expected at least 2 aligned cards on row 0")
        for (idx, card) in rowCards.dropFirst().enumerated() {
            let frame = card.frame
            XCTAssertEqual(frame.minY, first.minY, accuracy: 2.0, "\(modeName): row minY mismatch at index \(idx + 1)")
            XCTAssertEqual(frame.height, first.height, accuracy: 2.0, "\(modeName): card height mismatch at index \(idx + 1)")
            XCTAssertEqual(frame.width, first.width, accuracy: 2.0, "\(modeName): card width mismatch at index \(idx + 1)")
        }

        let leadingMargin = first.minX - app.frame.minX
        XCTAssertGreaterThanOrEqual(leadingMargin, 17.0, "\(modeName): leading grid margin smaller than 18pt")
        if rowCards.count == 2 {
            let trailingMargin = app.frame.maxX - rowCards[1].frame.maxX
            XCTAssertEqual(leadingMargin, trailingMargin, accuracy: 2.5, "\(modeName): grid horizontal margins asymmetric")
        }

        for id in cardIDs {
            let cover = element(app, id: "comicCardCover.\(id)")
            XCTAssertTrue(cover.waitForExistence(timeout: 3), "\(modeName): missing cover \(id)")
            let ratio = cover.frame.width / max(cover.frame.height, 1)
            XCTAssertEqual(ratio, 0.75, accuracy: 0.04, "\(modeName): cover \(id) distorted from 3:4 aspect")
        }
    }

    private func attachScreenshot(_ app: XCUIApplication, name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    private func dismiss(_ sheet: XCUIElement) {
        let start = sheet.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.03))
        let end = sheet.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85))
        start.press(forDuration: 0.1, thenDragTo: end)
        XCTAssertFalse(sheet.waitForExistence(timeout: 2))
    }
}
