import Combine
import SwiftUI
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
import QuartzCore
#endif

/// Discrete transition command computed from `ScenePhase` changes.
nonisolated enum PrivacyScreenTransition: Equatable, Sendable {
    case show(animated: Bool)
    case hide(animated: Bool)
}

/// Pure policy mapping SwiftUI `ScenePhase` updates to privacy screen transitions.
nonisolated enum PrivacyScreenPolicy {
    static let fadeDuration: TimeInterval = 0.15

    static func initialTransition(for phase: ScenePhase) -> PrivacyScreenTransition {
        switch phase {
        case .background:
            return .show(animated: false)
        case .active, .inactive:
            return .hide(animated: false)
        @unknown default:
            return .hide(animated: false)
        }
    }

    static func transition(from oldPhase: ScenePhase, to newPhase: ScenePhase) -> PrivacyScreenTransition {
        switch newPhase {
        case .active:
            return .hide(animated: oldPhase != .active)
        case .inactive:
            return .show(animated: true)
        case .background:
            return .show(animated: false)
        @unknown default:
            return .show(animated: false)
        }
    }
}

extension View {
    /// Covers the hosting window with a blurred privacy screen while inactive or backgrounded.
    func privacyScreenOverlay() -> some View {
        modifier(PrivacyScreenModifier())
    }
}

private struct PrivacyScreenModifier: ViewModifier {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme

    #if os(iOS)
    @StateObject private var controller = IOSPrivacyScreenController()
    #elseif os(macOS)
    @StateObject private var controller = MacOSPrivacyScreenController()
    #else
    @State private var isObscured = false
    #endif

    @ViewBuilder
    func body(content: Content) -> some View {
        #if os(iOS)
        content
            .background(IOSPrivacyWindowBridge(controller: controller))
            .onAppear {
                controller.updateColorScheme(colorScheme)
                controller.apply(PrivacyScreenPolicy.initialTransition(for: scenePhase))
            }
            .onChange(of: colorScheme) { _, newScheme in
                controller.updateColorScheme(newScheme)
            }
            .onChange(of: scenePhase) { oldPhase, newPhase in
                controller.apply(PrivacyScreenPolicy.transition(from: oldPhase, to: newPhase))
            }
            .onDisappear {
                controller.tearDown()
            }
        #elseif os(macOS)
        content
            .background(MacOSPrivacyWindowBridge(controller: controller))
            .onAppear {
                controller.updateColorScheme(colorScheme)
                controller.apply(PrivacyScreenPolicy.initialTransition(for: scenePhase))
            }
            .onChange(of: colorScheme) { _, newScheme in
                controller.updateColorScheme(newScheme)
            }
            .onChange(of: scenePhase) { oldPhase, newPhase in
                controller.apply(PrivacyScreenPolicy.transition(from: oldPhase, to: newPhase))
            }
            .onDisappear {
                controller.tearDown()
            }
        #elseif os(visionOS)
        if #available(visionOS 1.0, *) {
            swiftUIOverlayContent(content)
        } else {
            content
        }
        #else
        swiftUIOverlayContent(content)
        #endif
    }

    #if !os(iOS) && !os(macOS)
    @ViewBuilder
    private func swiftUIOverlayContent(_ content: Content) -> some View {
        content
            .overlay {
                if isObscured {
                    Rectangle()
                        .fill(.regularMaterial)
                        .ignoresSafeArea()
                        .transition(.opacity)
                        .allowsHitTesting(true)
                        .accessibilityHidden(true)
                }
            }
            .onAppear {
                applySwiftUITransition(PrivacyScreenPolicy.initialTransition(for: scenePhase))
            }
            .onChange(of: scenePhase) { oldPhase, newPhase in
                applySwiftUITransition(PrivacyScreenPolicy.transition(from: oldPhase, to: newPhase))
            }
    }

    private func applySwiftUITransition(_ transition: PrivacyScreenTransition) {
        let targetObscured: Bool
        let animated: Bool
        switch transition {
        case .show(let shouldAnimate):
            targetObscured = true
            animated = shouldAnimate
        case .hide(let shouldAnimate):
            targetObscured = false
            animated = shouldAnimate
        }

        if animated {
            withAnimation(.easeInOut(duration: PrivacyScreenPolicy.fadeDuration)) {
                isObscured = targetObscured
            }
        } else {
            isObscured = targetObscured
        }
    }
    #endif
}

#if os(iOS)
@MainActor
final class IOSPrivacyScreenController: ObservableObject {
    private weak var window: UIWindow?
    private(set) var blurView: UIVisualEffectView?
    private var isObscured = false
    private var colorScheme: ColorScheme = .light
    private var transitionGeneration: UInt64 = 0
    private var pendingTransition: PrivacyScreenTransition?

    private var resolvedInterfaceStyle: UIUserInterfaceStyle {
        colorScheme == .dark ? .dark : .light
    }

