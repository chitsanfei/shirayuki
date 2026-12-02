import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Shared mode rail used by the recommended feed (over artwork) and by the
/// legacy chart grids. Category and Memory live after the modes, with
/// Category deliberately before Memory.
struct HomeModeSelector: View {
    enum Style {
        case immersive
        case standard
    }

    @ObservedObject var viewModel: HomeViewModel
    @ObservedObject private var localization = AppLocalization.shared
    @ObservedObject private var memory = UserMemoryStore.shared
    var style: Style = .standard
    var isCategoriesActive: Bool = false
    let onShowCategories: () -> Void
    let onShowMemory: () -> Void
    var onModeSelected: ((HomeDisplayMode) -> Void)? = nil

    private var activeChipID: String {
        isCategoriesActive ? "utility.categories" : "mode.\(viewModel.selectedMode.rawValue)"
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LiquidGlassGroup(spacing: 8) {
                    HStack(spacing: 8) {
                        ForEach(HomeDisplayMode.allCases) { mode in
                            modeChip(mode)
                                .id("mode.\(mode.rawValue)")
                        }
                        utilityChip(
                            systemImage: "square.grid.2x2",
                            title: localization.text("tab.categories"),
                            isActive: isCategoriesActive,
                            accessibilityID: "homeModeChip.categories",
                            action: onShowCategories
                        )
                        .id("utility.categories")
                        utilityChip(
                            systemImage: "brain.head.profile",
                            title: localization.text("profile.memory"),
                            isActive: memory.hasProfile,
                            accessibilityID: "homeModeChip.memory",
                            action: onShowMemory
                        )
                        .id("utility.memory")
                        if viewModel.isLoading {
                            ProgressView()
                                .controlSize(.small)
                                .tint(style == .immersive ? .white : Color.almaMint)
                                .padding(.leading, 4)
                        }
                    }
                    .fixedSize(horizontal: true, vertical: false)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .scrollClipDisabled()
            .accessibilityIdentifier("homeModeSelector")
            .onAppear {
                proxy.scrollTo(activeChipID, anchor: .center)
            }
            .onChange(of: activeChipID) { _, newID in
                withAnimation(.easeInOut(duration: 0.22)) {
                    proxy.scrollTo(newID, anchor: .center)
                }
            }
        }
    }

    private func modeChip(_ mode: HomeDisplayMode) -> some View {
        let isSelected = !isCategoriesActive && viewModel.selectedMode == mode
        return Button {
            if let onModeSelected {
                onModeSelected(mode)
            } else if isSelected {
                Task { await viewModel.refresh() }
            } else {
                Task { await viewModel.selectMode(mode) }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: mode.systemImage)
                    .font(.system(size: AppIconTokens.chipSymbolSize, weight: .semibold))
                Text(mode.displayName)
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(chipForeground(isSelected: isSelected))
            .padding(.horizontal, 14)
            .padding(.vertical, 7.5)
            .almaGlassEffect(
                in: Capsule(style: .continuous),
                variant: isSelected ? .regular : .clear,
                tint: isSelected ? Color.almaMint.opacity(0.88) : nil,
                interactive: true,
                fallbackFill: isSelected
                    ? AnyShapeStyle(Color.almaMint.opacity(0.92))
                    : AnyShapeStyle(Color.clear),
                fallbackTint: .clear,
                fallbackStroke: isSelected
                    ? Color.white.opacity(0.28)
                    : (style == .immersive ? Color.white.opacity(0.26) : Color.primary.opacity(0.14))
            )
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("homeModeChip.\(mode.rawValue)")
    }

    private func utilityChip(
        systemImage: String,
        title: String,
        isActive: Bool,
        accessibilityID: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(.system(size: AppIconTokens.chipSymbolSize, weight: .semibold))
                    .foregroundStyle(isActive ? Color.almaMint : chipForeground(isSelected: false))
                Text(title)
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(chipForeground(isSelected: false))
            .padding(.horizontal, 13)
            .padding(.vertical, 7.5)
            .almaGlassEffect(
                in: Capsule(style: .continuous),
                variant: .clear,
                tint: isActive ? Color.almaMint.opacity(0.28) : nil,
                interactive: true,
                fallbackFill: AnyShapeStyle(Color.clear),
                fallbackTint: isActive ? Color.almaMint.opacity(0.16) : .clear,
                fallbackStroke: isActive
                    ? Color.almaMint.opacity(0.75)
                    : (style == .immersive ? Color.white.opacity(0.26) : Color.primary.opacity(0.14))
            )
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(accessibilityID)
    }

    private func chipForeground(isSelected: Bool) -> Color {
        if isSelected { return .white }
        return style == .immersive ? .white : .primary
    }
}
/// Unified 首页 header used by the recommended feed, the legacy grids, and the
/// inline category page. The title row and mode rail stay in the same place.
struct HomeHeaderBlock: View {
    @ObservedObject var viewModel: HomeViewModel
    @ObservedObject private var localization = AppLocalization.shared
    #if os(iOS) || os(visionOS)
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    #endif

