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
                XCUIDevice.shared.orientation = .portrait
            }
        }

        XCUIDevice.shared.orientation = .portrait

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
        capture(name: "iphone-recommended.png", settleSeconds: 0.9)

        // 2. 首页 - 最新
        tapModeChip(app, chipID: "homeModeChip.latest")
        waitUntil(element(app, id: "homeGridSectionTitle"), predicate: "exists == true AND value == 'latest'", timeout: 10)
        waitUntil(element(app, id: "comicGridCard.mock-comic-2"), predicate: "exists == true", timeout: 8)
        capture(name: "iphone-latest.png", settleSeconds: 0.9)

        // 3. 分类
        tapModeChip(app, chipID: "homeModeChip.categories")
        waitUntil(element(app, id: "homeCategoriesTitle"), predicate: "exists == true", timeout: 10)
        waitUntil(element(app, id: "categoryGridCard.mock-cat-1"), predicate: "exists == true", timeout: 8)
        waitUntil(element(app, id: "categoryGridCard.mock-cat-2"), predicate: "exists == true", timeout: 5)
        waitUntil(element(app, id: "categoryGridCard.mock-cat-3"), predicate: "exists == true", timeout: 5)
        capture(name: "iphone-categories.png", settleSeconds: 0.9)

        // 4. 我的
        selectRootTab(app, index: 2, fallbackID: "glassTabBar.profile")
        waitUntil(element(app, id: "profileHeaderCard"), predicate: "exists == true", timeout: 10)
        waitUntil(element(app, id: "profileHeaderAvatar"), predicate: "exists == true", timeout: 6)
        capture(name: "iphone-profile.png", settleSeconds: 0.9)

        // 5. 设置
        let settingsButton = app.buttons.matching(identifier: "profileSettingsButton").firstMatch
        waitUntil(settingsButton, predicate: "exists == true AND isHittable == true", timeout: 6)
        settingsButton.tap()
        waitUntil(element(app, id: "settingsSheet"), predicate: "exists == true", timeout: 8)
        waitUntil(app.buttons["memorySettingsLink"], predicate: "exists == true", timeout: 6)
        capture(name: "iphone-settings.png", settleSeconds: 0.7)

        let doneButton = app.buttons.matching(identifier: "settingsDoneButton").firstMatch
        waitUntil(doneButton, predicate: "exists == true AND isHittable == true", timeout: 6)
        doneButton.tap()
        waitUntil(element(app, id: "settingsSheet"), predicate: "exists == false", timeout: 8)

        // 6. 漫画阅读器 (返回首页推荐 -> 立即阅读)
        selectRootTab(app, index: 0, fallbackID: "glassTabBar.home")
        tapModeChip(app, chipID: "homeModeChip.recommended")

        let readButton = app.buttons.matching(identifier: "feedPrimaryReadButton").firstMatch
        waitUntil(readButton, predicate: "exists == true AND isHittable == true", timeout: 8)
        readButton.tap()

        let readerSurface = element(app, id: "readerSurface")
        let firstPage = element(app, id: "readerZoomPage.0")
        waitUntil(readerSurface, predicate: "exists == true", timeout: 10)
        waitUntil(firstPage, predicate: "exists == true", timeout: 10)
        capture(name: "iphone-reader.png", settleSeconds: 0.9)
    }

    private nonisolated static func hasValidFrame(_ element: XCUIElement) -> Bool {
        MainActor.assumeIsolated {
            guard element.exists else { return false }
            let frame = element.frame
            return !frame.isNull
                && !frame.isEmpty
                && frame.origin.x.isFinite
                && frame.origin.y.isFinite
                && frame.width > 1
                && frame.height > 1
        }
    }

    @MainActor
    private func waitForValidFrame(
        _ element: XCUIElement,
        timeout: TimeInterval = 5,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let predicate = NSPredicate { evaluatedObject, _ in
            guard let candidate = evaluatedObject as? XCUIElement else { return false }
            return Self.hasValidFrame(candidate)
        }
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        XCTAssertEqual(
            XCTWaiter().wait(for: [expectation], timeout: timeout),
            .completed,
            "Element frame remained invalid",
            file: file,
            line: line
        )
    }

    @MainActor
    private func waitUntil(
        _ object: Any,
        predicate format: String,
        timeout: TimeInterval = 5,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let basePredicate = NSPredicate(format: format)
        let predicate: NSPredicate
        if format.contains("isHittable") {
            predicate = NSPredicate { evaluatedObject, bindings in
                if let element = evaluatedObject as? XCUIElement,
                   !Self.hasValidFrame(element) {
                    return false
                }
                return basePredicate.evaluate(with: evaluatedObject, substitutionVariables: bindings)
            }
        } else {
            predicate = basePredicate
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
            tabBarButtons.element(boundBy: index).tap()
            return
        }
        let fallback = app.buttons.matching(identifier: fallbackID).firstMatch
        waitUntil(fallback, predicate: "exists == true AND isHittable == true", timeout: 3)
        fallback.tap()
    }

    @MainActor
    private func tapModeChip(_ app: XCUIApplication, chipID: String) {
        let chip = app.buttons.matching(identifier: chipID).firstMatch
        waitForValidFrame(chip, timeout: 10)
        waitForValidFrame(app, timeout: 10)
        let modeSelector = element(app, id: "homeModeSelector")
        if modeSelector.waitForExistence(timeout: 2) {
            for _ in 0..<5 {
                waitForValidFrame(chip, timeout: 6)
                waitForValidFrame(app, timeout: 6)
                if chip.frame.maxX > app.frame.maxX - 16 {
                    let start = modeSelector.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5))
                    let end = modeSelector.coordinate(withNormalizedOffset: CGVector(dx: 0.20, dy: 0.5))
                    start.press(forDuration: 0.05, thenDragTo: end)
                } else if chip.frame.minX < app.frame.minX + 16 {
                    let start = modeSelector.coordinate(withNormalizedOffset: CGVector(dx: 0.20, dy: 0.5))
                    let end = modeSelector.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5))
                    start.press(forDuration: 0.05, thenDragTo: end)
                } else {
                    break
                }
                settle(0.4)
            }
        }
        waitUntil(chip, predicate: "exists == true AND isHittable == true", timeout: 5)
        chip.tap()
    }

    @MainActor
    private func settle(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    @MainActor
    private func capture(name: String, settleSeconds: TimeInterval) {
        settle(settleSeconds)
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
