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
    let onShowCategories: () -> Void
    let onShowMemory: () -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LiquidGlassGroup(spacing: 8) {
                HStack(spacing: 8) {
                    ForEach(HomeDisplayMode.allCases) { mode in
                        modeChip(mode)
                    }
                    utilityChip(
                        systemImage: "square.grid.2x2",
                        title: localization.text("tab.categories"),
                        isActive: false,
                        action: onShowCategories
                    )
                    utilityChip(
                        systemImage: "brain.head.profile",
                        title: localization.text("profile.memory"),
                        isActive: memory.hasProfile,
                        action: onShowMemory
                    )
                    if viewModel.isLoading {
                        ProgressView()
                            .controlSize(.small)
                            .tint(style == .immersive ? .white : Color.accentColor)
                            .padding(.leading, 4)
                    }
                }
            }
            .padding(.horizontal, style == .immersive ? 18 : 16)
            .padding(.vertical, 1)
        }
        .scrollClipDisabled()
    }

    private func modeChip(_ mode: HomeDisplayMode) -> some View {
        let isSelected = viewModel.selectedMode == mode
        return Button {
            if isSelected {
                Task { await viewModel.refresh() }
            } else {
                Task { await viewModel.selectMode(mode) }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: mode.systemImage)
                    .font(.system(size: 12, weight: .semibold))
                Text(mode.displayName)
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .lineLimit(1)
            }
            .foregroundStyle(chipForeground(isSelected: isSelected))
            .padding(.horizontal, 14)
            .padding(.vertical, 7.5)
            .almaGlassEffect(
                in: Capsule(style: .continuous),
                tint: isSelected ? Color.accentColor.opacity(0.88) : nil,
                interactive: true,
                fallbackFill: isSelected
                    ? AnyShapeStyle(Color.accentColor.opacity(0.90))
                    : AnyShapeStyle(Material.ultraThinMaterial),
                fallbackTint: isSelected
                    ? Color.clear
                    : Color.black.opacity(style == .immersive ? 0.30 : 0.0),
                fallbackStroke: isSelected
                    ? Color.white.opacity(0.28)
                    : Color.white.opacity(style == .immersive ? 0.24 : 0.18)
            )
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func utilityChip(
        systemImage: String,
        title: String,
        isActive: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(isActive ? Color.accentColor : chipForeground(isSelected: false))
                Text(title)
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .lineLimit(1)
            }
            .foregroundStyle(chipForeground(isSelected: false))
            .padding(.horizontal, 13)
            .padding(.vertical, 7.5)
            .almaGlassEffect(
                in: Capsule(style: .continuous),
                tint: isActive ? Color.accentColor.opacity(0.32) : nil,
                interactive: true,
                fallbackFill: AnyShapeStyle(Material.ultraThinMaterial),
                fallbackTint: Color.black.opacity(style == .immersive ? 0.30 : 0.0),
                fallbackStroke: isActive
                    ? Color.accentColor.opacity(0.75)
                    : Color.white.opacity(style == .immersive ? 0.24 : 0.18)
            )
        }
        .buttonStyle(.plain)
    }

    private func chipForeground(isSelected: Bool) -> Color {
        if isSelected { return .white }
        return style == .immersive ? .white : .primary
    }
}