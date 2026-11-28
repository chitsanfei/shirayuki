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
        XCTAssertTrue(element(app, id: "feedPage.mock-comic-1").waitForExistence(timeout: 8))
        XCTAssertTrue(element(app, id: "feedBottomChrome").waitForExistence(timeout: 4))
        capture(name: "iphone-recommended.png", settleSeconds: 0.9)

        // 2. 首页 - 最新
        tapModeChip(app, chipID: "homeModeChip.latest")
        XCTAssertTrue(element(app, id: "homeGridSectionTitle").waitForExistence(timeout: 5))
        XCTAssertTrue(element(app, id: "comicGridCard.mock-comic-2").waitForExistence(timeout: 5))
        capture(name: "iphone-latest.png", settleSeconds: 0.9)

        // 3. 分类
        tapModeChip(app, chipID: "homeModeChip.categories")
        XCTAssertTrue(element(app, id: "homeCategoriesTitle").waitForExistence(timeout: 5))
        XCTAssertTrue(element(app, id: "categoryGridCard.mock-cat-1").waitForExistence(timeout: 5))
        XCTAssertTrue(element(app, id: "categoryGridCard.mock-cat-2").waitForExistence(timeout: 3))
        XCTAssertTrue(element(app, id: "categoryGridCard.mock-cat-3").waitForExistence(timeout: 3))
        capture(name: "iphone-categories.png", settleSeconds: 0.9)

        // 4. 我的
        selectRootTab(app, label: "我的", fallbackID: "glassTabBar.profile")
        XCTAssertTrue(element(app, id: "profileHeaderCard").waitForExistence(timeout: 5))
        XCTAssertTrue(element(app, id: "profileHeaderAvatar").waitForExistence(timeout: 4))
        capture(name: "iphone-profile.png", settleSeconds: 0.9)

        // 5. 设置
        let settingsButton = app.buttons.matching(identifier: "profileSettingsButton").firstMatch
        XCTAssertTrue(settingsButton.waitForExistence(timeout: 4))
        settingsButton.tap()
        XCTAssertTrue(element(app, id: "settingsSheet").waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["memorySettingsLink"].waitForExistence(timeout: 4))
        capture(name: "iphone-settings.png", settleSeconds: 0.7)

        let doneButton = app.buttons.matching(identifier: "settingsDoneButton").firstMatch
        XCTAssertTrue(doneButton.waitForExistence(timeout: 3))
        doneButton.tap()
        XCTAssertFalse(element(app, id: "settingsSheet").waitForExistence(timeout: 4))

        // 6. 漫画阅读器 (返回首页推荐 -> 立即阅读)
        selectRootTab(app, label: "首页", fallbackID: "glassTabBar.home")
        tapModeChip(app, chipID: "homeModeChip.recommended")

        let readButton = app.buttons.matching(identifier: "feedPrimaryReadButton").firstMatch
        XCTAssertTrue(readButton.waitForExistence(timeout: 6))
        readButton.tap()

        let readerSurface = element(app, id: "readerSurface")
        let firstPage = element(app, id: "readerZoomPage.0")
        XCTAssertTrue(readerSurface.waitForExistence(timeout: 8))
        XCTAssertTrue(firstPage.waitForExistence(timeout: 8))
        capture(name: "iphone-reader.png", settleSeconds: 0.9)
    }

    @MainActor
    private func element(_ app: XCUIApplication, id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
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

    @MainActor
    private func tapModeChip(_ app: XCUIApplication, chipID: String) {
        let chip = app.buttons.matching(identifier: chipID).firstMatch
        XCTAssertTrue(chip.waitForExistence(timeout: 5), "Missing mode chip \(chipID)")
        let modeSelector = element(app, id: "homeModeSelector")
        if modeSelector.waitForExistence(timeout: 2) {
            for _ in 0..<4 {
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
        let label = chip.staticTexts.firstMatch
        if label.exists && label.isHittable {
            label.tap()
        } else {
            chip.tap()
        }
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
