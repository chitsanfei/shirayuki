import Combine
import SwiftUI

/// Data source represented by the shared paginated comic browser.
enum ComicsBrowserSource: Hashable, Identifiable, Sendable {
    case category(String)
    case favorites
    
    var id: String {
        switch self {
        case .category(let name):
            return "category:\(name)"
        case .favorites:
            return "favorites"
        }
    }
    
    var isFavorites: Bool {
        if case .favorites = self { return true }
        return false
    }

    var title: String {
        switch self {
        case .category(let name):
            return name
        case .favorites:
            return AppLocalization.text("browser.favorites.title")
        }
    }
    
    var emptyTitle: String {
        switch self {
        case .category:
            return AppLocalization.text("browser.empty.comics")
        case .favorites:
            return AppLocalization.text("browser.empty.favorites")
        }
    }
    
    var emptySubtitle: String {
        switch self {
        case .category(let name):
            return AppLocalization.text("browser.empty.category.subtitle", name)
        case .favorites:
            return AppLocalization.text("browser.empty.favorites.subtitle")
        }
    }

    var supportedSortTypes: [ComicSortType] {
        switch self {
        case .category:
            return ComicSortType.allCases
        case .favorites:
            return []
        }
    }
}

/// Loads and paginates comics for a configured browser source.
@MainActor
final class ComicsBrowserViewModel: ObservableViewModel {
    @Published var comics: [ComicSummary] = []
    @Published var isLoading = false
    @Published var errorMessage: String?
    @Published var currentPage = 1
    @Published var totalPages = 1
    @Published private(set) var sortType: ComicSortType
    @Published private(set) var lastLoadedPageIDs: [String] = []
    @Published private(set) var lastEvaluatedBlockedRevision: UInt64 = 0
    
    let source: ComicsBrowserSource
    private let appState: AppState
    private let comicsFetcher: @Sendable (ComicsPayload) async throws -> ComicsList
    private let favoritesFetcher: @Sendable (Int, ComicSortType, UInt64) async throws -> ComicsList
    private var observedSessionGeneration: UInt64
    private var sessionCancellable: AnyCancellable?
    private var loadToken = UUID()
    private var activeLoadTask: Task<Void, Never>?
    private var activeLoadTaskToken: UUID?
    
    init(
        source: ComicsBrowserSource,
        initialSort: ComicSortType = .dd,
        appState: AppState? = nil,
        comicsFetcher: @escaping @Sendable (ComicsPayload) async throws -> ComicsList = { payload in
            try await PicaAPIService.shared.fetchComics(payload: payload)
        },
        favoritesFetcher: @escaping @Sendable (Int, ComicSortType, UInt64) async throws -> ComicsList = { page, sort, generation in
            try await PicaAPIService.shared.fetchFavoriteComics(page: page, sort: sort, generation: generation)
        }
    ) {
        let appState = appState ?? .shared
        self.source = source
        self.sortType = initialSort
        self.appState = appState
        self.comicsFetcher = comicsFetcher
        self.favoritesFetcher = favoritesFetcher
        self.observedSessionGeneration = appState.sessionGeneration
        self.sessionCancellable = appState.$sessionGeneration
            .dropFirst()
            .sink { [weak self] generation in
                guard let self, self.observedSessionGeneration != generation else { return }
                self.observedSessionGeneration = generation
                if case .favorites = self.source {
                    self.activeLoadTask?.cancel()
                    self.activeLoadTask = nil
                    self.activeLoadTaskToken = nil
                    self.loadToken = UUID()
                    self.comics = []
                    self.currentPage = 1
                    self.totalPages = 1
                    self.lastLoadedPageIDs = []
                    self.errorMessage = nil
                    self.isLoading = false
                }
            }
    }

    nonisolated deinit {}

    func selectSort(_ newSort: ComicSortType) async {
        guard newSort != sortType else { return }
        sortType = newSort
        await load(reset: true)
    }
    
