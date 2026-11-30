import SwiftUI

/// Shared header for the three root tabs. Keeps the icon, title, subtitle,
/// typography, and action placement identical across 首页 / 对话 / 我的.
struct AppTabHeader<Trailing: View>: View {
    enum Style {
        case overlay
        case standard
    }

    let tab: AppTab
    let title: String?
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
        title: String? = nil,
        subtitle: String,
        style: Style = .standard,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.tab = tab
        self.title = title
        self.subtitle = subtitle
        self.style = style
        self.trailing = trailing()
    }

    var body: some View {
        HStack(spacing: 12) {
            iconBadge

            VStack(alignment: .leading, spacing: 1) {
                Text(title ?? tab.title)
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
        .frame(
            height: isCompactHeight
                ? AppIconTokens.compactHeaderRowHeight
                : AppIconTokens.headerRowHeight
        )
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
        Image(brandImage)
            .resizable()
            .scaledToFit()
            .frame(width: AppIconTokens.headerBrandSize, height: AppIconTokens.headerBrandSize)
            .background(Color.clear)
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