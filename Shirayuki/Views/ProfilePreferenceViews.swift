import SwiftUI

/// Image-quality picker opened from 我的. Previously this was a Menu that
/// expanded over the whole preferences card; a dedicated page keeps the list
/// stable and gives the current choice a clear checkmark.
struct ImageQualitySettingsView: View {
    @ObservedObject private var store = AppImageQualityStore.shared
    @ObservedObject private var localization = AppLocalization.shared

    var body: some View {
        List {
            Section {
                ForEach(AppImageQuality.allCases) { quality in
                    Button {
                        store.setImageQuality(quality)
                    } label: {
                        HStack(spacing: 12) {
                            Text(quality.displayName)
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(.primary)
                            Spacer()
                            if store.imageQuality == quality {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 14, weight: .bold))
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("imageQuality-\(quality.rawValue)")
                }
            } footer: {
                Text(localization.text("profile.imageQuality.subtitle"))
                    .font(.footnote)
            }
        }
        .navigationTitle(localization.text("settings.imageQuality"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        #endif
    }
}

/// A small menu page so "阅读与外观" goes to the relevant settings instead of
/// the general Settings home.
struct ReadingAppearanceMenuView: View {
    @StateObject private var viewModel = SettingsViewModel()
    @ObservedObject private var localization = AppLocalization.shared

    var body: some View {
        Form {
            Section {
                NavigationLink {
                    ReadingSettingsView(viewModel: viewModel)
                } label: {
                    SettingsCategoryRow(
                        icon: "book.pages.fill",
                        title: localization.text("settings.reading"),
                        subtitle: localization.text("settings.reading.subtitle")
                    )
                }

                NavigationLink {
                    AppearanceSettingsView(viewModel: viewModel)
                } label: {
                    SettingsCategoryRow(
                        icon: "paintbrush.fill",
                        title: localization.text("settings.appearance"),
                        subtitle: localization.text("settings.appearance.subtitle")
                    )
                }
            }
        }
        .navigationTitle(localization.text("profile.reading"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        #endif
    }
}