    func load(reset: Bool = false) async {
        if reset {
            activeLoadTask?.cancel()
            activeLoadTask = nil
            activeLoadTaskToken = nil
            currentPage = 1
            totalPages = 1
            comics = []
            lastLoadedPageIDs = []
        }

        let targetPage = reset ? 1 : currentPage + 1
        let capturedSession = appState.sessionGeneration
        let capturedSort = sortType
        let token = UUID()
        loadToken = token
        isLoading = true
        errorMessage = nil

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performLoad(
                reset: reset,
                page: targetPage,
                sort: capturedSort,
                token: token,
                capturedSession: capturedSession
            )
        }
        activeLoadTask = task
        activeLoadTaskToken = token

        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, self.activeLoadTaskToken == token else { return }
                task.cancel()
            }
        }

        if activeLoadTaskToken == token {
            activeLoadTask = nil
            activeLoadTaskToken = nil
        }
    }

    private func performLoad(
        reset: Bool,
        page: Int,
        sort: ComicSortType,
        token: UUID,
        capturedSession: UInt64
    ) async {
        defer {
            if loadToken == token {
                // Categories are public, so a session change must not leave
                // `isLoading` stuck and block later pagination. Favorites still
                // belong to the captured session only.
                if source.isFavorites {
                    if appState.sessionGeneration == capturedSession {
                        isLoading = false
                    }
                } else {
                    isLoading = false
                }
            }
        }

        do {
            let result: ComicsList
            switch source {
            case .category(let category):
                result = try await comicsFetcher(
                    ComicsPayload(
                        page: page,
                        c: category,
                        s: sort,
                        t: nil,
                        a: nil,
                        ct: nil,
                        ca: nil
                    )
                )
            case .favorites:
                guard appState.isLoggedIn else {
                    guard loadToken == token else { return }
                    comics = []
                    currentPage = 1
                    totalPages = 1
                    return
                }
                result = try await favoritesFetcher(page, sort, capturedSession)
                guard appState.isCurrentAuthenticatedSession(capturedSession) else { return }
            }

            guard !Task.isCancelled, loadToken == token else { return }

            if reset {
                comics = result.docs
            } else {
                comics.append(contentsOf: result.docs)
            }
            lastLoadedPageIDs = result.docs.map(\.id)

            currentPage = result.page
            totalPages = result.pages
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, loadToken == token else { return }
            if case .favorites = source, !appState.isCurrentAuthenticatedSession(capturedSession) {
                return
            }
            handleError(error)
        }
    }

    func loadNextPage() async {
        guard !isLoading, currentPage < totalPages else { return }
        await load(reset: false)
    }

    func visibleComics(for snapshot: BlockedWordSnapshot) -> [ComicSummary] {
        PicaAgentAdapters.visibleComics(comics, snapshot: snapshot)
    }

    func shouldLoadFilteredPage(for snapshot: BlockedWordSnapshot) -> Bool {
        guard !isLoading, currentPage < totalPages else { return false }
        let latestIDs = Set(lastLoadedPageIDs)
        let latest = comics.filter { latestIDs.contains($0.id) }
        return !latest.isEmpty && PicaAgentAdapters.visibleComics(latest, snapshot: snapshot).isEmpty
    }

    func resultsHiddenAtTerminal(for snapshot: BlockedWordSnapshot) -> Bool {
        !comics.isEmpty && currentPage >= totalPages && visibleComics(for: snapshot).isEmpty
    }

    func recordBlockedRevision(_ revision: UInt64) {
        lastEvaluatedBlockedRevision = revision
    }
}

/// Shared list screen for categories and account favorites.
struct ComicsBrowserView: View {
    let source: ComicsBrowserSource

    @StateObject private var viewModel: ComicsBrowserViewModel
    @ObservedObject private var localization = AppLocalization.shared
    @EnvironmentObject private var navigation: AppNavigationCoordinator
    @EnvironmentObject private var blockedWords: UserDefaultsBlockedWordRepository
    @EnvironmentObject private var agentPageContent: AgentPageContentStore
    @State private var pageContentOwnerID = UUID()
    @State private var selectedComicId: String?

