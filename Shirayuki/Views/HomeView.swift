import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// The discovery surface: a full-bleed, vertically paged feed where each page
/// is one comic. Ranking blends the on-device reinforcement signals with the
/// LLM-authored memory profile supplied by `UserMemoryStore`.
struct HomeView: View {
    @StateObject private var viewModel = HomeViewModel()
    @ObservedObject private var localization = AppLocalization.shared
    @ObservedObject private var preferences = FeedPreferenceStore.shared
    @ObservedObject private var memory = UserMemoryStore.shared
    @EnvironmentObject private var navigation: AppNavigationCoordinator
    @EnvironmentObject private var blockedWords: UserDefaultsBlockedWordRepository
    @EnvironmentObject private var agentPageContent: AgentPageContentStore
    @Environment(\.glassTabBarReservedHeight) private var tabBarReserved
    #if os(iOS)
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    #endif

    @State private var pageContentOwnerID = UUID()
    @State private var currentComicID: String?
    @State private var selectedComicId: String?
    @State private var showsSearch = false
    @State private var showsCategories = false
    @State private var showsMemory = false
    @State private var commentsComic: ComicSummary?
    @State private var favoriteBusyIDs: Set<String> = []
    @State private var toastMessage: String?
    @State private var pageEnteredAt = Date()
    @State private var interactedComicID: String?
    @State private var evaluatedPageIDs: Set<String> = []

    private var visibleComics: [ComicSummary] {
        viewModel.visibleComics(for: blockedWords.currentSnapshot)
    }

    private var isCompactHeight: Bool {
        #if os(iOS)
        verticalSizeClass == .compact
        #else
        false
        #endif
    }

    private var activeComic: ComicSummary? {
        if let currentComicID,
           let match = visibleComics.first(where: { $0.id == currentComicID }) {
            return match
        }
        return visibleComics.first
    }

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                let insets = geometry.safeAreaInsets
                let pageWidth = geometry.size.width
                let pageHeight = geometry.size.height + insets.top + insets.bottom

