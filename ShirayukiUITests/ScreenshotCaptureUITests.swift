import XCTest

/// Deterministic end-to-end UI capture flow backed by bundled mock fixtures.
final class ScreenshotCaptureUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testCaptureShowcaseScreenshots() throws {
        addTeardownBlock {
            MainActor.assumeIsolated {
                if XCUIDevice.shared.orientation != .portrait {
                    XCUIDevice.shared.orientation = .portrait
                }
            }
        }

        if XCUIDevice.shared.orientation != .portrait {
            XCUIDevice.shared.orientation = .portrait
        }

        let app = XCUIApplication()
        app.launchArguments = ["--screenshot-mock"]
        let env = ProcessInfo.processInfo.environment
        app.launchEnvironment["SHIRAYUKI_SCREENSHOT_MOCK"] = "1"
        app.launchEnvironment["SHIRAYUKI_SCREENSHOT_THEME"] = env["SHIRAYUKI_SCREENSHOT_THEME"] ?? "light"
        app.launchEnvironment["SHIRAYUKI_SCREENSHOT_LANGUAGE"] = env["SHIRAYUKI_SCREENSHOT_LANGUAGE"] ?? "zh-Hans"
        app.launch()

        // 1. 首页 - 推荐
        waitUntil(element(app, id: "feedPage.mock-comic-1"), predicate: "exists == true", timeout: 15)
        waitUntil(element(app, id: "feedBottomChrome"), predicate: "exists == true", timeout: 8)
        capture(app, name: "iphone-recommended.png", settleSeconds: 0.9)

        // 2. 首页 - 最新
        tapModeChip(app, chipID: "homeModeChip.latest")
        waitUntil(
            app.staticTexts.matching(identifier: "homeGridSectionTitle").firstMatch,
            predicate: "exists == true AND value == 'latest'",
            timeout: 10
        )
        waitUntil(element(app, id: "comicGridCard.mock-comic-2"), predicate: "exists == true", timeout: 8)
        capture(app, name: "iphone-latest.png", settleSeconds: 0.9)

        // 3. 分类
        tapModeChip(app, chipID: "homeModeChip.categories")
        waitUntil(element(app, id: "homeCategoriesTitle"), predicate: "exists == true", timeout: 10)
        waitUntil(element(app, id: "categoryGridCard.mock-cat-1"), predicate: "exists == true", timeout: 8)
        waitUntil(element(app, id: "categoryGridCard.mock-cat-2"), predicate: "exists == true", timeout: 5)
        waitUntil(element(app, id: "categoryGridCard.mock-cat-3"), predicate: "exists == true", timeout: 5)
        capture(app, name: "iphone-categories.png", settleSeconds: 0.9)

        // 4. 我的
        selectRootTab(app, index: 2, fallbackID: "glassTabBar.profile")
        waitUntil(element(app, id: "profileHeaderCard"), predicate: "exists == true", timeout: 10)
        waitUntil(element(app, id: "profileHeaderAvatar"), predicate: "exists == true", timeout: 6)
        capture(app, name: "iphone-profile.png", settleSeconds: 0.9)

        // 5. 设置
        let settingsButton = app.buttons.matching(identifier: "profileSettingsButton").firstMatch
        safeTap(settingsButton, in: app, timeout: 15)
        waitUntil(element(app, id: "settingsSheet"), predicate: "exists == true", timeout: 10)
        waitUntil(app.buttons["memorySettingsLink"], predicate: "exists == true", timeout: 10)
        capture(app, name: "iphone-settings.png", settleSeconds: 0.7)

        dismissSettingsSheet(app)

        // 6. 漫画阅读器 (返回首页推荐 -> 立即阅读)
        selectRootTab(app, index: 0, fallbackID: "glassTabBar.home")
        tapModeChip(app, chipID: "homeModeChip.recommended")

        let readButton = app.buttons.matching(identifier: "feedPrimaryReadButton").firstMatch
        safeTap(readButton, in: app, timeout: 12)

        let readerSurface = element(app, id: "readerSurface")
        let firstPage = element(app, id: "readerZoomPage.0")
        waitUntil(readerSurface, predicate: "exists == true", timeout: 10)
        waitUntil(firstPage, predicate: "exists == true", timeout: 10)
        capture(app, name: "iphone-reader.png", settleSeconds: 0.9)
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
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        if format == "exists == true", let element = object as? XCUIElement {
            XCTAssertTrue(
                element.waitForExistence(timeout: timeout),
                "Predicate timed out: \(format)",
                file: file,
                line: line
            )
            return
        }
        if format == "exists == false", let element = object as? XCUIElement {
            XCTAssertTrue(
                element.waitForNonExistence(timeout: timeout),
                "Predicate timed out: \(format)",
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
            "Predicate timed out: \(format)",
            file: file,
            line: line
        )
    }

    @MainActor
    private func element(_ app: XCUIApplication, id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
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
                    settle(0.4)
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
    private func dismissSettingsSheet(_ app: XCUIApplication) {
        let settingsSheet = element(app, id: "settingsSheet")
        let doneButton = app.buttons.matching(identifier: "settingsDoneButton").firstMatch
        XCTAssertTrue(doneButton.waitForExistence(timeout: 6), "Missing settingsDoneButton")
        if doneButton.isHittable {
            doneButton.tap()
        } else {
            safeTap(doneButton, in: app, timeout: 6)
        }
        if settingsSheet.waitForNonExistence(timeout: 4) {
            return
        }
        if doneButton.exists && doneButton.isHittable {
            doneButton.tap()
        } else if settingsSheet.exists {
            let start = settingsSheet.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.04))
            let end = settingsSheet.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85))
            start.press(forDuration: 0.1, thenDragTo: end)
        }
        XCTAssertTrue(
            settingsSheet.waitForNonExistence(timeout: 6),
            "Settings sheet did not dismiss"
        )
    }

    @MainActor
    private func settle(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    @MainActor
    private func capture(_ app: XCUIApplication, name: String, settleSeconds: TimeInterval) {
        settle(settleSeconds)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
