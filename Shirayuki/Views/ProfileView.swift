import SwiftUI

/// The "Mine" surface: account identity, saved content, preferences, memory,
/// and session controls, all in floating glass groups.
struct ProfileView: View {
    @StateObject private var viewModel = ProfileViewModel()
    @ObservedObject private var localization = AppLocalization.shared
    @ObservedObject private var preferences = FeedPreferenceStore.shared
    @ObservedObject private var memory = UserMemoryStore.shared
    @ObservedObject private var imageQualityStore = AppImageQualityStore.shared
    @Environment(\.glassTabBarReservedHeight) private var tabBarReserved
    @State private var showSettings = false
    @State private var showLogoutConfirmation = false
    @State private var showMemorySheet = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                topBar
                    .padding(.horizontal, 18)

                ScrollView {
                    VStack(spacing: 16) {
                        if let user = viewModel.userProfile {
                            profileHeader(user: user)
                            statsRow(user: user)
                        } else if viewModel.isLoading {
                            GlassCard(cornerRadius: 28, padding: 24) {
                                HStack(spacing: 12) {
                                    ProgressView()
                                    Text(localization.text("startup.loadingProfile"))
                                        .font(.system(size: 14, weight: .medium))
                                        .foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity, minHeight: 120)
                            }
                        } else if let errorMessage = viewModel.errorMessage {
                            errorCard(message: errorMessage)
                        }

                        contentCard
                        preferencesCard
                        accountCard

                        Text("Shirayuki \(SettingsViewModel.displayVersion(in: .main))")
                            .font(.system(size: 11, weight: .medium, design: .rounded))
                            .foregroundStyle(.tertiary)
                            .padding(.top, 4)
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 8)
                    .padding(.bottom, tabBarReserved + 20)
                }
                .scrollIndicators(.hidden)
                .refreshable { await viewModel.loadProfile() }
            }
            .background { AppGlassBackdrop() }
            #if os(iOS)
            .toolbar(.hidden, for: .navigationBar)
            #endif
        }
        .sheet(isPresented: $showSettings) {
            SettingsSheet()
        }
        .sheet(isPresented: $showMemorySheet) {
            NavigationStack {
                MemorySettingsView()
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(localization.text("common.close")) {
                                showMemorySheet = false
                            }
                        }
                    }
            }
        }
        .confirmationDialog(
            localization.text("profile.logout.confirm.title"),
            isPresented: $showLogoutConfirmation,
            titleVisibility: .visible
        ) {
            Button(localization.text("profile.logout"), role: .destructive) {
                viewModel.logout()
            }
            Button(localization.text("common.cancel"), role: .cancel) {}
        } message: {
            Text(localization.text("profile.logout.confirm.message"))
        }
        .agentPageContext(.tab(AppTab.profile.rawValue))
        .task {
            guard viewModel.userProfile == nil else { return }
            await viewModel.loadProfile()
        }
    }

    // MARK: - Header

    private var topBar: some View {
        AppTabHeader(
            tab: .profile,
            subtitle: localization.text("profile.subtitle")
        ) {
            LiquidGlassGroup(spacing: 10) {
                HStack(spacing: 10) {
                    GlassIconButton(
                        systemImage: "brain.head.profile",
                        assetName: "KubaiMemory",
                        size: 40
                    ) {
                        openMemory()
                    }
                    .accessibilityLabel(localization.text("memory.title"))

                    GlassIconButton(
                        systemImage: "gearshape",
                        assetName: "KubaiSettings",
                        size: 40
                    ) {
                        showSettings = true
                    }
                    .accessibilityLabel(localization.text("profile.settings"))
                }
            }
        }
    }

    private func profileHeader(user: UserProfileResponse) -> some View {
        ZStack(alignment: .bottomLeading) {
            if let avatarURL = user.avatar?.url, !avatarURL.isEmpty {
                ComicCoverImage(url: avatarURL)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .blur(radius: 22)
                    .opacity(0.65)
            } else {
                LinearGradient(
                    colors: [
                        Color.accentColor.opacity(0.55),
                        Color(red: 0.55, green: 0.30, blue: 0.62).opacity(0.6)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }

            LinearGradient(
                colors: [Color.black.opacity(0.08), Color.black.opacity(0.72)],
                startPoint: .top,
                endPoint: .bottom
            )

            HStack(alignment: .center, spacing: 15) {
                avatarView(user: user)

                VStack(alignment: .leading, spacing: 5) {
                    Text(user.name.isEmpty ? localization.text("profile.unnamed") : user.name)
                        .font(.system(size: 27, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)

                    Text(localization.text("profile.levelExp", user.level, user.exp))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.92))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3.5)
                        .background(.ultraThinMaterial, in: Capsule())
                        .overlay {
                            Capsule().stroke(Color.white.opacity(0.22), lineWidth: 0.6)
                        }

                    if !user.slogan.isEmpty {
                        Text(user.slogan)
                            .font(.system(size: 12.5))
                            .foregroundStyle(.white.opacity(0.76))
                            .lineLimit(2)
                    }
                }

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 18)
        }
        .frame(height: 196)
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .stroke(Color.white.opacity(0.16), lineWidth: 0.8)
        }
        .shadow(color: .black.opacity(0.16), radius: 18, y: 8)
    }

    private func avatarView(user: UserProfileResponse) -> some View {
        Group {
            if let avatarURL = user.avatar?.url, !avatarURL.isEmpty {
                ComicCoverImage(url: avatarURL)
            } else {
                ZStack {
                    Circle().fill(.ultraThinMaterial)
                    Text(String((user.name.isEmpty ? "U" : user.name).prefix(1)))
                        .font(.system(size: 27, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                }
            }
        }
        .frame(width: 78, height: 78)
        .clipShape(Circle())
        .overlay {
            Circle().stroke(Color.white.opacity(0.55), lineWidth: 1.2)
        }
        .shadow(color: .black.opacity(0.22), radius: 10, y: 4)
    }

    private func statsRow(user: UserProfileResponse) -> some View {
        HStack(spacing: 10) {
            statTile(value: "\(user.exp)", label: localization.text("profile.stats.exp"), icon: "bolt.fill")
            statTile(value: "\(user.comicsUploaded)", label: localization.text("profile.stats.upload"), icon: "square.and.arrow.up.fill")
            statTile(value: favoriteStatValue, label: localization.text("profile.stats.favorites"), icon: "heart.fill")
        }
    }

    private func statTile(value: String, label: String, icon: String) -> some View {
        VStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.accentColor)
            Text(value)
                .font(.system(size: 20, weight: .bold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(label)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 13)
        .almaGlassEffect(
            in: RoundedRectangle(cornerRadius: 20, style: .continuous),
            fallbackStroke: Color.white.opacity(0.18)
        )
    }

    // MARK: - Sections

    private var contentCard: some View {
        GlassCard(cornerRadius: 24, padding: 4) {
            VStack(spacing: 0) {
                NavigationLink {
                    ComicsBrowserView(source: .favorites)
                } label: {
                    ProfileRowLabel(
                        icon: "heart.text.square.fill",
                        tint: .pink,
                        title: localization.text("profile.favorites.entry"),
                        subtitle: favoriteSubtitle,
                        trailingText: favoriteStatValue
                    )
                }
                .buttonStyle(.plain)

                rowDivider

                NavigationLink {
                    OfflineComicsView()
                } label: {
                    ProfileRowLabel(
                        icon: "arrow.down.circle.fill",
                        tint: .blue,
                        title: localization.text("profile.offline"),
                        subtitle: localization.text("profile.offline.subtitle")
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var preferencesCard: some View {
        GlassCard(cornerRadius: 24, padding: 4) {
            VStack(spacing: 0) {
                NavigationLink {
                    MemorySettingsView()
                } label: {
                    ProfileRowLabel(
                        icon: "brain.head.profile",
                        tint: Color.accentColor,
                        title: localization.text("profile.memory"),
                        subtitle: memorySubtitle,
                        trailingText: memory.hasProfile ? "AI" : nil
                    )
                }
                .buttonStyle(.plain)

                rowDivider

                HStack(spacing: 12) {
                    rowIcon("sparkles", tint: Color.accentColor)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(localization.text("profile.personalization"))
                            .font(.system(size: 15, weight: .medium))
                        Text(localization.text("profile.personalization.subtitle"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 8)
                    Toggle("", isOn: $preferences.isPersonalizationEnabled)
                        .labelsHidden()
                        .tint(Color.accentColor)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 11)

                rowDivider

                NavigationLink {
                    ImageQualitySettingsView()
                } label: {
                    ProfileRowLabel(
                        icon: "photo.stack",
                        tint: .orange,
                        title: localization.text("settings.imageQuality"),
                        subtitle: localization.text("profile.imageQuality.subtitle"),
                        trailingText: imageQualityStore.imageQuality.displayName
                    )
                }
                .buttonStyle(.plain)

                rowDivider

                NavigationLink {
                    BlockedWordsSettingsView()
                } label: {
                    ProfileRowLabel(
                        icon: "hand.raised.fill",
                        tint: .green,
                        title: localization.text("profile.contentFilter"),
                        subtitle: localization.text("profile.contentFilter.subtitle")
                    )
                }
                .buttonStyle(.plain)

                rowDivider

                NavigationLink {
                    ReadingAppearanceMenuView()
                } label: {
                    ProfileRowLabel(
                        icon: "book.pages.fill",
                        tint: .indigo,
                        title: localization.text("profile.reading"),
                        subtitle: localization.text("profile.reading.subtitle")
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var accountCard: some View {
        GlassCard(cornerRadius: 24, padding: 4) {
            VStack(spacing: 0) {
                if let user = viewModel.userProfile {
                    Button {
                        Task { await viewModel.punchIn() }
                    } label: {
                        ProfileRowLabel(
                            icon: user.isPunched ? "checkmark.seal.fill" : "calendar.badge.plus",
                            tint: user.isPunched ? .green : Color.accentColor,
                            title: user.isPunched
                                ? localization.text("profile.punch.done")
                                : localization.text("profile.punch.action"),
                            subtitle: user.isPunched
                                ? localization.text("profile.punch.done.subtitle")
                                : localization.text("profile.punch.action.subtitle"),
                            showsChevron: false
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(user.isPunched)

                    rowDivider
                }

                Button {
                    showSettings = true
                } label: {
                    ProfileRowLabel(
                        icon: "gearshape.fill",
                        tint: .gray,
                        title: localization.text("profile.settings"),
                        subtitle: localization.text("profile.settings.subtitle")
                    )
                }
                .buttonStyle(.plain)

                rowDivider

                Button {
                    showLogoutConfirmation = true
                } label: {
                    HStack(spacing: 12) {
                        rowIcon("arrow.right.square.fill", tint: .red)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(localization.text("profile.logout"))
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.red)
                            Text(localization.text("profile.logout.subtitle"))
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 12)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var rowDivider: some View {
        Divider()
            .opacity(0.5)
            .padding(.leading, 56)
    }

    private func rowIcon(_ systemImage: String, tint: Color) -> some View {
        Image(systemName: systemImage)
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: 32, height: 32)
            .background(tint.opacity(0.12), in: Circle())
    }

    private func errorCard(message: String) -> some View {
        GlassCard(cornerRadius: 26, padding: 22) {
            VStack(spacing: 10) {
                Image(systemName: "person.crop.circle.badge.exclamationmark")
                    .font(.system(size: 32))
                    .foregroundStyle(.orange)
                Text(message)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button(localization.text("common.reload")) {
                    Task { await viewModel.loadProfile() }
                }
                .buttonStyle(.borderedProminent)
            }
            .frame(maxWidth: .infinity, minHeight: 120)
        }
    }

    // MARK: - Values & actions

    private var favoriteStatValue: String {
        guard let total = viewModel.favoriteTotalCount else { return "—" }
        return "\(total)"
    }

    private var favoriteSubtitle: String {
        guard let total = viewModel.favoriteTotalCount else {
            return localization.text("profile.favorites.unavailable")
        }
        guard total > 0 else {
            return localization.text("profile.favorites.empty")
        }
        return localization.text("profile.favorites.syncedCount", total)
    }

    private var memorySubtitle: String {
        guard let profile = memory.profile,
              !profile.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return localization.text("profile.memory.subtitle")
        }
        return profile.summary
    }

    private func openMemory() {
        // NavigationLink is the primary path; the header shortcut presents the
        // same surface in a sheet so it stays one tap away.
        showMemorySheet = true
    }
}

/// Shared row chrome for the profile cards.
private struct ProfileRowLabel: View {
    let icon: String
    var tint: Color = .accentColor
    let title: String
    let subtitle: String
    var trailingText: String?
    var showsChevron: Bool = true

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 32, height: 32)
                .background(tint.opacity(0.12), in: Circle())

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }

            Spacer(minLength: 8)

            if let trailingText {
                Text(trailingText)
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            if showsChevron {
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .contentShape(Rectangle())
    }
}

/// Compact metric displayed in the profile summary.
struct StatItem: View {
    let value: String
    let label: String
    
    var body: some View {
        VStack(spacing: 4) {
            Text(value)
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(.primary)
            Text(label)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}

/// Navigation container for application settings.
struct SettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var viewModel = SettingsViewModel()
    @ObservedObject private var localization = AppLocalization.shared
    @ObservedObject private var memory = UserMemoryStore.shared
    @ObservedObject private var autoPreview = FeedAutoPreviewStore.shared
    @ObservedObject private var imageQualityStore = AppImageQualityStore.shared
    
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    NavigationLink {
                        MemorySettingsView()
                    } label: {
                        SettingsCategoryRow(
                            icon: "brain.head.profile",
                            title: localization.text("settings.memory"),
                            subtitle: localization.text("settings.memory.subtitle")
                        )
                    }
                    .accessibilityIdentifier("memorySettingsLink")

                    HStack(spacing: 12) {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 32, height: 32)
                            .background(Color.accentColor.opacity(0.12), in: Circle())

                        VStack(alignment: .leading, spacing: 2) {
                            Text(localization.text("memory.autoRefresh"))
                                .font(.system(size: 15, weight: .medium))
                            Text(localization.text("memory.autoRefresh.subtitle"))
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Spacer(minLength: 8)

                        Toggle("", isOn: $memory.autoRefreshEnabled)
                            .labelsHidden()
                            .tint(Color.accentColor)
                            .accessibilityIdentifier("settingsMemoryAutoRefreshToggle")
                    }
                    .padding(.vertical, 2)
                } header: {
                    Text(localization.text("settings.memory"))
                }

                Section {
                    Toggle(isOn: $autoPreview.isEnabled) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(localization.text("settings.feedPreview.auto"))
                                .font(.system(size: 15, weight: .medium))
                            Text(localization.text("settings.feedPreview.auto.subtitle"))
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .tint(Color.accentColor)
                    .accessibilityIdentifier("feedAutoPreviewToggle")

                    if autoPreview.isEnabled {
                        Picker(
                            localization.text("settings.feedPreview.interval"),
                            selection: $autoPreview.interval
                        ) {
                            ForEach(FeedAutoPreviewInterval.allCases) { interval in
                                Text(
                                    localization.text(
                                        "settings.feedPreview.seconds",
                                        interval.seconds
                                    )
                                )
                                .tag(interval)
                            }
                        }
                        .accessibilityIdentifier("feedAutoPreviewInterval")

                        Picker(
                            localization.text("settings.feedPreview.quality"),
                            selection: Binding(
                                get: { imageQualityStore.imageQuality },
                                set: { imageQualityStore.setImageQuality($0) }
                            )
                        ) {
                            ForEach(AppImageQuality.allCases) { quality in
                                Text(quality.displayName).tag(quality)
                            }
                        }
                        .accessibilityIdentifier("feedAutoPreviewQuality")
                    }
                } header: {
                    Text(localization.text("settings.feedPreview"))
                } footer: {
                    Text(localization.text("settings.feedPreview.disclaimer"))
                        .font(.footnote)
                }

                Section {
                    NavigationLink {
                        AgentSettingsView()
                    } label: {
                        SettingsCategoryRow(
                            icon: "sparkles",
                            title: localization.text("settings.agent"),
                            subtitle: localization.text("settings.agent.subtitle")
                        )
                    }
                    .accessibilityIdentifier("agentSettingsLink")

                    NavigationLink {
                        BlockedWordsSettingsView()
                    } label: {
                        SettingsCategoryRow(
                            icon: "hand.raised.fill",
                            title: localization.text("settings.contentFilter"),
                            subtitle: localization.text("settings.contentFilter.subtitle")
                        )
                    }
                    .accessibilityIdentifier("contentFilterSettingsLink")

                    NavigationLink {
                        AppearanceSettingsView(viewModel: viewModel)
                    } label: {
                        SettingsCategoryRow(
                            icon: "paintbrush.fill",
                            title: localization.text("settings.appearance"),
                            subtitle: localization.text("settings.appearance.subtitle")
                        )
                    }
                    .accessibilityIdentifier("appearanceSettingsLink")

                    NavigationLink {
                        RankSettingsView(viewModel: viewModel)
                    } label: {
                        SettingsCategoryRow(
                            icon: "chart.bar.xaxis",
                            title: localization.text("settings.rank.title"),
                            subtitle: localization.text("settings.rank.subtitle")
                        )
                    }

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
                        NetworkSettingsView()
                    } label: {
                        SettingsCategoryRow(
                            icon: "network",
                            title: localization.text("settings.network"),
                            subtitle: localization.text("settings.network.subtitle")
                        )
                    }

                    NavigationLink {
                        StorageSettingsView(viewModel: viewModel)
                    } label: {
                        SettingsCategoryRow(
                            icon: "externaldrive.fill",
                            title: localization.text("settings.cache"),
                            subtitle: localization.text("settings.cache.subtitle")
                        )
                    }
                    .accessibilityIdentifier("storageSettingsLink")

                    NavigationLink {
                        SourceSettingsView(viewModel: viewModel)
                    } label: {
                        SettingsCategoryRow(
                            icon: "chevron.left.forwardslash.chevron.right",
                            title: localization.text("settings.source"),
                            subtitle: localization.text("settings.source.subtitle")
                        )
                    }

                    NavigationLink {
                        AboutSettingsView(viewModel: viewModel)
                    } label: {
                        SettingsCategoryRow(
                            icon: "info.circle.fill",
                            title: localization.text("settings.about"),
                            subtitle: localization.text("settings.about.subtitle")
                        )
                    }
                }
            }
            .navigationTitle(localization.text("settings.title"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.large)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(localization.text("common.done")) { dismiss() }
                }
            }
        }
        .accessibilityIdentifier("settingsSheet")
        .agentSettingsSuppressed()
    }

}