                ZStack {
                    Color.black.ignoresSafeArea()

                    if visibleComics.isEmpty {
                        feedStateView
                    } else {
                        pager(pageWidth: pageWidth, pageHeight: pageHeight)
                    }

                    topChrome
                        .frame(maxHeight: .infinity, alignment: .top)

                    if !visibleComics.isEmpty {
                        bottomChrome
                            .frame(maxHeight: .infinity, alignment: .bottom)
                    }
                }
                .frame(width: geometry.size.width, height: geometry.size.height)
            }
            .background(Color.black)
            #if os(iOS)
            .toolbar(.hidden, for: .navigationBar)
            #endif
            .navigationDestination(item: $selectedComicId) { comicId in
                ComicDetailView(comicId: comicId)
            }
        }
        .sheet(isPresented: $showsSearch) {
            SearchView(showsCloseButton: true)
                .agentSurfaceHost(
                    context: .nonSettingsSheet(parent: .tab(AppTab.home.rawValue), kind: "search")
                )
        }
        .sheet(isPresented: $showsCategories) {
            CategoriesView(showsCloseButton: true)
                .agentSurfaceHost(
                    context: .nonSettingsSheet(parent: .tab(AppTab.home.rawValue), kind: "categories")
                )
        }
        .sheet(isPresented: $showsMemory) {
            NavigationStack {
                MemorySettingsView()
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(localization.text("common.close")) {
                                showsMemory = false
                            }
                        }
                    }
            }
        }
        .sheet(item: $commentsComic) { comic in
            NavigationStack {
                ComicCommentsView(comicID: comic.id)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(localization.text("common.close")) {
                                commentsComic = nil
                            }
                        }
                    }
            }
            .agentSurfaceHost(
                context: .nonSettingsSheet(parent: .tab(AppTab.home.rawValue), kind: "comments")
            )
        }
        .glassToast(
            message: toastMessage,
            systemImage: "checkmark.circle.fill",
            bottomPadding: tabBarReserved + 96
        )
        .agentPageContext(.tab(AppTab.home.rawValue))
        .task {
            guard viewModel.comics.isEmpty else { return }
            await viewModel.loadHome()
        }
        .onAppear {
            routePendingReader()
            consumeAgentComicRoute()
            publishAgentPageContent()
            pageEnteredAt = Date()
        }
        .onChange(of: navigation.pendingComicID) { _, _ in
            consumeAgentComicRoute()
        }
        .onChange(of: navigation.pendingReaderRequest) { _, _ in
            routePendingReader()
        }
        .onChange(of: navigation.currentContext) { _, context in
            if context == .tab(AppTab.home.rawValue) {
                routePendingReader()
                consumeAgentComicRoute()
            }
        }
        .onChange(of: blockedWords.currentSnapshot.revision) { _, revision in
            viewModel.recordBlockedRevision(revision)
            publishAgentPageContent()
        }
        .onChange(of: visibleComics.map(\.id)) { _, ids in
            ensureCurrentComic(ids: ids)
            publishAgentPageContent()
            if viewModel.shouldLoadFilteredPage(for: blockedWords.currentSnapshot) {
                Task { await viewModel.loadNextPage() }
            }
        }
        .onChange(of: viewModel.selectedMode) { _, _ in
            publishAgentPageContent()
        }
        .onChange(of: memory.profile?.updatedAt) { _, _ in
            Task { await viewModel.refresh() }
        }
        .onChange(of: currentComicID) { oldValue, _ in
            evaluateDeparture(from: oldValue)
            pageEnteredAt = Date()
            interactedComicID = nil
            loadMoreIfNeeded()
        }
        .onChange(of: viewModel.isLoading) { _, isLoading in
            guard !isLoading else { return }
            if visibleComics.isEmpty,
               viewModel.shouldLoadFilteredPage(for: blockedWords.currentSnapshot) {
                Task { await viewModel.loadNextPage() }
            } else {
                loadMoreIfNeeded()
            }
        }
        .onDisappear {
            evaluateDeparture(from: currentComicID)
            agentPageContent.clear(ownerID: pageContentOwnerID)
        }
    }

    // MARK: - Pager

    private func pager(pageWidth: CGFloat, pageHeight: CGFloat) -> some View {
        ScrollView(.vertical, showsIndicators: false) {
            LazyVStack(spacing: 0) {
                ForEach(visibleComics) { comic in
                    FeedArtworkView(comic: comic)
                        .frame(width: pageWidth, height: pageHeight)
                        .clipped()
                        .id(comic.id)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $currentComicID)
        .scrollIndicators(.hidden)
        .contentMargins(.vertical, 0, for: .scrollContent)
        .ignoresSafeArea()
        .onAppear {
            ensureCurrentComic(ids: visibleComics.map(\.id))
        }
    }

    // MARK: - Chrome

    private var topChrome: some View {
        VStack(spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(localization.text("tab.home"))
                        .font(.system(size: isCompactHeight ? 22 : 27, weight: .bold, design: .rounded))
                    if !isCompactHeight {
                        Text(localization.text("home.subtitle"))
                            .font(.system(size: 11.5, weight: .medium))
                            .opacity(0.72)
                    }
                }
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.45), radius: 8, y: 2)

                Spacer(minLength: 8)

                feedCircleButton(systemImage: "magnifyingglass", label: localization.text("tab.search")) {
                    showsSearch = true
                }
                .accessibilityIdentifier("homeSearchButton")

                feedCircleButton(systemImage: "square.grid.2x2", label: localization.text("tab.categories")) {
                    showsCategories = true
                }
                .accessibilityIdentifier("homeCategoriesButton")
            }

            modeChips
        }
        .padding(.horizontal, 18)
        .padding(.top, 4)
    }

    private var modeChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(HomeDisplayMode.allCases) { mode in
                    let isSelected = viewModel.selectedMode == mode
                    Button {
                        if isSelected {
                            Task { await viewModel.refresh() }
                        } else {
                            Task { await viewModel.selectMode(mode) }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: mode.systemImage)
                                .font(.system(size: 12, weight: .semibold))
                            Text(mode.displayName)
                                .font(.system(size: 13, weight: .semibold, design: .rounded))
                        }
                        .foregroundStyle(isSelected ? Color.black : Color.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7.5)
                        .background {
                            Capsule(style: .continuous)
                                .fill(.ultraThinMaterial)
                                .overlay {
                                    Capsule(style: .continuous)
                                        .fill(isSelected
                                              ? Color.white.opacity(0.88)
                                              : Color.black.opacity(0.30))
                                }
                        }
                        .overlay {
                            Capsule(style: .continuous)
                                .stroke(Color.white.opacity(isSelected ? 0.42 : 0.24), lineWidth: 0.8)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }

                Button {
                    showsMemory = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "brain.head.profile")
                            .font(.system(size: 12, weight: .semibold))
                        Text(localization.text("profile.memory"))
                            .font(.system(size: 13, weight: .semibold, design: .rounded))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 7.5)
                    .background {
                        Capsule(style: .continuous)
                            .fill(.ultraThinMaterial)
                            .overlay {
                                Capsule(style: .continuous)
                                    .fill(Color.black.opacity(memory.hasProfile ? 0.18 : 0.30))
                            }
                    }
                    .overlay {
                        Capsule(style: .continuous)
                            .stroke(
                                memory.hasProfile
                                    ? Color.accentColor.opacity(0.75)
                                    : Color.white.opacity(0.24),
                                lineWidth: 0.9
                            )
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(localization.text("memory.title"))

                if viewModel.isLoading {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.white)
                        .padding(.leading, 4)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 1)
        }
        .scrollClipDisabled()
    }

    @ViewBuilder
    private var bottomChrome: some View {
        if let comic = activeComic {
            HStack(alignment: .bottom, spacing: 12) {
                VStack(alignment: .leading, spacing: isCompactHeight ? 7 : 10) {
                    if !isCompactHeight, !(comic.tags + comic.categories).isEmpty {
                        HStack(spacing: 6) {
                            ForEach(Array((comic.tags + comic.categories).prefix(3)), id: \.self) { tag in
                                Text(tag)
                                    .font(.system(size: 11, weight: .medium))
                                    .lineLimit(1)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4)
                                    .background(.ultraThinMaterial, in: Capsule())
                                    .overlay {
                                        Capsule().stroke(Color.white.opacity(0.18), lineWidth: 0.6)
                                    }
                            }
                        }
                    }

                    Text(comic.title)
                        .font(.system(size: isCompactHeight ? 23 : 30, weight: .bold, design: .rounded))
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .shadow(color: .black.opacity(0.45), radius: 10, y: 2)

                    if !isCompactHeight {
                        HStack(spacing: 6) {
                            Text(comic.author)
                                .lineLimit(1)
                            Text("·")
                            Text("\(comic.epsCount) \(localization.text("feed.stats.chapters"))")
                            Text("·")
                            Text("\(comic.pagesCount) \(localization.text("feed.stats.pages"))")
                            Text("·")
                            Text("\(comic.likesCount.formatted(.number.notation(.compactName))) \(localization.text("feed.stats.likes"))")
                        }
                        .font(.system(size: 12, weight: .medium))
                        .opacity(0.78)
                        .lineLimit(1)
                    }

                    HStack(spacing: 9) {
                        feedPrimaryButton(
                            title: localization.text("feed.read"),
                            systemImage: "play.fill"
                        ) {
                            openDetail(comic)
                        }
                        feedSecondaryButton(
                            title: localization.text("feed.ask"),
                            systemImage: "sparkles"
                        ) {
                            askAgent(about: comic)
                        }
                    }

                    if !isCompactHeight {
                        HStack(spacing: 5) {
                            Image(systemName: "chevron.up")
                                .font(.system(size: 9, weight: .bold))
                            Text(localization.text("feed.hint"))
                                .font(.system(size: 10.5, weight: .medium, design: .rounded))
                        }
                        .opacity(0.5)
                        .padding(.top, 1)
                    }
                }

                Spacer(minLength: 0)

                VStack(spacing: isCompactHeight ? 9 : 15) {
                    railButton(
                        systemImage: preferences.isFavorited(comic.id) ? "heart.fill" : "heart",
                        label: preferences.isFavorited(comic.id)
                            ? localization.text("feed.favorited")
                            : localization.text("feed.favorite"),
                        tint: preferences.isFavorited(comic.id) ? Color.pink : Color.white,
                        isBusy: favoriteBusyIDs.contains(comic.id)
                    ) {
                        toggleFavorite(comic)
                    }

                    railButton(
                        systemImage: "bubble.left",
                        label: localization.text("feed.comments")
                    ) {
                        interactedComicID = comic.id
                        commentsComic = comic
                    }

                    railButton(
                        systemImage: "text.book.closed",
                        label: localization.text("feed.detail")
                    ) {
                        openDetail(comic)
                    }

                    railButton(
                        systemImage: "sparkles",
                        label: localization.text("feed.ask")
                    ) {
                        askAgent(about: comic)
                    }
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 18)
            .padding(.bottom, tabBarReserved + 4)
            .shadow(color: .black.opacity(0.35), radius: 12, y: 3)
        }
    }

    private var feedStateView: some View {
        ZStack {
            LinearGradient(
                colors: [Color.black, Color(red: 0.09, green: 0.08, blue: 0.14)],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()

            RadialGradient(
                colors: [Color.accentColor.opacity(0.34), .clear],
                center: .topTrailing,
                startRadius: 20,
                endRadius: 420
            )
            .ignoresSafeArea()

            VStack(spacing: 14) {
                if viewModel.isLoading {
                    ProgressView()
                        .controlSize(.large)
                        .tint(.white)
                    Text(localization.text("feed.loading"))
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.white.opacity(0.8))
                } else if let errorMessage = viewModel.errorMessage {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 34, weight: .medium))
                        .foregroundStyle(.orange)
                    Text(localization.text("feed.error"))
                        .font(.system(size: 19, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                    Text(errorMessage)
                        .font(.system(size: 12.5))
                        .foregroundStyle(.white.opacity(0.65))
                        .multilineTextAlignment(.center)
                        .lineLimit(4)
                    Button {
                        Task { await viewModel.loadComics(reset: true) }
                    } label: {
                        Text(localization.text("common.reload"))
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 10)
                            .background(Color.white.opacity(0.9), in: Capsule())
                    }
                    .buttonStyle(.plain)
                } else {
                    Image(systemName: "book.closed")
                        .font(.system(size: 36, weight: .regular))
                        .foregroundStyle(.white.opacity(0.65))
                    Text(localization.text(viewModel.resultsHiddenAtTerminal(for: blockedWords.currentSnapshot)
                                          ? "feed.filterHidden"
                                          : "feed.empty.title"))
                        .font(.system(size: 19, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                    Text(localization.text("feed.empty.subtitle"))
                        .font(.system(size: 12.5))
                        .foregroundStyle(.white.opacity(0.62))
                        .multilineTextAlignment(.center)
                }
            }
            .padding(26)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .stroke(Color.white.opacity(0.18), lineWidth: 0.8)
            }
            .padding(.horizontal, 34)
        }
    }

    // MARK: - Small controls

    private func feedCircleButton(
        systemImage: String,
        label: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 40, height: 40)
                .background {
                    Circle()
                        .fill(.ultraThinMaterial)
                        .overlay(Circle().fill(Color.black.opacity(0.28)))
                }
                .overlay {
                    Circle().stroke(Color.white.opacity(0.24), lineWidth: 0.8)
                }
                .shadow(color: .black.opacity(0.32), radius: 10, y: 4)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func railButton(
        systemImage: String,
        label: String,
        tint: Color = .white,
        isBusy: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                ZStack {
                    Circle()
                        .fill(.ultraThinMaterial)
                        .overlay(Circle().fill(Color.black.opacity(0.26)))
                    Circle()
                        .stroke(Color.white.opacity(0.22), lineWidth: 0.8)
                    if isBusy {
                        ProgressView()
                            .controlSize(.small)
                            .tint(.white)
                    } else {
                        Image(systemName: systemImage)
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(tint)
                    }
                }
                .frame(width: 44, height: 44)
                .shadow(color: .black.opacity(0.28), radius: 9, y: 4)

                Text(label)
                    .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(1)
            }
            .frame(width: 56)
        }
        .buttonStyle(.plain)
        .disabled(isBusy)
    }

    private func feedPrimaryButton(
        title: String,
        systemImage: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(.system(size: 12, weight: .bold))
                Text(title)
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
            }
            .foregroundStyle(.black)
            .padding(.horizontal, 18)
            .padding(.vertical, 11)
            .background(Color.white.opacity(0.94), in: Capsule())
            .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
        }
        .buttonStyle(.plain)
    }

    private func feedSecondaryButton(
        title: String,
        systemImage: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(.system(size: 12, weight: .semibold))
                Text(title)
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
            .background {
                Capsule()
                    .fill(.ultraThinMaterial)
                    .overlay(Capsule().fill(Color.black.opacity(0.26)))
            }
            .overlay {
                Capsule().stroke(Color.white.opacity(0.24), lineWidth: 0.8)
            }
        }
        .buttonStyle(.plain)
    }

    // MARK: - Actions

    private func openDetail(_ comic: ComicSummary) {
        preferences.record(.open, comic: comic)
        interactedComicID = comic.id
        evaluatedPageIDs.insert(comic.id)
        selectedComicId = comic.id
    }

    private func askAgent(about comic: ComicSummary) {
        preferences.record(.open, comic: comic)
        interactedComicID = comic.id
        evaluatedPageIDs.insert(comic.id)
        let prompt = localization.text("feed.ask.prompt", comic.title)
        navigation.routeToChat(prompt: prompt)
    }

    private func toggleFavorite(_ comic: ComicSummary) {
        guard !favoriteBusyIDs.contains(comic.id) else { return }
        favoriteBusyIDs.insert(comic.id)
        let wasFavorited = preferences.isFavorited(comic.id)
        interactedComicID = comic.id
        evaluatedPageIDs.insert(comic.id)
        #if os(iOS)
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        #endif

        Task { @MainActor in
            defer { favoriteBusyIDs.remove(comic.id) }
            do {
                _ = try await PicaAPIService.shared.favoriteComic(id: comic.id)
                if wasFavorited {
                    preferences.record(.unfavorite, comic: comic)
                    showToast(localization.text("feed.unfavorited"))
                } else {
                    preferences.record(.favorite, comic: comic)
                    showToast(localization.text("feed.savedToast"))
                }
            } catch {
                showToast(localization.text("feed.errorToast"))
            }
        }
    }

    private func showToast(_ text: String) {
        toastMessage = text
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_700_000_000)
            if toastMessage == text {
                toastMessage = nil
            }
        }
    }

    // MARK: - Feed bookkeeping

    private func ensureCurrentComic(ids: [String]) {
        guard let first = ids.first else {
            currentComicID = nil
            return
        }
        if let currentComicID, ids.contains(currentComicID) {
            return
        }
        currentComicID = first
        pageEnteredAt = Date()
    }

    private func evaluateDeparture(from oldID: String?) {
        guard let oldID, !evaluatedPageIDs.contains(oldID) else { return }
        guard let comic = visibleComics.first(where: { $0.id == oldID }) else { return }
        evaluatedPageIDs.insert(oldID)
        guard interactedComicID != oldID else { return }
        let dwell = Date().timeIntervalSince(pageEnteredAt)
        if dwell >= 2.5 {
            preferences.record(.impression, comic: comic)
        } else if dwell < 0.9, viewModel.comics.count > 1 {
            preferences.record(.skip, comic: comic)
        }
    }

    private func loadMoreIfNeeded() {
        guard let currentComicID,
              let index = visibleComics.firstIndex(where: { $0.id == currentComicID }),
              index >= max(visibleComics.count - 2, 0) else { return }
        Task { await viewModel.loadNextPage() }
    }

    // MARK: - Routing & Agent content

    private func publishAgentPageContent() {
        let visible = visibleComics
        agentPageContent.publish(
            PicaAgentAdapters.pageContent(
                source: "home.\(viewModel.selectedMode.rawValue)",
                title: viewModel.navigationTitle,
                comics: visible,
                itemLimit: AgentPageContentSnapshot.maximumComicItems
            ),
            ownerID: pageContentOwnerID
        )
    }

    private func routePendingReader() {
        guard navigation.currentContext == .tab(AppTab.home.rawValue) else { return }
        guard let request = navigation.pendingReaderRequest else { return }
        selectedComicId = request.comicID
    }

    private func consumeAgentComicRoute() {
        guard navigation.currentContext == .tab(AppTab.home.rawValue),
              let comicID = navigation.consumePendingComic() else { return }
        if let comic = viewModel.comics.first(where: { $0.id == comicID }) {
            preferences.record(.open, comic: comic)
        }
        selectedComicId = comicID
    }
}