    func attach(to newWindow: UIWindow?) {
        guard window !== newWindow else { return }
        removeBlurView()
        window = newWindow
        guard newWindow != nil else { return }
        if let pendingTransition {
            apply(pendingTransition)
        } else if isObscured {
            apply(.show(animated: false))
        }
    }

    func updateColorScheme(_ newScheme: ColorScheme) {
        colorScheme = newScheme
        blurView?.overrideUserInterfaceStyle = resolvedInterfaceStyle
    }

    func apply(_ transition: PrivacyScreenTransition) {
        pendingTransition = transition
        transitionGeneration &+= 1
        let generation = transitionGeneration

        switch transition {
        case .show(let animated):
            isObscured = true
            guard let window else { return }
            let view = ensureBlurView(in: window, initialAlpha: animated ? 0 : 1)
            view.isUserInteractionEnabled = true

            if animated {
                UIView.animate(
                    withDuration: PrivacyScreenPolicy.fadeDuration,
                    delay: 0,
                    options: [.curveEaseInOut, .beginFromCurrentState]
                ) {
                    view.alpha = 1
                }
            } else {
                view.layer.removeAllAnimations()
                view.alpha = 1
            }

        case .hide(let animated):
            isObscured = false
            guard let view = blurView else { return }
            view.isUserInteractionEnabled = false

            if animated {
                UIView.animate(
                    withDuration: PrivacyScreenPolicy.fadeDuration,
                    delay: 0,
                    options: [.curveEaseInOut, .beginFromCurrentState, .allowUserInteraction]
                ) {
                    view.alpha = 0
                } completion: { [weak self] _ in
                    Task { @MainActor [weak self] in
                        guard let self, self.transitionGeneration == generation, !self.isObscured else {
                            return
                        }
                        self.removeBlurView()
                    }
                }
            } else {
                view.layer.removeAllAnimations()
                removeBlurView()
            }
        }
    }

    func tearDown() {
        transitionGeneration &+= 1
        isObscured = false
        pendingTransition = nil
        removeBlurView()
        window = nil
    }

    private func ensureBlurView(in window: UIWindow, initialAlpha: CGFloat) -> UIVisualEffectView {
        if let existing = blurView {
            if existing.superview !== window {
                window.addSubview(existing)
            } else {
                window.bringSubviewToFront(existing)
            }
            existing.frame = window.bounds
            existing.overrideUserInterfaceStyle = resolvedInterfaceStyle
            return existing
        }

        let effect = UIBlurEffect(style: .systemMaterial)
        let view = UIVisualEffectView(effect: effect)
        view.backgroundColor = .clear
        view.isOpaque = false
        view.overrideUserInterfaceStyle = resolvedInterfaceStyle
        view.frame = window.bounds
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.accessibilityElementsHidden = true
        view.alpha = initialAlpha
        window.addSubview(view)
        blurView = view
        return view
    }

    private func removeBlurView() {
        blurView?.removeFromSuperview()
        blurView = nil
    }
}

private struct IOSPrivacyWindowBridge: UIViewRepresentable {
    let controller: IOSPrivacyScreenController

    func makeUIView(context: Context) -> PrivacyWindowObserverUIView {
        let view = PrivacyWindowObserverUIView()
        view.onWindowChange = { [weak controller] window in
            controller?.attach(to: window)
        }
        return view
    }

    func updateUIView(_ uiView: PrivacyWindowObserverUIView, context: Context) {
        uiView.onWindowChange = { [weak controller] window in
            controller?.attach(to: window)
        }
        if uiView.window != nil {
            controller.attach(to: uiView.window)
        }
    }
}

private final class PrivacyWindowObserverUIView: UIView {
    var onWindowChange: ((UIWindow?) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isHidden = true
        isUserInteractionEnabled = false
        backgroundColor = .clear
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        onWindowChange?(window)
    }
}
#elseif os(macOS)
/// `NSVisualEffectView` subclass that can stop blocking pointer input while fading out.
final class PrivacyVisualEffectView: NSVisualEffectView {
    var isBlockingInput = true

    override func hitTest(_ point: NSPoint) -> NSView? {
        isBlockingInput ? self : nil
    }
}

@MainActor
final class MacOSPrivacyScreenController: ObservableObject {
    private weak var window: NSWindow?
    private(set) var blurViews: [ObjectIdentifier: PrivacyVisualEffectView] = [:]
    private var isObscured = false
    private var colorScheme: ColorScheme = .light
    private var transitionGeneration: UInt64 = 0
    private var pendingTransition: PrivacyScreenTransition?

