import Combine
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// The immersive "推荐" surface. Each page fills the entire viewport via
/// `containerRelativeFrame` + `.scrollTargetBehavior(.paging)` so adjacent
/// comics never bleed into view, while the chrome stays inside system safe areas.
struct HomeRecommendedFeedView: View {
    @ObservedObject var viewModel: HomeViewModel
    @ObservedObject private var localization = AppLocalization.shared
    @ObservedObject private var preferences = FeedPreferenceStore.shared
    @ObservedObject private var autoPreviewSettings = FeedAutoPreviewStore.shared
    @ObservedObject private var appState = AppState.shared
    @StateObject private var autoPreview = FeedAutoPreviewController()
    @StateObject private var favoriteController = FeedFavoriteController()
    @EnvironmentObject private var navigation: AppNavigationCoordinator
    @EnvironmentObject private var blockedWords: UserDefaultsBlockedWordRepository
    @Environment(\.glassTabBarReservedHeight) private var tabBarReserved
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    let onOpenReader: (ComicSummary) -> Void
    let onOpenDetail: (ComicSummary) -> Void
    let onSearch: () -> Void
    let onShowCategories: () -> Void
    let onShowMemory: () -> Void
    var isCategoriesActive: Bool = false
    var onModeSelected: ((HomeDisplayMode) -> Void)? = nil
    var onStepMode: ((Int) -> Void)? = nil

    @State private var currentComicID: String?
    @State private var commentsComicID: String?
    @State private var toastMessage: String?
    @State private var pageEnteredAt = Date()
    @State private var interactedComicID: String?
    @State private var evaluatedPageIDs: Set<String> = []
    @State private var coverPreloadTask: Task<Void, Never>?

    private var visibleComics: [ComicSummary] {
        viewModel.visibleComics(for: blockedWords.currentSnapshot)
    }

    private var activeComic: ComicSummary? {
        if let currentComicID,
           let match = visibleComics.first(where: { $0.id == currentComicID }) {
            return match
        }
        return visibleComics.first
    }

    private var isCompactHeight: Bool {
        verticalSizeClass == .compact
    }

    var body: some View {
        ZStack {
            if visibleComics.isEmpty {
                feedStateView
                    .ignoresSafeArea()
            } else {
                pager
            }

            chromeOverlay
        }
        .background { AppTabBackground() }
        #if os(iOS)
        .toolbar(.hidden, for: .navigationBar)
        #endif
        .navigationDestination(item: $commentsComicID) { comicID in
            ComicCommentsView(comicID: comicID)
                .id(comicID)
        }
        .glassToast(
            message: toastMessage,
            systemImage: "checkmark.circle.fill",
            bottomPadding: tabBarReserved + 96
        )
        .onAppear {
            ensureCurrentComic(ids: visibleComics.map(\.id))
            pageEnteredAt = Date()
            preloadAdjacentCovers()
        }
        .onChange(of: visibleComics.map(\.id)) { _, ids in
            ensureCurrentComic(ids: ids)
            preloadAdjacentCovers()
            if viewModel.shouldLoadFilteredPage(for: blockedWords.currentSnapshot) {
                Task { await viewModel.loadNextPage() }
            }
        }
        .onChange(of: currentComicID) { oldValue, _ in
            evaluateDeparture(from: oldValue)
            pageEnteredAt = Date()
            interactedComicID = nil
            preloadAdjacentCovers()
            loadMoreIfNeeded()
        }
        .onChange(of: viewModel.isLoading) { _, isLoading in
            guard !isLoading else { return }
            if viewModel.shouldLoadFilteredPage(for: blockedWords.currentSnapshot) {
                Task { await viewModel.loadNextPage() }
            } else {
                loadMoreIfNeeded()
            }
        }
        .task(id: previewTaskKey) {
            guard autoPreviewSettings.isEnabled, let comic = activeComic else {
                autoPreview.stop()
                return
            }
            autoPreview.start(
                comicID: comic.id,
                interval: autoPreviewSettings.interval,
                quality: autoPreviewSettings.quality,
                pageCount: autoPreviewSettings.pageCount
            )
        }
        .onDisappear {
            autoPreview.stop()
            coverPreloadTask?.cancel()
            coverPreloadTask = nil
        }
        .onChange(of: appState.userProfile?.user.id) { _, _ in
            favoriteController.syncSessionIfNeeded()
        }
        .onChange(of: appState.sessionGeneration) { _, _ in
            favoriteController.syncSessionIfNeeded()
        }
        .task(id: favoriteReconcileKey) {
            #if DEBUG
            if HomeUITestFixtures.isEnabled || ScreenshotMockMode.isEnabled { return }
            #endif
            guard let comicID = activeComic?.id else { return }
            await favoriteController.reconcileIfNeeded(comicID: comicID)
        }
    }

