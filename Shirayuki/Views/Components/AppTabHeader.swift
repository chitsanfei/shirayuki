import SwiftUI

/// Shared header for the three root tabs. Keeps the icon, title, subtitle,
/// typography, and action placement identical across 首页 / 对话 / 我的.
struct AppTabHeader<Trailing: View>: View {
    enum Style {
        case overlay
        case standard
    }

    let tab: AppTab
    let subtitle: String
    var style: Style
    var trailing: Trailing

    init(
        tab: AppTab,
        subtitle: String,
        style: Style = .standard,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.tab = tab
        self.subtitle = subtitle
        self.style = style
        self.trailing = trailing()
    }

    var body: some View {
        HStack(spacing: 12) {
            iconBadge

            VStack(alignment: .leading, spacing: 1) {
                Text(tab.title)
                    .font(.system(size: 27, weight: .bold, design: .rounded))
                    .foregroundStyle(titleColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text(subtitle)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(subtitleColor)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            trailing
        }
        .frame(height: 56)
        .padding(.top, 2)
        .padding(.bottom, 8)
        .shadow(
            color: style == .overlay ? Color.black.opacity(0.45) : .clear,
            radius: 8,
            y: 2
        )
    }

    private var iconBadge: some View {
        ZStack {
            Circle()
                .fill(
                    LinearGradient(
                        colors: [
                            Color.accentColor.opacity(0.92),
                            Color(red: 0.98, green: 0.55, blue: 0.72).opacity(0.78)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            Image(icon)
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: 20, height: 20)
                .foregroundStyle(.white)
        }
        .frame(width: 44, height: 44)
        .overlay {
            Circle().stroke(Color.white.opacity(style == .overlay ? 0.34 : 0.24), lineWidth: 0.8)
        }
        .shadow(color: .black.opacity(0.16), radius: 8, y: 3)
    }

    private var icon: String {
        switch tab {
        case .home: return "KubaiHome"
        case .chat: return "KubaiChat"
        case .profile: return "KubaiProfile"
        }
    }

    private var titleColor: Color {
        style == .overlay ? .white : .primary
    }

    private var subtitleColor: Color {
        style == .overlay ? Color.white.opacity(0.72) : .secondary
    }
}