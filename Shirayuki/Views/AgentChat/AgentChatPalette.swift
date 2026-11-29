import SwiftUI

/// Single color token source for the iMessage-style Yuki conversation UI.
/// Outgoing accents trace directly to `Color.almaMint`.
enum AgentChatPalette {
    static let outgoingBubbleFill = Color.almaMint
    static let outgoingBubbleForeground = Color.white

    static func incomingBubbleFill(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? Color(red: 0.173, green: 0.173, blue: 0.180)
            : Color(red: 0.914, green: 0.914, blue: 0.922)
    }

    static let incomingBubbleForeground = Color.primary

    static func incomingCardSurface(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? Color.white.opacity(0.08)
            : Color.black.opacity(0.05)
    }

    static func thumbnailBorder(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? Color.white.opacity(0.14)
            : Color.black.opacity(0.08)
    }

    static func typingDotFill(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? Color.white.opacity(0.85)
            : Color.black.opacity(0.48)
    }

    static func sendButtonFill(isEnabled: Bool, colorScheme: ColorScheme) -> Color {
        if isEnabled {
            return Color.almaMint
        }
        return Color.secondary.opacity(colorScheme == .dark ? 0.34 : 0.24)
    }

    static func composerFieldFill(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? Color(red: 0.12, green: 0.12, blue: 0.13)
            : Color.white.opacity(0.92)
    }

    static func composerFieldStroke(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? Color.white.opacity(0.16)
            : Color.black.opacity(0.10)
    }
}
