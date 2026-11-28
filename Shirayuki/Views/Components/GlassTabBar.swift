import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Shared geometry so content can sit above the floating glass bar.
enum GlassTabBarMetrics {
    static let barHeight: CGFloat = 62
    static let bottomMargin: CGFloat = 10
    static let reservedHeight: CGFloat = barHeight + bottomMargin
}

private struct GlassTabBarReservedHeightKey: EnvironmentKey {
    static let defaultValue: CGFloat = GlassTabBarMetrics.reservedHeight
}

extension EnvironmentValues {
    /// Height reserved at the bottom for the floating tab bar. The shell sets
    /// this to zero while the keyboard is visible so composers can hug it.
    var glassTabBarReservedHeight: CGFloat {
        get { self[GlassTabBarReservedHeightKey.self] }
        set { self[GlassTabBarReservedHeightKey.self] = newValue }
    }
}

/// A floating Liquid Glass tab bar with a sliding selection capsule.
struct GlassTabBar: View {
    @Binding var selection: AppTab
    @Environment(\.colorScheme) private var colorScheme
    @Namespace private var selectionNamespace

    var body: some View {
        HStack(spacing: 2) {
            ForEach(AppTab.allCases) { tab in
                tabButton(tab)
            }
        }
        .padding(6)
        .frame(height: GlassTabBarMetrics.barHeight)
        .background {
            Capsule(style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay {
                    Capsule(style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(colorScheme == .dark ? 0.10 : 0.30),
                                    Color.white.opacity(0.02)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                }
        }
        .overlay {
            Capsule(style: .continuous)
                .stroke(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(colorScheme == .dark ? 0.24 : 0.65),
                            Color.white.opacity(0.08)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.8
                )
        }
        .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.42 : 0.16), radius: 22, x: 0, y: 10)
        .shadow(color: Color.black.opacity(0.08), radius: 2, x: 0, y: 1)
        .padding(.horizontal, 22)
        .padding(.bottom, GlassTabBarMetrics.bottomMargin)
        .animation(.spring(response: 0.34, dampingFraction: 0.78), value: selection)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("glassTabBar")
    }

    private func tabButton(_ tab: AppTab) -> some View {
        let isSelected = selection == tab
        return Button {
            guard selection != tab else { return }
            #if os(iOS)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            #endif
            selection = tab
        } label: {
            ZStack {
                if isSelected {
                    Capsule(style: .continuous)
                        .fill(Color.accentColor.opacity(colorScheme == .dark ? 0.24 : 0.14))
                        .overlay {
                            Capsule(style: .continuous)
                                .stroke(Color.accentColor.opacity(0.22), lineWidth: 0.8)
                        }
                        .matchedGeometryEffect(id: "selectedTab", in: selectionNamespace)
                }

                VStack(spacing: 3) {
                    Image(systemName: isSelected ? tab.selectedIcon : tab.icon)
                        .font(.system(size: 17, weight: isSelected ? .semibold : .medium))
                        .symbolRenderingMode(.hierarchical)
                    Text(tab.title)
                        .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium, design: .rounded))
                }
                .foregroundStyle(isSelected ? Color.primary : Color.secondary)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 50)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tab.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("glassTabBar.\(tab.rawValue)")
    }
}
// MARK: - Keyboard observation

private struct KeyboardVisibilityObserver: ViewModifier {
    @Binding var isVisible: Bool

    func body(content: Content) -> some View {
        #if os(iOS)
        content
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                isVisible = true
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                isVisible = false
            }
        #else
        content
        #endif
    }
}

extension View {
    /// Hides the floating tab bar while the software keyboard is up.
    func observeKeyboardVisibility(_ isVisible: Binding<Bool>) -> some View {
        modifier(KeyboardVisibilityObserver(isVisible: isVisible))
    }
}