    private var resolvedAppearance: NSAppearance? {
        NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)
    }

    private var targetContainers: [NSView] {
        guard let window else { return [] }
        var containers: [NSView] = []
        var seen: Set<ObjectIdentifier> = []

        if let contentView = window.contentView {
            let id = ObjectIdentifier(contentView)
            if seen.insert(id).inserted {
                containers.append(contentView)
            }
        }
        for sheet in window.sheets {
            if let sheetContentView = sheet.contentView {
                let id = ObjectIdentifier(sheetContentView)
                if seen.insert(id).inserted {
                    containers.append(sheetContentView)
                }
            }
        }
        return containers
    }

    func attach(to newWindow: NSWindow?) {
        guard window !== newWindow else { return }
        removeAllBlurViews()
        window = newWindow
        guard newWindow != nil else { return }
        if let pendingTransition {
            apply(pendingTransition)
        } else if isObscured {
            apply(.show(animated: false))
        }
    }

    func updateColorScheme(_ newScheme: ColorScheme) {
        colorScheme = newScheme
        let appearance = resolvedAppearance
        for view in blurViews.values {
            view.appearance = appearance
        }
    }

    func apply(_ transition: PrivacyScreenTransition) {
        pendingTransition = transition
        transitionGeneration &+= 1
        let generation = transitionGeneration

        switch transition {
        case .show(let animated):
            isObscured = true
            let containers = targetContainers
            pruneDetachedViews(keeping: Set(containers.map(ObjectIdentifier.init)))
            guard !containers.isEmpty else { return }

            for container in containers {
                let view = ensureBlurView(in: container, initialAlpha: animated ? 0 : 1)
                view.isBlockingInput = true
            }

            let activeViews = Array(blurViews.values)
            if animated {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = PrivacyScreenPolicy.fadeDuration
                    context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    context.allowsImplicitAnimation = true
                    for view in activeViews {
                        view.animator().alphaValue = 1
                    }
                }
            } else {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0
                    context.allowsImplicitAnimation = false
                    for view in activeViews {
                        view.layer?.removeAllAnimations()
                        view.alphaValue = 1
                    }
                }
            }

        case .hide(let animated):
            isObscured = false
            let activeViews = Array(blurViews.values)
            guard !activeViews.isEmpty else { return }

            for view in activeViews {
                view.isBlockingInput = false
            }

            if animated {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = PrivacyScreenPolicy.fadeDuration
                    context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    context.allowsImplicitAnimation = true
                    for view in activeViews {
                        view.animator().alphaValue = 0
                    }
                } completionHandler: { [weak self] in
                    Task { @MainActor [weak self] in
                        guard let self, self.transitionGeneration == generation, !self.isObscured else {
                            return
                        }
                        self.removeAllBlurViews()
                    }
                }
            } else {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0
                    context.allowsImplicitAnimation = false
                    for view in activeViews {
                        view.layer?.removeAllAnimations()
                    }
                }
                removeAllBlurViews()
            }
        }
    }

    func tearDown() {
        transitionGeneration &+= 1
        isObscured = false
        pendingTransition = nil
        removeAllBlurViews()
        window = nil
    }

    private func ensureBlurView(in container: NSView, initialAlpha: CGFloat) -> PrivacyVisualEffectView {
        let key = ObjectIdentifier(container)
        if let existing = blurViews[key] {
            container.addSubview(existing, positioned: .above, relativeTo: nil)
            existing.frame = container.bounds
            existing.appearance = resolvedAppearance
            return existing
        }

        let view = PrivacyVisualEffectView(frame: container.bounds)
        view.autoresizingMask = [.width, .height]
        view.material = .hudWindow
        view.blendingMode = .withinWindow
        view.state = .active
        view.wantsLayer = true
        view.appearance = resolvedAppearance
        view.setAccessibilityElement(false)
        view.alphaValue = initialAlpha
        container.addSubview(view, positioned: .above, relativeTo: nil)
        blurViews[key] = view
        return view
    }

    private func pruneDetachedViews(keeping validKeys: Set<ObjectIdentifier>) {
        for (key, view) in blurViews where !validKeys.contains(key) || view.superview == nil {
            view.removeFromSuperview()
            blurViews.removeValue(forKey: key)
        }
    }

    private func removeAllBlurViews() {
        for view in blurViews.values {
            view.removeFromSuperview()
        }
        blurViews.removeAll()
    }
}

private struct MacOSPrivacyWindowBridge: NSViewRepresentable {
    let controller: MacOSPrivacyScreenController

    func makeNSView(context: Context) -> PrivacyWindowObserverNSView {
        let view = PrivacyWindowObserverNSView()
        view.onWindowChange = { [weak controller] window in
            controller?.attach(to: window)
        }
        return view
    }

    func updateNSView(_ nsView: PrivacyWindowObserverNSView, context: Context) {
        nsView.onWindowChange = { [weak controller] window in
            controller?.attach(to: window)
        }
        if nsView.window != nil {
            controller.attach(to: nsView.window)
        }
    }
}

private final class PrivacyWindowObserverNSView: NSView {
    var onWindowChange: ((NSWindow?) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onWindowChange?(window)
    }
}
#endif
