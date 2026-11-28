import Foundation

/// The three primary destinations of the app.
///
/// The shell follows Apple's Liquid Glass direction: content stays edge to edge
/// while a floating glass tab bar switches between the feed, the Agent
/// conversation, and the account surface.
enum AppTab: String, CaseIterable, Identifiable {
    case home
    case chat
    case profile

    var id: String { rawValue }

    var title: String {
        AppLocalization.text(titleKey)
    }

    private var titleKey: String {
        switch self {
        case .home: return "tab.home"
        case .chat: return "tab.chat"
        case .profile: return "tab.profile"
        }
    }

    var icon: String {
        switch self {
        case .home: return "house"
        case .chat: return "sparkles"
        case .profile: return "person.crop.circle"
        }
    }

    var selectedIcon: String {
        switch self {
        case .home: return "house.fill"
        case .chat: return "sparkles"
        case .profile: return "person.crop.circle.fill"
        }
    }

    /// Index used by the glass tab bar's matched geometry selection.
    var order: Int {
        switch self {
        case .home: return 0
        case .chat: return 1
        case .profile: return 2
        }
    }
}