    var style: HomeModeSelector.Style = .standard
    var isCategoriesActive: Bool = false
    let onSearch: () -> Void
    let onShowCategories: () -> Void
    let onShowMemory: () -> Void
    var onModeSelected: ((HomeDisplayMode) -> Void)? = nil

    private var isCompactHeight: Bool {
        #if os(iOS) || os(visionOS)
        verticalSizeClass == .compact
        #else
        false
        #endif
    }

    var body: some View {
        VStack(spacing: isCompactHeight ? 6 : 10) {
            AppTabHeader(
                tab: .home,
                subtitle: localization.text("home.header.subtitle"),
                style: style == .immersive ? .overlay : .standard
            ) {
                LiquidGlassGroup(spacing: 10) {
                    GlassIconButton(
                        systemImage: "magnifyingglass",
                        assetName: "KubaiSearch",
                        size: AppIconTokens.headerActionButtonSize,
                        tint: style == .immersive ? .white : .primary,
                        fallbackTint: .clear,
                        fallbackStroke: style == .immersive
                            ? Color.white.opacity(0.26)
                            : nil
                    ) {
                        onSearch()
                    }
                    .accessibilityLabel(localization.text("tab.search"))
                    .accessibilityIdentifier("homeSearchButton")
                }
            }
            .padding(.horizontal, 18)

            HomeModeSelector(
                viewModel: viewModel,
                style: style,
                isCategoriesActive: isCategoriesActive,
                onShowCategories: onShowCategories,
                onShowMemory: onShowMemory,
                onModeSelected: onModeSelected
            )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("homeHeaderBlock")
    }
}

extension View {
    /// Horizontal swipe used by the home content to step the top mode rail.
    /// Uses axis-locked gesture coordination on iOS so horizontal mode swipes
    /// fail vertical paging instead of moving both axes simultaneously.
    @ViewBuilder
    func homeModeSwipe(onStep: @escaping (Int) -> Void) -> some View {
        #if os(iOS)
        background(HomeModeSwipeInstaller(onStep: onStep))
        #else
        modifier(HomeModeAxisLockedSwipeModifier(onStep: onStep))
        #endif
    }
}

#if os(iOS)
private struct HomeModeSwipeInstaller: UIViewRepresentable {
    let onStep: (Int) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onStep: onStep)
    }

    func makeUIView(context: Context) -> HomeModeSwipeProbeView {
        let view = HomeModeSwipeProbeView()
        view.coordinator = context.coordinator
        return view
    }

    func updateUIView(_ uiView: HomeModeSwipeProbeView, context: Context) {
        context.coordinator.onStep = onStep
        uiView.coordinator = context.coordinator
        uiView.attachIfNeeded()
    }

