import SwiftUI

/// The "Memory" surface: an LLM-authored taste portrait, user-editable tags,
/// recommendation strength, and the on-device reinforcement signals behind it.
struct MemorySettingsView: View {
    @ObservedObject private var memory = UserMemoryStore.shared
    @ObservedObject private var preferences = FeedPreferenceStore.shared
    @ObservedObject private var llmSettings = LLMSettingsStore.shared
    @ObservedObject private var localization = AppLocalization.shared

    @State private var summaryDraft = ""
    @State private var likedTags: [String] = []
    @State private var dislikedTags: [String] = []
    @State private var newLikedTag = ""
    @State private var newDislikedTag = ""
    @State private var showsResetConfirmation = false
    @State private var toastMessage: String?

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                profileCard
                tagsCard
                strengthCard
                autoRefreshCard
                signalsCard
                resetCard
            }
            .padding(.horizontal, 18)
            .padding(.top, 10)
            .padding(.bottom, 44)
        }
        .almaScrollDismissesKeyboardInteractively()
        .background { AppTabBackground() }
        .navigationTitle(localization.text("memory.title"))
        #if os(iOS)
        .toolbar(.visible, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        #endif
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .onAppear { loadDrafts() }
        .onChange(of: memory.profile?.updatedAt) { _, _ in loadDrafts() }
        .onChange(of: memory.profileRevision) { _, _ in loadDrafts() }
        .onChange(of: memory.autoRefreshEnabled) { _, enabled in
            guard enabled else { return }
            Task { @MainActor in
                await memory.autoRefreshIfNeeded(
                    behaviorDigest: preferences.behaviorDigest(languageName: languageNameForPrompt),
                    languageName: languageNameForPrompt,
                    llmSettings: llmSettings
                )
            }
        }
        .confirmationDialog(
            localization.text("memory.reset"),
            isPresented: $showsResetConfirmation,
            titleVisibility: .visible
        ) {
            Button(localization.text("memory.reset"), role: .destructive) {
                resetMemory()
            }
            Button(localization.text("common.cancel"), role: .cancel) {}
        } message: {
            Text(localization.text("memory.reset.confirm"))
        }
        .glassToast(
            message: toastMessage,
            systemImage: "checkmark.circle.fill",
            bottomPadding: 28
        )
        .agentPageContext(
            .nonSettingsSheet(parent: .tab(AppTab.profile.rawValue), kind: "memory")
        )
    }

    // MARK: - Cards

    private var profileCard: some View {
        GlassCard(cornerRadius: 28, padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    Image(systemName: "brain.head.profile")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 38, height: 38)
                        .background(Color.accentColor.opacity(0.12), in: Circle())

                    VStack(alignment: .leading, spacing: 2) {
                        Text(localization.text("memory.section.profile"))
                            .font(.system(size: 17, weight: .bold))
                        Text(profileSubtitle)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    if memory.isGenerating {
                        ProgressView()
                            .controlSize(.small)
                    }
                }

                ZStack(alignment: .topLeading) {
                    if summaryDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text(localization.text("memory.placeholder"))
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary.opacity(0.7))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 14)
                            .allowsHitTesting(false)
                    }
                    TextEditor(text: $summaryDraft)
                        .font(.system(size: 14.5))
                        .scrollContentBackground(.hidden)
                        .frame(minHeight: 108, maxHeight: 190)
                        .padding(8)
                        .opacity(1)
                }
                .background(
                    Color.secondary.opacity(0.07),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                )

                if let errorText {
                    Label(errorText, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.orange)
                }

                HStack(spacing: 10) {
                    Button(action: generateProfile) {
                        HStack(spacing: 7) {
                            if memory.isGenerating {
                                ProgressView()
                                    .controlSize(.small)
                                    .tint(.white)
                            } else {
                                Image(systemName: "sparkles")
                                    .font(.system(size: 14, weight: .semibold))
                            }
                            Text(memory.hasProfile
                                 ? localization.text("memory.regenerate")
                                 : localization.text("memory.generate"))
                                .font(.system(size: 14.5, weight: .semibold, design: .rounded))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(Color.accentColor, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(memory.isGenerating)

                    Button(action: saveDrafts) {
                        Text(localization.text("memory.save"))
                            .font(.system(size: 14.5, weight: .semibold, design: .rounded))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .almaGlassEffect(
                                in: Capsule(),
                                interactive: true,
                                fallbackStroke: Color.white.opacity(0.18)
                            )
                    }
                    .buttonStyle(.plain)

                    Spacer()
                }

                Text(localization.text("memory.disclaimer"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var tagsCard: some View {
        GlassCard(cornerRadius: 24, padding: 16) {
            VStack(alignment: .leading, spacing: 14) {
                Label(localization.text("memory.section.tags"), systemImage: "tag")
                    .font(.system(size: 16, weight: .bold))

                tagGroup(
                    title: localization.text("memory.tags.liked"),
                    tint: Color.accentColor,
                    tags: $likedTags,
                    draft: $newLikedTag,
                    addAction: addLikedTag
                )

                Divider().opacity(0.5)

                tagGroup(
                    title: localization.text("memory.tags.disliked"),
                    tint: Color.red,
                    tags: $dislikedTags,
                    draft: $newDislikedTag,
                    addAction: addDislikedTag
                )
            }
        }
    }

    private var strengthCard: some View {
        GlassCard(cornerRadius: 24, padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label(localization.text("memory.section.strength"), systemImage: "slider.horizontal.3")
                        .font(.system(size: 16, weight: .bold))
                    Spacer()
                    Text("\(Int((memory.recommendationStrength * 100).rounded()))%")
                        .font(.system(size: 14, weight: .semibold, design: .rounded))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }

                Slider(
                    value: $memory.recommendationStrength,
                    in: 0...1,
                    step: 0.05
                )
                .tint(Color.accentColor)

                Text(localization.text("memory.strength.subtitle"))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)

                Divider().opacity(0.5)

                Toggle(isOn: $preferences.isPersonalizationEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(localization.text("profile.personalization"))
                            .font(.system(size: 15, weight: .semibold))
                        Text(localization.text("profile.personalization.subtitle"))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                }
                .tint(Color.accentColor)
            }
        }
    }

    private var autoRefreshCard: some View {
        GlassCard(cornerRadius: 24, padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 34, height: 34)
                        .background(Color.accentColor.opacity(0.12), in: Circle())

                    VStack(alignment: .leading, spacing: 2) {
                        Text(localization.text("memory.autoRefresh"))
                            .font(.system(size: 16, weight: .bold))
                        Text(localization.text("memory.autoRefresh.subtitle"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 8)

                    Toggle("", isOn: $memory.autoRefreshEnabled)
                        .labelsHidden()
                        .tint(Color.accentColor)
                        .accessibilityIdentifier("memoryAutoRefreshToggle")
                }

                Text(localization.text("memory.autoRefresh.disclaimer"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if memory.autoRefreshEnabled {
                    if llmSettings.configuration == nil || !llmSettings.hasAPIKey {
                        Label(
                            localization.text("memory.autoRefresh.requiresConfig"),
                            systemImage: "exclamationmark.triangle.fill"
                        )
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.orange)
                    } else if let last = memory.lastGeneratedAt {
                        Text(
                            localization.text(
                                "memory.autoRefresh.last",
                                last.formatted(date: .abbreviated, time: .shortened)
                            )
                        )
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var signalsCard: some View {
        GlassCard(cornerRadius: 24, padding: 16) {
            VStack(alignment: .leading, spacing: 14) {
                Label(localization.text("memory.section.signals"), systemImage: "waveform.path.ecg")
                    .font(.system(size: 16, weight: .bold))

                LazyVGrid(
                    columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
                    spacing: 10
                ) {
                    signalTile(
                        value: preferences.interactionCount(.open),
                        title: localization.text("memory.signals.opens"),
                        icon: "book"
                    )
                    signalTile(
                        value: preferences.interactionCount(.favorite),
                        title: localization.text("memory.signals.favorites"),
                        icon: "heart"
                    )
                    signalTile(
                        value: preferences.interactionCount(.like),
                        title: localization.text("memory.signals.likes"),
                        icon: "hand.thumbsup"
                    )
                    signalTile(
                        value: preferences.interactionCount(.read),
                        title: localization.text("memory.signals.reads"),
                        icon: "book.pages"
                    )
                    signalTile(
                        value: preferences.interactionCount(.skip),
                        title: localization.text("memory.signals.skips"),
                        icon: "arrow.up"
                    )
                    signalTile(
                        value: preferences.favoritedComicIDs.count,
                        title: localization.text("profile.stats.favorites"),
                        icon: "heart.text.square"
                    )
                }

                Divider().opacity(0.5)

                Text(localization.text("memory.signals.topTags"))
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.secondary)

                let top = preferences.topTags(limit: 8)
                if top.isEmpty {
                    Text(localization.text("memory.signals.empty"))
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                } else {
                    let maximum = top.first?.weight ?? 1
                    VStack(spacing: 8) {
                        ForEach(Array(top.enumerated()), id: \.offset) { _, item in
                            HStack(spacing: 10) {
                                Text(item.tag)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .lineLimit(1)
                                    .frame(width: 88, alignment: .leading)
                                ProgressView(value: max(item.weight, 0), total: max(maximum, 0.001))
                                    .tint(Color.accentColor)
                                Text(String(format: "%.1f", item.weight))
                                    .font(.system(size: 11, weight: .medium, design: .rounded))
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                                    .frame(width: 34, alignment: .trailing)
                            }
                        }
                    }
                }
            }
        }
    }

    private var resetCard: some View {
        Button {
            showsResetConfirmation = true
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "trash")
                    .font(.system(size: 15, weight: .semibold))
                Text(localization.text("memory.reset"))
                    .font(.system(size: 15, weight: .semibold))
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .foregroundStyle(.red)
            .padding(.horizontal, 16)
            .padding(.vertical, 15)
            .frame(maxWidth: .infinity)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(Color.red.opacity(0.18), lineWidth: 0.8)
            }
        }
        .buttonStyle(.plain)
    }

    // MARK: - Building blocks

    private func tagGroup(
        title: String,
        tint: Color,
        tags: Binding<[String]>,
        draft: Binding<String>,
        addAction: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Circle()
                    .fill(tint)
                    .frame(width: 6, height: 6)
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text("\(tags.wrappedValue.count)")
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(.tertiary)
            }

            if !tags.wrappedValue.isEmpty {
                FlowLayout(spacing: 7) {
                    ForEach(tags.wrappedValue, id: \.self) { tag in
                        HStack(spacing: 5) {
                            Text(tag)
                                .font(.system(size: 12.5, weight: .medium))
                            Button {
                                removeTag(tag)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(tint.opacity(0.12), in: Capsule())
                        .overlay {
                            Capsule().stroke(tint.opacity(0.20), lineWidth: 0.8)
                        }
                    }
                }
            }

            HStack(spacing: 8) {
                TextField(localization.text("memory.tags.placeholder"), text: draft)
                    .font(.system(size: 13))
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(
                        Color.secondary.opacity(0.07),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                    )
                    .onSubmit(addAction)
                Button(action: addAction) {
                    Image(systemName: "plus")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(tint)
                        .frame(width: 32, height: 32)
                        .background(tint.opacity(0.12), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(localization.text("memory.tags.add"))
            }
        }
    }

    private func signalTile(value: Int, title: String, icon: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 28, height: 28)
                .background(Color.accentColor.opacity(0.10), in: Circle())
            VStack(alignment: .leading, spacing: 1) {
                Text("\(value)")
                    .font(.system(size: 17, weight: .bold, design: .rounded))
                    .monospacedDigit()
                Text(title)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(
            Color.secondary.opacity(0.06),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
    }

    // MARK: - Copy

    private var profileSubtitle: String {
        guard let profile = memory.profile else {
            return localization.text("memory.empty.subtitle")
        }
        let source = profile.isAIGenerated
            ? localization.text("memory.source.ai")
            : localization.text("memory.source.manual")
        let date = profile.updatedAt.formatted(date: .abbreviated, time: .shortened)
        let updated = localization.text("memory.updated", date)
        if profile.model.isEmpty {
            return "\(source) · \(updated)"
        }
        return "\(source) · \(profile.model) · \(updated)"
    }

    private var errorText: String? {
        guard let code = memory.lastErrorCode else { return nil }
        return code == "configuration_required"
            ? localization.text("memory.error.config")
            : localization.text("memory.error.generate")
    }

    private var languageNameForPrompt: String {
        localization.language.promptName
    }

    // MARK: - Actions

    private func loadDrafts() {
        summaryDraft = memory.profile?.summary ?? ""
        likedTags = memory.profile?.likedTags ?? []
        dislikedTags = memory.profile?.dislikedTags ?? []
    }

    private func saveDrafts() {
        memory.saveManual(
            summary: summaryDraft,
            likedTags: likedTags,
            dislikedTags: dislikedTags
        )
        showToast(localization.text("memory.saved"))
    }

    private func generateProfile() {
        memory.saveManual(
            summary: summaryDraft,
            likedTags: likedTags,
            dislikedTags: dislikedTags
        )
        Task { @MainActor in
            let outcome = await memory.generate(
                behaviorDigest: preferences.behaviorDigest(languageName: languageNameForPrompt),
                languageName: languageNameForPrompt,
                llmSettings: llmSettings
            )
            if outcome == .committed {
                loadDrafts()
                showToast(localization.text("memory.saved"))
            }
        }
    }

    private func resetMemory() {
        memory.reset()
        preferences.resetLearnedSignals()
        loadDrafts()
        showToast(localization.text("memory.saved"))
    }

    private func addLikedTag() {
        guard let tag = validatedTag(newLikedTag, in: likedTags) else { return }
        let key = FeedMemoryBias.normalize(tag)
        dislikedTags.removeAll { FeedMemoryBias.normalize($0) == key }
        if !likedTags.contains(where: { FeedMemoryBias.normalize($0) == key }) {
            likedTags.append(tag)
        }
        newLikedTag = ""
    }

    private func addDislikedTag() {
        guard let tag = validatedTag(newDislikedTag, in: dislikedTags) else { return }
        let key = FeedMemoryBias.normalize(tag)
        likedTags.removeAll { FeedMemoryBias.normalize($0) == key }
        if !dislikedTags.contains(where: { FeedMemoryBias.normalize($0) == key }) {
            dislikedTags.append(tag)
        }
        newDislikedTag = ""
    }

    private func validatedTag(_ draft: String, in tags: [String]) -> String? {
        let tag = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !tag.isEmpty else {
            showToast(localization.text("memory.tag.empty"))
            return nil
        }
        guard tag.count <= UserMemoryStore.maximumTagLength else {
            showToast(localization.text("memory.tag.tooLong", UserMemoryStore.maximumTagLength))
            return nil
        }
        let distinctTags = Set(tags.map(FeedMemoryBias.normalize))
        guard distinctTags.contains(FeedMemoryBias.normalize(tag))
                || distinctTags.count < UserMemoryStore.maximumTagsPerList else {
            showToast(localization.text("memory.tag.tooMany", UserMemoryStore.maximumTagsPerList))
            return nil
        }
        return tag
    }

    private func removeTag(_ tag: String) {
        let key = FeedMemoryBias.normalize(tag)
        likedTags.removeAll { FeedMemoryBias.normalize($0) == key }
        dislikedTags.removeAll { FeedMemoryBias.normalize($0) == key }
    }

    private func showToast(_ text: String) {
        toastMessage = text
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            if toastMessage == text {
                toastMessage = nil
            }
        }
    }
}