    private var favoriteReconcileKey: String {
        "\(appState.sessionGeneration)|\(appState.userProfile?.user.id ?? "signedOut")|\(activeComic?.id ?? "none")"
    }

    private var previewTaskKey: String {
        let comicID = activeComic?.id ?? "none"
        return "\(comicID)|\(autoPreviewSettings.isEnabled)|\(autoPreviewSettings.interval.rawValue)|\(autoPreviewSettings.quality.rawValue)|\(autoPreviewSettings.pageCount)"
    }

    // MARK: - Pager

    private var pager: some View {
        let comics = visibleComics
        let activeIndex = currentComicID.flatMap { id in
            comics.firstIndex(where: { $0.id == id })
        } ?? 0
        let readHint = localization.text("feed.read")

        return ScrollView(.vertical, showsIndicators: false) {
            LazyVStack(spacing: 0) {
                ForEach(Array(comics.enumerated()), id: \.element.id) { index, comic in
                    let isWithinRenderWindow = abs(index - activeIndex) <= 2
                    let isActive = index == activeIndex
                    ZStack {
                        RecommendedFeedPageView(
                            comic: comic,
                            isWithinRenderWindow: isWithinRenderWindow,
                            isActive: isActive,
                            tapHint: readHint,
                            onOpenReader: openReader
                        )
                        .equatable()

                        if isActive {
                            RecommendedFeedAutoPreviewOverlay(
                                comicID: comic.id,
                                autoPreview: autoPreview,
                                autoPreviewSettings: autoPreviewSettings
                            )
                        }
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("feedPage.\(comic.id)")
                    .containerRelativeFrame([.horizontal, .vertical])
                    .clipped()
                    .id(comic.id)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $currentComicID)
        .scrollIndicators(.hidden)
        .contentMargins(.all, 0, for: .scrollContent)
        .contentMargins(.all, 0, for: .scrollIndicators)
        .almaScrollEdgeEffectHidden()
        .ignoresSafeArea()
        .accessibilityIdentifier("recommendedFeedScroll")
        .homeModeSwipe { direction in
            onStepMode?(direction)
        }
        .onAppear {
            ensureCurrentComic(ids: comics.map(\.id))
        }
    }

    // MARK: - Chrome

    private var chromeOverlay: some View {
        VStack(spacing: 0) {
            VStack(spacing: isCompactHeight ? 6 : 8) {
                topChrome(style: visibleComics.isEmpty ? .standard : .immersive)
                previewStatusBadge
            }
            .frame(maxWidth: .infinity)

            Spacer(minLength: 8)

            if !visibleComics.isEmpty {
                bottomChrome
            }
        }
    }

    @ViewBuilder
    private var previewStatusBadge: some View {
        if autoPreviewSettings.isEnabled,
           let activeComic,
           autoPreview.comicID == activeComic.id {
            if autoPreview.hasImages,
               autoPreview.images.indices.contains(autoPreview.currentIndex) {
                FeedAutoPreviewCounterBadge(
                    index: autoPreview.currentIndex,
                    total: autoPreview.images.count
                )
                .transition(.opacity)
            } else if autoPreview.isLoading {
                FeedAutoPreviewLoadingBadge()
                    .transition(.opacity)
            }
        }
    }

    private func topChrome(style: HomeModeSelector.Style) -> some View {
        HomeHeaderBlock(
            viewModel: viewModel,
            style: style,
            isCategoriesActive: isCategoriesActive,
            onSearch: onSearch,
            onShowCategories: onShowCategories,
            onShowMemory: onShowMemory,
            onModeSelected: onModeSelected
        )
    }

    @ViewBuilder
    private var bottomChrome: some View {
        if let comic = activeComic {
            HStack(alignment: .bottom, spacing: 12) {
                VStack(alignment: .leading, spacing: isCompactHeight ? 6 : 10) {
                    if !isCompactHeight, !(comic.tags + comic.categories).isEmpty {
                        HStack(spacing: 6) {
                            ForEach(Array((comic.tags + comic.categories).prefix(3)), id: \.self) { tag in
                                Text(tag)
                                    .font(.system(size: 11, weight: .medium))
                                    .lineLimit(1)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4)
                                    .almaGlassEffect(
                                        in: Capsule(),
                                        variant: .clear,
                                        fallbackFill: AnyShapeStyle(Color.clear),
                                        fallbackTint: .clear,
                                        fallbackStroke: Color.white.opacity(0.22)
                                    )
                            }
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { openReader(comic) }
                    }

                    Text(comic.title)
                        .font(.system(size: isCompactHeight ? 20 : 30, weight: .bold, design: .rounded))
                        .lineLimit(isCompactHeight ? 1 : 2)
                        .multilineTextAlignment(.leading)
                        .shadow(color: .black.opacity(0.45), radius: 10, y: 2)
                        .contentShape(Rectangle())
                        .onTapGesture { openReader(comic) }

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
                        .contentShape(Rectangle())
                        .onTapGesture { openReader(comic) }
                    }

                    HStack(spacing: 9) {
                        feedPrimaryButton(
                            title: localization.text("feed.read"),
                            systemImage: "play.fill"
                        ) {
                            openReader(comic)
                        }
                        .accessibilityIdentifier("feedPrimaryReadButton")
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

                LiquidGlassGroup(spacing: isCompactHeight ? 10 : 12) {
                    if isCompactHeight {
                        HStack(spacing: 10) {
                            favoriteRailButton(for: comic)
                            commentsRailButton(for: comic)
                            detailRailButton(for: comic)
                        }
                    } else {
                        VStack(spacing: 14) {
                            favoriteRailButton(for: comic)
                            commentsRailButton(for: comic)
                            detailRailButton(for: comic)
                            askRailButton(for: comic)
                        }
                    }
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, ComicGridLayout.horizontalPadding)
            .padding(.bottom, tabBarReserved + 6)
            .shadow(color: .black.opacity(0.35), radius: 12, y: 3)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("feedBottomChrome")
        }
    }

    private func favoriteRailButton(for comic: ComicSummary) -> some View {
        railButton(
            systemImage: preferences.isFavorited(comic.id) ? "heart.fill" : "heart",
            label: preferences.isFavorited(comic.id)
                ? localization.text("feed.favorited")
                : localization.text("feed.favorite"),
            tint: preferences.isFavorited(comic.id) ? Color.pink : Color.white,
            isBusy: favoriteController.isBusy(comic.id)
        ) {
            toggleFavorite(comic)
        }
    }

    private func commentsRailButton(for comic: ComicSummary) -> some View {
        railButton(
            systemImage: "bubble.left",
            label: localization.text("feed.comments")
        ) {
            interactedComicID = comic.id
            commentsComicID = comic.id
        }
    }

    private func detailRailButton(for comic: ComicSummary) -> some View {
        railButton(
            systemImage: "text.book.closed",
            label: localization.text("feed.detail")
        ) {
            openDetail(comic)
        }
    }

    private func askRailButton(for comic: ComicSummary) -> some View {
        railButton(
            systemImage: "sparkles",
            label: localization.text("feed.ask")
        ) {
            askAgent(about: comic)
        }
    }

    private var feedStateView: some View {
        ZStack {
            VStack(spacing: 14) {
                if viewModel.isLoading {
                    ProgressView()
                        .controlSize(.large)
                        .tint(Color.almaMint)
                    Text(localization.text("feed.loading"))
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.secondary)
                } else if let errorMessage = viewModel.errorMessage {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 34, weight: .medium))
                        .foregroundStyle(.orange)
                    Text(localization.text("feed.error"))
                        .font(.system(size: 19, weight: .bold, design: .rounded))
                        .foregroundStyle(.primary)
                    Text(errorMessage)
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .lineLimit(4)
                    Button {
                        Task { await viewModel.loadComics(reset: true) }
                    } label: {
                        Text(localization.text("common.reload"))
                            .font(.system(size: 14, weight: .semibold))
                    }
                    .buttonStyle(.borderedProminent)
                } else {
                    Image(systemName: "book.closed")
                        .font(.system(size: 36, weight: .regular))
                        .foregroundStyle(.secondary.opacity(0.65))
                    Text(localization.text(viewModel.resultsHiddenAtTerminal(for: blockedWords.currentSnapshot)
                                          ? "feed.filterHidden"
                                          : "feed.empty.title"))
                        .font(.system(size: 19, weight: .bold, design: .rounded))
                        .foregroundStyle(.primary)
                    Text(localization.text("feed.empty.subtitle"))
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            }
            .padding(26)
            .almaGlassEffect(
                in: RoundedRectangle(cornerRadius: 28, style: .continuous),
                fallbackTint: Color.almaMint.opacity(0.08),
                fallbackStroke: Color.primary.opacity(0.10)
            )
            .padding(.horizontal, 34)
        }
        .background { AppTabBackground() }
    }

    // MARK: - Small controls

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
                    if isBusy {
                        ProgressView()
                            .controlSize(.small)
                            .tint(.white)
                    } else {
                        Image(systemName: systemImage)
                            .font(.system(size: AppIconTokens.feedRailGlyphSize, weight: .semibold))
                            .foregroundStyle(tint)
                    }
                }
                .frame(width: AppIconTokens.feedRailButtonSize, height: AppIconTokens.feedRailButtonSize)
                .almaGlassEffect(
                    in: Circle(),
                    variant: .clear,
                    interactive: true,
                    fallbackFill: AnyShapeStyle(Color.clear),
                    fallbackTint: .clear,
                    fallbackStroke: Color.white.opacity(0.26)
                )
                .shadow(color: .black.opacity(0.12), radius: 6, y: 2)

                Text(label)
                    .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(1)
            }
            .frame(width: 56)
            .contentShape(Rectangle())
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
            .foregroundStyle(.white)
            .padding(.horizontal, 18)
            .padding(.vertical, 11)
            .almaGlassEffect(
                in: Capsule(),
                tint: Color.almaMint,
                interactive: true,
                fallbackFill: AnyShapeStyle(Color.almaMint),
                fallbackStroke: Color.white.opacity(0.24)
            )
            .contentShape(Capsule())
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
            .almaGlassEffect(
                in: Capsule(),
                variant: .clear,
                interactive: true,
                fallbackFill: AnyShapeStyle(Color.clear),
                fallbackTint: .clear,
                fallbackStroke: Color.white.opacity(0.26)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Actions

    private func openReader(_ comic: ComicSummary) {
        interactedComicID = comic.id
        evaluatedPageIDs.insert(comic.id)
        onOpenReader(comic)
    }

    private func openDetail(_ comic: ComicSummary) {
        interactedComicID = comic.id
        evaluatedPageIDs.insert(comic.id)
        onOpenDetail(comic)
    }

    private func askAgent(about comic: ComicSummary) {
        preferences.record(.open, comic: comic)
        interactedComicID = comic.id
        evaluatedPageIDs.insert(comic.id)
        navigation.routeToChat(
            prompt: localization.text("feed.ask.prompt", comic.title)
        )
    }

    private func toggleFavorite(_ comic: ComicSummary) {
        guard appState.isLoggedIn, !favoriteController.isBusy(comic.id) else { return }
        interactedComicID = comic.id
        evaluatedPageIDs.insert(comic.id)
        #if os(iOS)
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        #endif

        Task { @MainActor in
            switch await favoriteController.toggleFavorite(comic) {
            case .favorited:
                showToast(localization.text("feed.savedToast"))
            case .unfavorited:
                showToast(localization.text("feed.unfavorited"))
            case .failed:
                showToast(localization.text("feed.errorToast"))
            case .discarded:
                break
            }
        }
    }

    nonisolated static func resolvedFavoriteToggleOutcome(action: String, wasFavorited: Bool) -> Bool {
        switch action.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "favourite", "favorite":
            return true
        case "un_favourite", "unfavourite", "unfavorite":
            return false
        default:
            return !wasFavorited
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

    private func preloadAdjacentCovers() {
        let comics = visibleComics
        guard !comics.isEmpty else {
            coverPreloadTask?.cancel()
            coverPreloadTask = nil
            return
        }
        let activeIndex = currentComicID.flatMap { id in
            comics.firstIndex(where: { $0.id == id })
        } ?? 0
        let candidateIndices = [
            activeIndex + 1,
            activeIndex + 2,
            activeIndex + 3,
            activeIndex - 1
        ]
        let urls = candidateIndices.compactMap { index -> String? in
            guard comics.indices.contains(index) else { return nil }
            let url = comics[index].thumb.url
            return url.isEmpty ? nil : url
        }
        coverPreloadTask?.cancel()
        guard !urls.isEmpty else {
            coverPreloadTask = nil
            return
        }
        let maxDimension = FeedArtworkView.preferredMaximumPixelDimension
        coverPreloadTask = Task(priority: .utility) {
            await ImageLoader.shared.preload(
                urls: urls,
                maximumPixelDimension: maxDimension
            )
        }
    }

    private func loadMoreIfNeeded() {
        guard let currentComicID,
              let index = visibleComics.firstIndex(where: { $0.id == currentComicID }),
              index >= max(visibleComics.count - 6, 0) else { return }
        Task { await viewModel.loadNextPage() }
    }

}

nonisolated enum FavoriteToggleOutcome: Equatable, Sendable {
    case favorited
    case unfavorited
    case failed
    case discarded
}

/// Coordinates background favorite reconciliation and explicit favorite toggles
/// with both per-comic mutation revisions and the originating session.
@MainActor
final class FeedFavoriteController: ObservableObject {
    private let appState: AppState
    private let preferences: FeedPreferenceStore
    private let detailFetcher: @Sendable (String, UInt64) async throws -> ComicDetail
    private let favoriteToggler: @Sendable (String, UInt64) async throws -> ActionResponse

    @Published private var busySessionsByComicID: [String: UInt64] = [:]
    private(set) var reconciledComicIDs: Set<String> = []
    private var mutationRevisions: [String: UInt64] = [:]
    private var trackedSessionGeneration: UInt64?
    private var trackedAccountID: String?
    private var recoveryTasks: [String: Task<Void, Never>] = [:]
    private var cancellables: Set<AnyCancellable> = []

    init(
        appState: AppState? = nil,
        preferences: FeedPreferenceStore? = nil,
        detailFetcher: @escaping @Sendable (String, UInt64) async throws -> ComicDetail = { id, generation in
            try await PicaAPIService.shared.fetchComicDetail(id: id, generation: generation)
        },
        favoriteToggler: @escaping @Sendable (String, UInt64) async throws -> ActionResponse = { id, generation in
            try await PicaAPIService.shared.favoriteComic(id: id, generation: generation)
        }
    ) {
        let appState = appState ?? .shared
        let preferences = preferences ?? .shared
        self.appState = appState
        self.preferences = preferences
        self.detailFetcher = detailFetcher
        self.favoriteToggler = favoriteToggler
        self.trackedSessionGeneration = appState.isLoggedIn ? appState.sessionGeneration : nil
        self.trackedAccountID = Self.normalizedAccountID(for: appState)
        appState.$sessionGeneration
            .dropFirst()
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.syncSessionIfNeeded()
                }
            }
            .store(in: &cancellables)
        appState.$userProfile
            .dropFirst()
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.syncSessionIfNeeded()
                }
            }
            .store(in: &cancellables)
    }

    nonisolated deinit {}

    private static func normalizedAccountID(for appState: AppState) -> String? {
        let trimmed = appState.userProfile?.user.id.trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmed?.isEmpty == false) ? trimmed : nil
    }

    func syncSessionIfNeeded() {
        let currentSession = appState.isLoggedIn ? appState.sessionGeneration : nil
        let currentAccountID = Self.normalizedAccountID(for: appState)
        if trackedSessionGeneration != currentSession {
            trackedSessionGeneration = currentSession
            trackedAccountID = currentAccountID
            recoveryTasks.values.forEach { $0.cancel() }
            recoveryTasks.removeAll()
            reconciledComicIDs.removeAll()
            busySessionsByComicID.removeAll()
            mutationRevisions.removeAll()
        } else if trackedAccountID != currentAccountID {
            trackedAccountID = currentAccountID
            recoveryTasks.values.forEach { $0.cancel() }
            recoveryTasks.removeAll()
            reconciledComicIDs.removeAll()
        }
    }

    func isBusy(_ comicID: String) -> Bool {
        appState.isLoggedIn && busySessionsByComicID[comicID] == appState.sessionGeneration
    }

    #if DEBUG
    func waitForPendingRecoveryForTesting(comicID: String) async {
        await recoveryTasks[comicID]?.value
    }
    #endif

    @discardableResult
    func reconcileIfNeeded(
        comicID: String,
        debounceNanoseconds: UInt64 = 250_000_000
    ) async -> Bool {
        syncSessionIfNeeded()
        guard appState.isLoggedIn else { return false }
        let capturedSession = appState.sessionGeneration
        let capturedAccountID = Self.normalizedAccountID(for: appState)
        guard !isBusy(comicID), !reconciledComicIDs.contains(comicID) else { return false }
        let capturedRevision = mutationRevisions[comicID, default: 0]

        if debounceNanoseconds > 0 {
            try? await Task.sleep(nanoseconds: debounceNanoseconds)
        }
        guard !Task.isCancelled,
              appState.isCurrentAuthenticatedSession(capturedSession),
              Self.normalizedAccountID(for: appState) == capturedAccountID,
              !isBusy(comicID),
              mutationRevisions[comicID, default: 0] == capturedRevision else {
            return false
        }

        guard let detail = try? await detailFetcher(comicID, capturedSession),
              !Task.isCancelled,
              appState.isCurrentAuthenticatedSession(capturedSession),
              Self.normalizedAccountID(for: appState) == capturedAccountID,
              !isBusy(comicID),
              mutationRevisions[comicID, default: 0] == capturedRevision else {
            return false
        }

        reconciledComicIDs.insert(comicID)
        preferences.reconcileFavorite(comicID: comicID, isFavorited: detail.isFavourite)
        return true
    }

    @discardableResult
    func toggleFavorite(_ comic: ComicSummary) async -> FavoriteToggleOutcome {
        syncSessionIfNeeded()
        guard appState.isLoggedIn else { return .discarded }
        let capturedSession = appState.sessionGeneration
        guard !isBusy(comic.id) else { return .discarded }

        recoveryTasks[comic.id]?.cancel()
        recoveryTasks.removeValue(forKey: comic.id)
        busySessionsByComicID[comic.id] = capturedSession
        mutationRevisions[comic.id, default: 0] &+= 1
        defer {
            if busySessionsByComicID[comic.id] == capturedSession {
                busySessionsByComicID.removeValue(forKey: comic.id)
            }
        }

        do {
            // `comics/{id}/favourite` toggles, so the direction has to come
            // from the server. The local set is only seeded from page 1 of
            // `users/favourite` and never pruned, which made the app send the
            // opposite toggle, record the opposite signal, and show a heart
            // that disagreed with the server.
            let wasFavorited = try await detailFetcher(comic.id, capturedSession).isFavourite
            guard appState.isCurrentAuthenticatedSession(capturedSession) else {
                return .discarded
            }
            preferences.reconcileFavorite(comicID: comic.id, isFavorited: wasFavorited)

            let response = try await favoriteToggler(comic.id, capturedSession)
            guard appState.isCurrentAuthenticatedSession(capturedSession) else {
                return .discarded
            }
            let isNowFavorited = HomeRecommendedFeedView.resolvedFavoriteToggleOutcome(
                action: response.action,
                wasFavorited: wasFavorited
            )
            reconciledComicIDs.insert(comic.id)
            if isNowFavorited {
                preferences.record(.favorite, comic: comic)
                return .favorited
            } else {
                preferences.record(.unfavorite, comic: comic)
                return .unfavorited
            }
        } catch {
            guard appState.isCurrentAuthenticatedSession(capturedSession) else {
                return .discarded
            }
            reconciledComicIDs.remove(comic.id)
            if busySessionsByComicID[comic.id] == capturedSession {
                busySessionsByComicID.removeValue(forKey: comic.id)
            }
            let comicID = comic.id
            recoveryTasks[comicID]?.cancel()
            recoveryTasks[comicID] = Task { @MainActor [weak self] in
                guard let self else { return }
                _ = await self.reconcileIfNeeded(comicID: comicID, debounceNanoseconds: 0)
                if !Task.isCancelled {
                    self.recoveryTasks.removeValue(forKey: comicID)
                }
            }
            return .failed
        }
    }
}