    static func dismantleUIView(_ uiView: HomeModeSwipeProbeView, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class HomeModeSwipeProbeView: UIView {
        weak var coordinator: Coordinator?

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            backgroundColor = .clear
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil {
                coordinator?.detach()
            } else {
                attachIfNeeded()
            }
        }

        func attachIfNeeded() {
            guard window != nil else { return }
            coordinator?.attach(from: self)
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var onStep: (Int) -> Void
        private weak var attachedView: UIView?
        private var panRecognizer: UIPanGestureRecognizer?

        init(onStep: @escaping (Int) -> Void) {
            self.onStep = onStep
        }

        func attach(from probeView: UIView) {
            guard let targetView = Self.resolveTargetView(from: probeView) else { return }
            if attachedView === targetView, panRecognizer?.view === targetView {
                return
            }
            detach()

            let recognizer = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
            recognizer.maximumNumberOfTouches = 1
            recognizer.delegate = self
            targetView.addGestureRecognizer(recognizer)
            attachedView = targetView
            panRecognizer = recognizer
        }

        func detach() {
            if let recognizer = panRecognizer, let view = recognizer.view {
                view.removeGestureRecognizer(recognizer)
            }
            panRecognizer = nil
            attachedView = nil
        }

        @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
            guard recognizer.state == .ended, let view = recognizer.view else { return }
            let translation = recognizer.translation(in: view)
            let velocity = recognizer.velocity(in: view)
            guard abs(translation.x) > abs(translation.y) * 1.35 else { return }
            guard abs(translation.x) > 50 || abs(velocity.x) > 380 else { return }
            onStep(translation.x < 0 ? 1 : -1)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            var current = touch.view
            while let view = current {
                if let scrollView = view as? UIScrollView,
                   scrollView !== attachedView,
                   scrollView.contentSize.width > scrollView.bounds.width + 1,
                   scrollView.contentSize.height <= scrollView.bounds.height + 1 {
                    return false
                }
                if view is UIControl {
                    return false
                }
                current = view.superview
            }
            return true
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer,
                  let view = pan.view else { return false }
            let translation = pan.translation(in: view)
            let velocity = pan.velocity(in: view)
            let absTX = abs(translation.x)
            let absTY = abs(translation.y)
            if absTX > 1 || absTY > 1 {
                return absTX > absTY * 1.35
            }
            return abs(velocity.x) > abs(velocity.y) * 1.35 && abs(velocity.x) > 0
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            false
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            guard let targetScrollView = attachedView as? UIScrollView,
                  otherGestureRecognizer is UIPanGestureRecognizer,
                  !(otherGestureRecognizer is UIScreenEdgePanGestureRecognizer),
                  otherGestureRecognizer.view === targetScrollView else {
                return false
            }
            return true
        }

        private static func resolveTargetView(from probeView: UIView) -> UIView? {
            var ancestor = probeView.superview
            for _ in 0..<5 {
                guard let current = ancestor else { break }
                if let scrollView = current as? UIScrollView, isVerticalScrollView(scrollView) {
                    return scrollView
                }
                if let descendantScroll = findVerticalScrollView(in: current, maxDepth: 3) {
                    return descendantScroll
                }
                ancestor = current.superview
            }
            return probeView.superview
        }

        private static func findVerticalScrollView(in root: UIView, maxDepth: Int) -> UIScrollView? {
            guard maxDepth >= 0 else { return nil }
            for subview in root.subviews {
                if let scrollView = subview as? UIScrollView, isVerticalScrollView(scrollView) {
                    return scrollView
                }
                if let nested = findVerticalScrollView(in: subview, maxDepth: maxDepth - 1) {
                    return nested
                }
            }
            return nil
        }

        private static func isVerticalScrollView(_ scrollView: UIScrollView) -> Bool {
            let isHorizontalOnly = scrollView.contentSize.width > scrollView.bounds.width + 1
                && scrollView.contentSize.height <= scrollView.bounds.height + 1
            return !isHorizontalOnly
        }
    }
}
#else
private struct HomeModeAxisLockedSwipeModifier: ViewModifier {
    let onStep: (Int) -> Void
    @State private var lockedAxis: Axis?

    func body(content: Content) -> some View {
        content.simultaneousGesture(
            DragGesture(minimumDistance: 24)
                .onChanged { value in
                    guard lockedAxis == nil else { return }
                    let dx = abs(value.translation.width)
                    let dy = abs(value.translation.height)
                    guard max(dx, dy) >= 12 else { return }
                    lockedAxis = dx > dy * 1.35 ? .horizontal : .vertical
                }
                .onEnded { value in
                    let axis = lockedAxis
                    lockedAxis = nil
                    let dx = value.translation.width
                    let dy = value.translation.height
                    guard axis == .horizontal, abs(dx) > 50, abs(dx) > abs(dy) * 1.5 else { return }
                    onStep(dx < 0 ? 1 : -1)
                }
        )
    }
}
#endif
