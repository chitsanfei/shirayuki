import SwiftUI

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
            if isSelected {
                Task { await viewModel.refresh() }
            } else {
                Task { await viewModel.selectMode(mode) }
            }
            onModeSelected?(mode)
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
    /// Vertical scrolling and taps keep working because it is simultaneous.
    func homeModeSwipe(onStep: @escaping (Int) -> Void) -> some View {
        simultaneousGesture(
            DragGesture(minimumDistance: 24)
                .onEnded { value in
                    let dx = value.translation.width
                    let dy = value.translation.height
                    guard abs(dx) > 50, abs(dx) > abs(dy) * 1.5 else { return }
                    onStep(dx < 0 ? 1 : -1)
                }
        )
    }
}