// MARK: - Artwork

private struct RecommendedFeedPageView: View, Equatable {
    let comic: ComicSummary
    let isWithinRenderWindow: Bool
    let isActive: Bool
    let tapHint: String
    let onOpenReader: (ComicSummary) -> Void

    static func == (lhs: RecommendedFeedPageView, rhs: RecommendedFeedPageView) -> Bool {
        lhs.comic.id == rhs.comic.id
            && lhs.comic.thumb.url == rhs.comic.thumb.url
            && lhs.comic.title == rhs.comic.title
            && lhs.isWithinRenderWindow == rhs.isWithinRenderWindow
            && lhs.isActive == rhs.isActive
            && lhs.tapHint == rhs.tapHint
    }

    var body: some View {
        if isWithinRenderWindow {
            FeedArtworkView(comic: comic)
                .contentShape(Rectangle())
                .onTapGesture {
                    onOpenReader(comic)
                }
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel(comic.title)
                .accessibilityHint(tapHint)
                .accessibilityIdentifier("feedArtwork.\(comic.id)")
        } else {
            Color.black
        }
    }
}

private struct RecommendedFeedAutoPreviewOverlay: View {
    let comicID: String
    @ObservedObject var autoPreview: FeedAutoPreviewController
    @ObservedObject var autoPreviewSettings: FeedAutoPreviewStore

