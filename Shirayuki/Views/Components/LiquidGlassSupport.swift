import SwiftUI

/// Small compatibility layer around Apple's Liquid Glass APIs. On iOS/macOS 26
/// and later it forwards to `glassEffect` / `GlassEffectContainer`; older
/// systems keep the previous material fallback so the app still supports
/// iOS 17 and macOS 14.
nonisolated enum LiquidGlassPlatform {
    static var isSupported: Bool {
        if #available(iOS 26.0, macOS 26.0, *) {
            return true
        }
        return false
    }
}

@available(iOS 26.0, macOS 26.0, *)
private func resolvedGlass(tint: Color?, interactive: Bool) -> Glass {
    var glass = Glass.regular
    if let tint {
        glass = glass.tint(tint)
    }
    if interactive {
        glass = glass.interactive(true)
    }
    return glass
}

extension View {
    /// Applies the system Liquid Glass material in a shape. Falls back to the
    /// previous ultra-thin material treatment before OS 26.
    @ViewBuilder
    func almaGlassEffect<S: Shape>(
        in shape: S,
        tint: Color? = nil,
        interactive: Bool = false,
        fallbackFill: AnyShapeStyle = AnyShapeStyle(Material.ultraThinMaterial),
        fallbackTint: Color = Color.white.opacity(0.06),
        fallbackStroke: Color? = Color.white.opacity(0.18)
    ) -> some View {
        if #available(iOS 26.0, macOS 26.0, *) {
            glassEffect(resolvedGlass(tint: tint, interactive: interactive), in: shape)
        } else {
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
        if #available(iOS 26.0, macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content
            }
        } else {
            content
        }
    }
}