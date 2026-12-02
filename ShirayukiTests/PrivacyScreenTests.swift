import SwiftUI
import XCTest
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif
@testable import Shirayuki

final class PrivacyScreenTests: XCTestCase {
    func testFadeDurationIsPointFifteenSeconds() {
        XCTAssertEqual(PrivacyScreenPolicy.fadeDuration, 0.15, accuracy: 0.0001)
    }

    func testInitialTransitionsByScenePhase() {
        XCTAssertEqual(PrivacyScreenPolicy.initialTransition(for: .active), .hide(animated: false))
        XCTAssertEqual(PrivacyScreenPolicy.initialTransition(for: .inactive), .hide(animated: false))
        XCTAssertEqual(PrivacyScreenPolicy.initialTransition(for: .background), .show(animated: false))
    }

    func testScenePhaseTransitionMatrix() {
        XCTAssertEqual(
            PrivacyScreenPolicy.transition(from: .active, to: .inactive),
            .show(animated: true)
        )
        XCTAssertEqual(
            PrivacyScreenPolicy.transition(from: .inactive, to: .background),
            .show(animated: false)
        )
        XCTAssertEqual(
            PrivacyScreenPolicy.transition(from: .active, to: .background),
            .show(animated: false)
        )
        XCTAssertEqual(
            PrivacyScreenPolicy.transition(from: .background, to: .inactive),
            .show(animated: true)
        )
        XCTAssertEqual(
            PrivacyScreenPolicy.transition(from: .inactive, to: .active),
            .hide(animated: true)
        )
        XCTAssertEqual(
            PrivacyScreenPolicy.transition(from: .background, to: .active),
            .hide(animated: true)
        )
        XCTAssertEqual(
            PrivacyScreenPolicy.transition(from: .active, to: .active),
            .hide(animated: false)
        )
    }

    #if os(macOS)
    @MainActor
    func testMacOSControllerCoversWindowAndPreservesAlphaWhenAlreadyObscured() throws {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let contentView = try XCTUnwrap(window.contentView)
        let controller = MacOSPrivacyScreenController()
        controller.attach(to: window)
        defer { controller.tearDown() }

        controller.apply(.show(animated: false))
        XCTAssertEqual(controller.blurViews.count, 1)
        let blurView = try XCTUnwrap(controller.blurViews[ObjectIdentifier(contentView)])
        XCTAssertTrue(blurView.superview === contentView)
        XCTAssertEqual(blurView.blendingMode, .withinWindow)
        XCTAssertEqual(blurView.state, .active)
        XCTAssertEqual(blurView.alphaValue, 1, accuracy: 0.001)
        XCTAssertTrue(blurView.isBlockingInput)

        controller.updateColorScheme(.dark)
        XCTAssertEqual(blurView.appearance?.name, .darkAqua)
        controller.updateColorScheme(.light)
        XCTAssertEqual(blurView.appearance?.name, .aqua)

        // Transitioning .background -> .inactive while already obscured must not flash alpha back to 0.
        controller.apply(.show(animated: true))
        XCTAssertEqual(blurView.alphaValue, 1, accuracy: 0.001)

        controller.apply(.hide(animated: false))
        XCTAssertTrue(controller.blurViews.isEmpty)
        XCTAssertNil(blurView.superview)

        controller.apply(.show(animated: false))
        XCTAssertEqual(controller.blurViews.count, 1)
        controller.tearDown()
        XCTAssertTrue(controller.blurViews.isEmpty)
    }
    #endif

    #if os(iOS)
    @MainActor
    func testIOSControllerCoversWindowAndPreservesAlphaWhenAlreadyObscured() throws {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
        let controller = IOSPrivacyScreenController()
        controller.attach(to: window)
        defer { controller.tearDown() }

        controller.apply(.show(animated: false))
        let blurView = try XCTUnwrap(controller.blurView)
        XCTAssertTrue(blurView.superview === window)
        XCTAssertEqual(blurView.alpha, 1, accuracy: 0.001)
        XCTAssertFalse(blurView.isOpaque)
        XCTAssertTrue(blurView.isUserInteractionEnabled)

        controller.updateColorScheme(.dark)
        XCTAssertEqual(blurView.overrideUserInterfaceStyle, .dark)
        controller.updateColorScheme(.light)
        XCTAssertEqual(blurView.overrideUserInterfaceStyle, .light)

        // Transitioning .background -> .inactive while already obscured must not flash alpha back to 0.
        controller.apply(.show(animated: true))
        XCTAssertEqual(blurView.alpha, 1, accuracy: 0.001)

        controller.apply(.hide(animated: false))
        XCTAssertNil(controller.blurView)
        XCTAssertNil(blurView.superview)
    }
    #endif
}
