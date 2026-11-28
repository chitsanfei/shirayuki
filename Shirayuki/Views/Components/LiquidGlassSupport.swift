import SwiftUI

/// Compatibility layer around Apple's Liquid Glass and OS 26 safe-area APIs.
/// Uses native `glassEffect`, `GlassEffectContainer`, `safeAreaBar`, and
/// `scrollEdgeEffectStyle` where supported while keeping iOS 17 / macOS 14 /
/// visionOS 2 fallbacks.
nonisolated enum LiquidGlassPlatform {
    static var isSupported: Bool {
        #if os(visionOS)
        return false
        #else
        if #available(iOS 26.0, macOS 26.0, tvOS 26.0, watchOS 26.0, *) {
            return true
        }
        return false
        #endif
    }
}

/// Official Liquid Glass surface variant used across controls.
nonisolated enum AlmaGlassVariant: Equatable, Sendable {
    case regular
    case clear
}

#if !os(visionOS)
@available(iOS 26.0, macOS 26.0, tvOS 26.0, watchOS 26.0, *)
private func resolvedGlass(variant: AlmaGlassVariant, tint: Color?, interactive: Bool) -> Glass {
    var glass: Glass = variant == .clear ? .clear : .regular
    if let tint {
        glass = glass.tint(tint)
    }
    if interactive {
        glass = glass.interactive(true)
    }
    return glass
}
#endif

extension View {
    /// Applies the system Liquid Glass material in a shape. Falls back to the
    /// ultra-thin material (or clear tint for `.clear`) before OS 26 and on visionOS.
    @ViewBuilder
    func almaGlassEffect<S: Shape>(
        in shape: S,
        variant: AlmaGlassVariant = .regular,
        tint: Color? = nil,
        interactive: Bool = false,
        fallbackFill: AnyShapeStyle? = nil,
        fallbackTint: Color? = nil,
        fallbackStroke: Color? = Color.white.opacity(0.18)
    ) -> some View {
        let resolvedFill: AnyShapeStyle = fallbackFill ?? (
            variant == .clear && tint == nil
                ? AnyShapeStyle(Color.clear)
                : AnyShapeStyle(Material.ultraThinMaterial)
        )
        let resolvedTint: Color = fallbackTint ?? (
            variant == .clear ? Color.clear : Color.white.opacity(0.06)
        )
        #if !os(visionOS)
        if #available(iOS 26.0, macOS 26.0, tvOS 26.0, watchOS 26.0, *) {
            glassEffect(
                resolvedGlass(variant: variant, tint: tint, interactive: interactive),
                in: shape
            )
        } else {
            fallbackGlassBackground(
                in: shape,
                fallbackFill: resolvedFill,
                fallbackTint: resolvedTint,
                fallbackStroke: fallbackStroke
            )
        }
        #else
        fallbackGlassBackground(
            in: shape,
            fallbackFill: resolvedFill,
            fallbackTint: resolvedTint,
            fallbackStroke: fallbackStroke
        )
        #endif
    }

    private func fallbackGlassBackground<S: Shape>(
        in shape: S,
        fallbackFill: AnyShapeStyle,
        fallbackTint: Color,
        fallbackStroke: Color?
    ) -> some View {
        background {
            shape
                .fill(fallbackFill)
                .overlay { shape.fill(fallbackTint) }
        }
        .overlay {
            if let fallbackStroke {
                shape.stroke(fallbackStroke, lineWidth: 0.8)
            }
        }
    }

    /// Pins a persistent header in the top safe-area bar on OS 26+ so scrolled
    /// content fades softly beneath it; falls back to `safeAreaInset` earlier.
    @ViewBuilder
    func almaTopBar<Bar: View>(
        isTransparent: Bool = false,
        @ViewBuilder content: () -> Bar
    ) -> some View {
        if #available(iOS 26.0, macOS 26.0, tvOS 26.0, watchOS 26.0, visionOS 26.0, *) {
            #if !os(visionOS)
            safeAreaBar(edge: .top, spacing: 0, content: content)
                .scrollEdgeEffectStyle(isTransparent ? nil : .soft, for: .top)
            #else
            safeAreaBar(edge: .top, spacing: 0, content: content)
            #endif
        } else {
            safeAreaInset(edge: .top, spacing: 0) {
                content()
                    .background {
                        if !isTransparent {
                            AppTabBackground().opacity(0.94)
                        }
                    }
            }
        }
    }

    /// Suppresses automatic scroll-edge blur on full-bleed paging feeds on OS 26+.
    @ViewBuilder
    func almaScrollEdgeEffectHidden() -> some View {
        #if !os(visionOS)
        if #available(iOS 26.0, macOS 26.0, tvOS 26.0, watchOS 26.0, *) {
            scrollEdgeEffectHidden(true, for: .all)
        } else {
            self
        }
        #else
        self
        #endif
    }

    /// Interactive scroll-to-dismiss keyboard on platforms where the modifier exists.
    @ViewBuilder
    func almaScrollDismissesKeyboardInteractively() -> some View {
        #if os(iOS) || os(macOS)
        scrollDismissesKeyboard(.interactively)
        #else
        self
        #endif
    }
}

/// Groups nearby glass shapes so the system can blend them into one material.
struct LiquidGlassGroup<Content: View>: View {
    var spacing: CGFloat
    var content: Content

    init(spacing: CGFloat = 8, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    var body: some View {
        #if !os(visionOS)
        if #available(iOS 26.0, macOS 26.0, tvOS 26.0, watchOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content
            }
        } else {
            content
        }
        #else
        content
        #endif
    }
}