    var body: some View {
        Group {
            if autoPreviewSettings.isEnabled,
               autoPreview.comicID == comicID,
               autoPreview.hasImages,
               autoPreview.images.indices.contains(autoPreview.currentIndex) {
                FeedAutoPreviewMediaView(
                    image: autoPreview.images[autoPreview.currentIndex],
                    imageQuality: autoPreviewSettings.quality
                )
                .id("\(comicID)-\(autoPreview.currentIndex)")
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: autoPreview.hasImages)
        .animation(.easeInOut(duration: 0.25), value: autoPreview.currentIndex)
    }
}

/// Full-bleed cover with cinematic gradients. The cover always fills its page
/// uniformly so iPhone, iPad, Mac, and visionOS windows show zero distortion or letterboxing.
struct FeedArtworkView: View {
    static var preferredMaximumPixelDimension: Int {
        #if os(iOS)
        1_536
        #else
        2_048
        #endif
    }

    let comic: ComicSummary

    var body: some View {
        ZStack {
            if comic.thumb.url.isEmpty {
                fallbackCover
            } else {
                ComicCoverImage(
                    url: comic.thumb.url,
                    contentMode: .fill,
                    maximumPixelDimension: Self.preferredMaximumPixelDimension
                )
            }

            FullBleedScrimOverlay()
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