    init(source: ComicsBrowserSource) {
        self.source = source
        _viewModel = StateObject(wrappedValue: ComicsBrowserViewModel(source: source))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if !source.supportedSortTypes.isEmpty {
                    sortBar
                }

                VStack(alignment: .leading, spacing: 20) {
                    if let errorMessage = viewModel.errorMessage, visibleComics.isEmpty, !viewModel.isLoading {
                        ComicCollectionStateView(
                            mode: .error(
                                icon: "exclamationmark.triangle",
                                message: errorMessage,
                                reloadTitle: localization.text("common.reload"),
                                onReload: {
                                    Task { await viewModel.load(reset: true) }
                                }
                            )
                        )
                    } else if viewModel.comics.isEmpty, viewModel.isLoading {
                        ComicSelectionGridSkeleton()
                    } else if visibleComics.isEmpty {
                        let hiddenByFilter = viewModel.resultsHiddenAtTerminal(for: blockedWords.currentSnapshot)
                        ComicCollectionStateView(
                            mode: .empty(
                                icon: source == .favorites ? "heart.slash" : "book.closed",
                                title: hiddenByFilter ? localization.text("contentFilter.resultsHidden") : source.emptyTitle,
                                subtitle: hiddenByFilter ? nil : source.emptySubtitle
                            ),
                            minHeight: 240
                        )
                    } else {
                        ComicSelectionGrid(visibleComics, id: \.id) { comic in
                            ComicCard(comic: comic)
                                .contentShape(Rectangle())
                                .onTapGesture { selectedComicId = comic.id }
                                .onAppear {
                                    guard comic.id == visibleComics.last?.id else { return }
                                    Task { await viewModel.loadNextPage() }
                                }
                        }
                    }

                    if viewModel.shouldLoadFilteredPage(for: blockedWords.currentSnapshot) {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .onAppear { Task { await viewModel.loadNextPage() } }
                    }
                }
                .padding(.horizontal, ComicGridLayout.horizontalPadding)
            }
            .padding(.top, 12)
            .padding(.bottom, 28)
        }
        .navigationTitle(source.title)
        #if os(iOS)
        .toolbar(.visible, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        #endif
        #if os(iOS)
        .navigationBarTitleDisplayMode(.large)
        #endif
        .navigationDestination(item: $selectedComicId) { comicId in
            ComicDetailView(comicId: comicId)
        }
        .refreshable { await viewModel.load(reset: true) }
        .task {
            guard viewModel.comics.isEmpty else { return }
            await viewModel.load(reset: true)
        }
        .agentPageContext(.tab("browser:\(source.id)"))
        .onAppear {
            publishAgentPageContent()
        }
        .onChange(of: navigation.pendingComicID) { _, _ in
            guard navigation.currentContext == .tab("browser:\(source.id)"),
                  let comicID = navigation.consumePendingComic() else { return }
            selectedComicId = comicID
        }
        .onChange(of: blockedWords.currentSnapshot.revision) { _, revision in
            viewModel.recordBlockedRevision(revision)
            publishAgentPageContent()
        }
        .onChange(of: viewModel.comics.map(\.id)) { _, _ in
            publishAgentPageContent()
        }
        .onDisappear {
            agentPageContent.clear(ownerID: pageContentOwnerID)
        }
    }

    private var sortBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LiquidGlassGroup(spacing: 8) {
                HStack(spacing: 8) {
                    ForEach(source.supportedSortTypes) { sort in
                        sortChip(sort)
                    }
                    if viewModel.isLoading, !viewModel.comics.isEmpty {
                        ProgressView()
                            .controlSize(.small)
                            .tint(Color.almaMint)
                            .padding(.leading, 4)
                    }
                }
                .fixedSize(horizontal: true, vertical: false)
            }
            .padding(.horizontal, ComicGridLayout.horizontalPadding)
            .padding(.vertical, 1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .scrollClipDisabled()
        .accessibilityIdentifier("comicsBrowserSortBar")
    }

    private func sortChip(_ sort: ComicSortType) -> some View {
        let isSelected = viewModel.sortType == sort
        return Button {
            Task { await viewModel.selectSort(sort) }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: sort.browserSymbolName)
                    .font(.system(size: AppIconTokens.chipSymbolSize, weight: .semibold))
                Text(localization.text("sort.\(sort.rawValue)"))
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(isSelected ? Color.white : Color.primary)
            .padding(.horizontal, 14)
            .padding(.vertical, 7.5)
            .almaGlassEffect(
                in: Capsule(style: .continuous),
                variant: isSelected ? .regular : .clear,
                tint: isSelected ? Color.almaMint.opacity(0.88) : nil,
                interactive: true,
                fallbackFill: isSelected
                    ? AnyShapeStyle(Color.almaMint.opacity(0.92))
                    : AnyShapeStyle(Color.clear),
                fallbackTint: .clear,
                fallbackStroke: isSelected
                    ? Color.white.opacity(0.28)
                    : Color.primary.opacity(0.14)
            )
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("comicsBrowserSortChip.\(sort.rawValue)")
    }

    private func publishAgentPageContent() {
        let sourceName = switch source {
        case let .category(name): "category.\(name)"
        case .favorites: "favorites"
        }
        agentPageContent.publish(
            PicaAgentAdapters.pageContent(
                source: sourceName,
                title: source.title,
                comics: visibleComics,
                itemLimit: AgentPageContentSnapshot.maximumComicItems
            ),
            ownerID: pageContentOwnerID
        )
    }

    private var visibleComics: [ComicSummary] {
        viewModel.visibleComics(for: blockedWords.currentSnapshot)
    }
}

private extension ComicSortType {
    var browserSymbolName: String {
        switch self {
        case .dd: return "clock"
        case .da: return "clock.arrow.circlepath"
        case .ld: return "heart"
        case .vd: return "eye"
        }
    }
}
