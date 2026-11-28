import XCTest

/// Exercises the deterministic unauthenticated Agent and Settings surfaces.
final class ShirayukiUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testAgentButtonOpensConversationOnLaunch() throws {
        let app = XCUIApplication()
        app.launch()

        let button = app.buttons["agentFloatingButton"]
        XCTAssertTrue(button.waitForExistence(timeout: 5))
        button.tap()
        XCTAssertTrue(app.otherElements["agentConversationPanel"].waitForExistence(timeout: 2))
    }

    @MainActor
    func testAgentSendShowsUserMessageImmediately() throws {
        let app = XCUIApplication()
        app.launchArguments.append("--ui-test-agent-failing-provider")
        app.launch()

        app.buttons["agentFloatingButton"].tap()
        let input = app.textFields["agentInput"]
        XCTAssertTrue(input.waitForExistence(timeout: 3))
        input.tap()
        input.typeText("hello-live")
        app.buttons.matching(identifier: "agentSendButton").firstMatch.tap()
        XCTAssertTrue(app.staticTexts["hello-live"].waitForExistence(timeout: 3))
        XCTAssertTrue(
            app.descendants(matching: .any)
                .matching(identifier: "agentState-transport_networkFailed")
                .firstMatch.waitForExistence(timeout: 3)
        )
        attachScreenshot(app, name: "Agent conversation with visible user message")
    }

    @MainActor
    func testAgentSettingsUseUnifiedDeepSeekProviderForm() throws {
        let app = XCUIApplication()
        app.launchArguments.append("--ui-test-agent-configured-key")
        app.launch()

        app.buttons["settingsButton"].tap()
        app.buttons["agentSettingsLink"].tap()

        let model = app.textFields["agentModelField"]
        let endpoint = app.textFields["agentBaseURLField"]
        XCTAssertTrue(model.waitForExistence(timeout: 3))
        XCTAssertEqual(model.value as? String, "deepseek-chat")
        XCTAssertEqual(
            endpoint.value as? String,
            "https://api.deepseek.com"
        )
        let apiKey = app.secureTextFields["agentAPIKeyField"]
        XCTAssertTrue(apiKey.waitForExistence(timeout: 2))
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
        app.swipeUp()
        let toolCallLimit = app.steppers["agentToolCallLimitStepper"]
        XCTAssertTrue(toolCallLimit.waitForExistence(timeout: 2))
        XCTAssertTrue((toolCallLimit.value as? String)?.contains("10") == true)
        XCTAssertTrue(app.switches["agentAutoCompactToggle"].waitForExistence(timeout: 2))
        XCTAssertTrue(
            app.buttons.matching(identifier: "agentAutoCompactThresholdPicker")
                .firstMatch.waitForExistence(timeout: 2)
        )
        app.swipeUp()
        XCTAssertTrue(
            app.buttons.matching(identifier: "agentSettingsApplyButton")
                .firstMatch.waitForExistence(timeout: 2)
        )
        XCTAssertTrue(
            app.buttons.matching(identifier: "agentSettingsClearButton")
                .firstMatch.waitForExistence(timeout: 2)
        )
        let apply = app.buttons.matching(identifier: "agentSettingsApplyButton").firstMatch
        apply.tap()
        let resultAlert = app.alerts.firstMatch
        XCTAssertTrue(resultAlert.waitForExistence(timeout: 2))
        attachScreenshot(app, name: "Agent settings applied result")
        app.buttons.matching(identifier: "agentSettingsNoticeDismissButton").firstMatch.tap()

        let clearToken = app.buttons.matching(identifier: "agentSettingsClearButton").firstMatch
        XCTAssertTrue(clearToken.waitForExistence(timeout: 2))
        clearToken.tap()
        let confirmClear = app.buttons.matching(identifier: "agentSettingsConfirm-clearToken").firstMatch
        XCTAssertTrue(confirmClear.waitForExistence(timeout: 2))
        confirmClear.tap()
        let clearedNotice = app.buttons.matching(
            identifier: "agentSettingsNoticeDismissButton"
        ).firstMatch
        XCTAssertTrue(clearedNotice.waitForExistence(timeout: 2))
        clearedNotice.tap()

        let reset = app.buttons.matching(identifier: "agentSettingsResetButton").firstMatch
        XCTAssertTrue(reset.waitForExistence(timeout: 2))
        reset.tap()
        let confirmReset = app.buttons.matching(identifier: "agentSettingsConfirm-reset").firstMatch
        XCTAssertTrue(confirmReset.waitForExistence(timeout: 2))
        confirmReset.tap()
        XCTAssertTrue(
            app.buttons.matching(identifier: "agentSettingsNoticeDismissButton")
                .firstMatch.waitForExistence(timeout: 2)
        )
        attachScreenshot(app, name: "Unified Agent provider settings")
    }

    @MainActor
    func testAgentSessionDeletionRequiresConfirmationAndShowsNotice() throws {
        let app = XCUIApplication()
        app.launch()

        app.buttons["settingsButton"].tap()
        app.buttons["agentSettingsLink"].tap()

        let deleteSessions = app.buttons["agentSettingsDeleteAllSessionsButton"]
        XCTAssertTrue(deleteSessions.waitForExistence(timeout: 3))
        deleteSessions.tap()
        let confirm = app.buttons.matching(
            identifier: "agentSettingsConfirm-deleteSessions"
        ).firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 2))
        confirm.tap()
        XCTAssertTrue(
            app.buttons["agentSettingsNoticeDismissButton"].waitForExistence(timeout: 2)
        )
    }

    @MainActor
    func testOfflineCleanupRequiresConfirmationAndShowsNotice() throws {
        let app = XCUIApplication()
        app.launch()

        app.buttons["settingsButton"].tap()
        let storage = app.buttons["storageSettingsLink"]
        for _ in 0..<5 where !storage.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(storage.waitForExistence(timeout: 3))
        XCTAssertTrue(storage.isHittable)
        storage.tap()

        let clearOffline = app.buttons["storageSettingsClearOfflineButton"]
        XCTAssertTrue(clearOffline.waitForExistence(timeout: 3))
        clearOffline.tap()
        let confirm = app.buttons.matching(
            identifier: "storageSettingsConfirm-clearOffline"
        ).firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 2))
        confirm.tap()
        XCTAssertTrue(
            app.buttons["storageSettingsNoticeDismissButton"].waitForExistence(timeout: 2)
        )
    }

    @MainActor
    func testSettingsSuppressesAgentButton() throws {
        let app = XCUIApplication()
        app.launch()

        XCTAssertTrue(app.buttons["agentFloatingButton"].waitForExistence(timeout: 5))
        let settings = app.buttons["settingsButton"]
        XCTAssertTrue(settings.waitForExistence(timeout: 2))
        settings.tap()
        XCTAssertTrue(app.otherElements["settingsSheet"].waitForExistence(timeout: 2))
        XCTAssertFalse(app.buttons["agentFloatingButton"].exists)
    }

    @MainActor
    func testContentFilterAndAppearanceSettings() throws {
        let app = XCUIApplication()
        app.launch()

        app.buttons["settingsButton"].tap()
        let contentFilter = app.buttons["contentFilterSettingsLink"]
        XCTAssertTrue(contentFilter.waitForExistence(timeout: 3))
        contentFilter.tap()

        app.buttons["addBlockedWordButton"].tap()
        let editor = app.alerts.textFields.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 2))
        editor.typeText("v005-ui-filter")
        app.buttons.matching(identifier: "saveBlockedWordButton").firstMatch.tap()
        let blockedWords = app.buttons["viewBlockedWordsButton"]
        XCTAssertTrue(blockedWords.waitForExistence(timeout: 2))
        blockedWords.tap()
        XCTAssertTrue(app.staticTexts["v005-ui-filter"].waitForExistence(timeout: 2))

        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        let appearance = app.buttons["appearanceSettingsLink"]
        XCTAssertTrue(appearance.waitForExistence(timeout: 2))
        appearance.tap()
        let opacity = app.sliders["agentButtonOpacitySlider"]
        XCTAssertTrue(opacity.waitForExistence(timeout: 2))
        opacity.adjust(toNormalizedSliderPosition: 0)
    }

    @MainActor
    func testComicActionsAreEqualWidthAcrossScreen() throws {
        let app = XCUIApplication()
        app.launchArguments.append("--ui-test-agent-surfaces")
        app.launch()

        app.buttons["comicActionsButton"].tap()
        XCTAssertTrue(app.otherElements["comicActionsFixture"].waitForExistence(timeout: 3))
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

        XCTAssertTrue(app.buttons["agentFloatingButton"].waitForExistence(timeout: 5))
        for (buttonID, sheetID) in [
            ("searchFiltersButton", "searchFiltersSheet"),
            ("downloadOptionsButton", "downloadOptionsSheet"),
            ("offlineDownloadButton", "offlineDownloadSheet")
        ] {
            let trigger = app.buttons[buttonID]
            XCTAssertTrue(trigger.waitForExistence(timeout: 2))
            trigger.tap()
            let sheet = app.otherElements[sheetID]
            XCTAssertTrue(sheet.waitForExistence(timeout: 2))
            XCTAssertEqual(app.buttons.matching(identifier: "agentFloatingButton").count, 1)
            dismiss(sheet)
            XCTAssertTrue(trigger.waitForExistence(timeout: 2))
        }

        app.buttons["readerFixtureButton"].tap()
        XCTAssertTrue(app.otherElements["readerSurface"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons.matching(identifier: "agentFloatingButton").count, 1)

        app.buttons["readerChapterButton"].tap()
        let chapterSheet = app.otherElements["readerChapterSheet"]
        XCTAssertTrue(chapterSheet.waitForExistence(timeout: 2))
        XCTAssertEqual(app.buttons.matching(identifier: "agentFloatingButton").count, 1)
        dismiss(chapterSheet)

        app.buttons["readerSettingsButton"].tap()
        XCTAssertTrue(app.otherElements["readerSettingsSheet"].waitForExistence(timeout: 2))
        XCTAssertEqual(app.buttons.matching(identifier: "agentFloatingButton").count, 1)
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

        // Swipe up cleanly to advance to page 2.
        let scroll = element(app, id: "recommendedFeedScroll")
        XCTAssertTrue(scroll.waitForExistence(timeout: 3))
        scroll.swipeUp()

        let page2 = element(app, id: "feedPage.fixture-comic-2")
        XCTAssertTrue(page2.waitForExistence(timeout: 4))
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
        assertSectionTitle(app, expectedText: "日榜")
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
        assertSectionTitle(app, expectedText: "最新")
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
        assertSectionTitle(app, expectedText: "最新")
        attachScreenshot(app, name: "After - Home Latest")

        selectRootTab(app, label: "对话", fallbackID: "glassTabBar.chat")
        let chatPanel = element(app, id: "agentConversationPanel")
        XCTAssertTrue(chatPanel.waitForExistence(timeout: 4))
        attachScreenshot(app, name: "After - Chat Tab")

        selectRootTab(app, label: "我的", fallbackID: "glassTabBar.profile")
        let card = element(app, id: "profileHeaderCard")
        let stack = element(app, id: "profileIdentityStack")
        let avatar = element(app, id: "profileHeaderAvatar")
        let name = element(app, id: "profileHeaderName")
        XCTAssertTrue(card.waitForExistence(timeout: 4))
        XCTAssertTrue(stack.waitForExistence(timeout: 3))
        XCTAssertTrue(avatar.waitForExistence(timeout: 3))
        XCTAssertTrue(name.waitForExistence(timeout: 3))

        XCTAssertEqual(avatar.frame.midX, card.frame.midX, accuracy: 2.5, "Profile avatar not horizontally centered")
        XCTAssertEqual(name.frame.midX, card.frame.midX, accuracy: 2.5, "Profile name not horizontally centered")
        XCTAssertEqual(stack.frame.midX, card.frame.midX, accuracy: 2.5, "Profile identity stack not horizontally centered")
        XCTAssertEqual(stack.frame.midY, card.frame.midY, accuracy: 3.5, "Profile identity stack not vertically centered")
        attachScreenshot(app, name: "After - Profile Centered")

        let settingsButton = app.buttons.matching(identifier: "profileSettingsButton").firstMatch
        XCTAssertTrue(settingsButton.waitForExistence(timeout: 3))
        settingsButton.tap()

        XCTAssertTrue(app.buttons["memorySettingsLink"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["feedPreviewSettingsLink"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["agentSettingsLink"].waitForExistence(timeout: 3))
        XCTAssertFalse(
            app.staticTexts["推荐与记忆"].exists,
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
        XCTAssertTrue(readerButton.waitForExistence(timeout: 5))
        readerButton.tap()
        XCTAssertTrue(app.otherElements["readerSurface"].waitForExistence(timeout: 5))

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
    private func assertRecommendedPageFitsFullScreenWithoutBleedOrOverlap(
        app: XCUIApplication,
        activeComicID: String,
        neighborComicIDs: [String],
        label: String
    ) {
        let screen = app.frame
        let feedScroll = element(app, id: "recommendedFeedScroll")
        XCTAssertTrue(feedScroll.waitForExistence(timeout: 4), "\(label): feed scroll missing")
        let scrollFrame = feedScroll.frame
        XCTAssertEqual(scrollFrame.minX, screen.minX, accuracy: 2.5, "\(label): feed scroll minX gap")
        XCTAssertEqual(scrollFrame.minY, screen.minY, accuracy: 2.5, "\(label): feed scroll minY gap")
        XCTAssertEqual(scrollFrame.width, screen.width, accuracy: 2.5, "\(label): feed scroll width not full screen")
        XCTAssertEqual(scrollFrame.height, screen.height, accuracy: 2.5, "\(label): feed scroll height not full screen")

        let activePage = element(app, id: "feedPage.\(activeComicID)")
        XCTAssertTrue(activePage.waitForExistence(timeout: 4), "\(label): active page missing")
        let pageFrame = activePage.frame
        XCTAssertLessThanOrEqual(pageFrame.minX, screen.minX + 2.5, "\(label): page leading edge inset")
        XCTAssertGreaterThanOrEqual(pageFrame.maxX, screen.maxX - 2.5, "\(label): page trailing edge inset")
        XCTAssertLessThanOrEqual(pageFrame.minY, screen.minY + 2.5, "\(label): page top gap")
        XCTAssertGreaterThanOrEqual(pageFrame.maxY, screen.maxY - 2.5, "\(label): page bottom gap")

        let previewMedia = element(app, id: "feedPreviewMedia")
        XCTAssertTrue(previewMedia.waitForExistence(timeout: 4), "\(label): preview media missing")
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

    @MainActor
    private func selectRootTab(_ app: XCUIApplication, label: String, fallbackID: String) {
        let tabButton = app.tabBars.buttons[label]
        if tabButton.waitForExistence(timeout: 3) {
            tabButton.tap()
            return
        }
        let fallback = app.buttons.matching(identifier: fallbackID).firstMatch
        XCTAssertTrue(fallback.waitForExistence(timeout: 3), "Missing tab \(label)")
        fallback.tap()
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
        XCTAssertTrue(chip.waitForExistence(timeout: 4), "Missing chip \(chipID)")
        let modeSelector = element(app, id: "homeModeSelector")
        if modeSelector.waitForExistence(timeout: 2) {
            if chip.frame.maxX > app.frame.maxX - 4 {
                modeSelector.swipeLeft()
            } else if chip.frame.minX < app.frame.minX + 4 {
                modeSelector.swipeRight()
            }
        }
        let label = chip.staticTexts.firstMatch
        if label.exists && label.isHittable {
            label.tap()
        } else {
            chip.tap()
        }
    }

    @MainActor
    private func assertSectionTitle(_ app: XCUIApplication, expectedText: String) {
        let title = element(app, id: "homeGridSectionTitle")
        XCTAssertTrue(title.waitForExistence(timeout: 4))
        let predicate = NSPredicate(format: "label == %@", expectedText)
        let exp = XCTNSPredicateExpectation(predicate: predicate, object: title)
        XCTAssertEqual(XCTWaiter().wait(for: [exp], timeout: 3), .completed, "Expected section title \(expectedText)")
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