// MARK: - Artwork

/// Full-bleed cover with cinematic gradients. On wide screens the cover floats
/// as a portrait card over a blurred backdrop instead of being cropped.
private struct FeedArtworkView: View {
    let comic: ComicSummary

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                if comic.thumb.url.isEmpty {
                    fallbackCover
                } else if geometry.size.width > geometry.size.height * 1.05 {
                    ComicCoverImage(url: comic.thumb.url)
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .blur(radius: 26)
                        .opacity(0.55)
                        .clipped()

                    ComicCoverImage(url: comic.thumb.url)
                        .frame(
                            width: geometry.size.height * 0.62,
                            height: geometry.size.height * 0.84
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 30, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 30, style: .continuous)
                                .stroke(Color.white.opacity(0.16), lineWidth: 0.8)
                        }
                        .shadow(color: .black.opacity(0.45), radius: 30, y: 18)
                } else {
                    ComicCoverImage(url: comic.thumb.url)
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()
                }

                LinearGradient(
                    colors: [
                        Color.black.opacity(0.62),
                        Color.black.opacity(0.12),
                        .clear
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 260)
                .frame(maxHeight: .infinity, alignment: .top)

                LinearGradient(
                    colors: [
                        .clear,
                        Color.black.opacity(0.45),
                        Color.black.opacity(0.88)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 540)
                .frame(maxHeight: .infinity, alignment: .bottom)

                Color.black.opacity(0.08)
            }
        }
    }

    private var fallbackCover: some View {
        let seed = comic.id.utf8.reduce(0) { ($0 &* 31 &+ Int($1)) & 0xFFFF }
        let hue = Double(seed % 360) / 360
        return ZStack {
            LinearGradient(
                colors: [
                    Color(hue: hue, saturation: 0.42, brightness: 0.42),
                    Color(hue: hue, saturation: 0.55, brightness: 0.16)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Text(String(comic.title.prefix(1)))
                .font(.system(size: 120, weight: .black, design: .rounded))
                .foregroundStyle(.white.opacity(0.12))
        }
    }
}