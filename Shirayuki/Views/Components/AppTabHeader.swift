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
    #if os(iOS) || os(visionOS)
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    #endif

    private var isCompactHeight: Bool {
        #if os(iOS) || os(visionOS)
        verticalSizeClass == .compact
        #else
        false
        #endif
    }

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
                    .font(.system(size: isCompactHeight ? 22 : 27, weight: .bold, design: .rounded))
                    .foregroundStyle(titleColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text(subtitle)
                    .font(.system(size: isCompactHeight ? 10.5 : 11.5, weight: .medium))
                    .foregroundStyle(subtitleColor)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            trailing
        }
        .frame(maxWidth: .infinity)
        .frame(height: isCompactHeight ? 46 : 56)
        .padding(.top, 2)
        .padding(.bottom, isCompactHeight ? 4 : 6)
        .shadow(
            color: style == .overlay ? Color.black.opacity(0.45) : .clear,
            radius: 8,
            y: 2
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("appTabHeader.\(tab.rawValue)")
    }

    private var iconBadge: some View {
        let side: CGFloat = isCompactHeight ? 38 : 44
        let radius: CGFloat = isCompactHeight ? 11 : 13
        return Image(brandImage)
            .resizable()
            .scaledToFill()
            .frame(width: side, height: side)
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .stroke(
                        Color.almaMintSoft.opacity(style == .overlay ? 0.82 : 0.62),
                        lineWidth: 1
                    )
            }
            .shadow(color: .black.opacity(0.16), radius: 8, y: 3)
            .accessibilityHidden(true)
    }

    private var brandImage: String {
        switch tab {
        case .home: return "BrandTabHome"
        case .chat: return "BrandTabChat"
        case .profile: return "BrandTabProfile"
        }
    }

    private var titleColor: Color {
        style == .overlay ? .white : .primary
    }

    private var subtitleColor: Color {
        style == .overlay ? Color.white.opacity(0.72) : .secondary
    }
}