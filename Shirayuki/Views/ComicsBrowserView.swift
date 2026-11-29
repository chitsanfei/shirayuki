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
}

/// Loads and paginates comics for a configured browser source.
@MainActor
final class ComicsBrowserViewModel: ObservableViewModel {
    @Published var comics: [ComicSummary] = []
    @Published var isLoading = false
    @Published var errorMessage: String?
    @Published var currentPage = 1
    @Published var totalPages = 1
    @Published private(set) var lastLoadedPageIDs: [String] = []
    @Published private(set) var lastEvaluatedBlockedRevision: UInt64 = 0
    
    let source: ComicsBrowserSource
    private var observedSessionGeneration: UInt64
    private var sessionCancellable: AnyCancellable?
    
    init(source: ComicsBrowserSource) {
        self.source = source
        self.observedSessionGeneration = AppState.shared.sessionGeneration
        self.sessionCancellable = AppState.shared.$sessionGeneration
            .dropFirst()
            .sink { [weak self] generation in
                guard let self, self.observedSessionGeneration != generation else { return }
                self.observedSessionGeneration = generation
                if case .favorites = self.source {
                    self.comics = []
                    self.currentPage = 1
                    self.totalPages = 1
                    self.lastLoadedPageIDs = []
                    self.errorMessage = nil
                    self.isLoading = false
                }
            }
    }
    
    func load(reset: Bool = false) async {
        let appState = AppState.shared
        let capturedSession = appState.sessionGeneration
        if reset {
            currentPage = 1
            comics = []
        }
        
        isLoading = true
        errorMessage = nil
        defer {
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
        
        do {
            let result: ComicsList
            switch source {
            case .category(let category):
                result = try await PicaAPIService.shared.fetchComics(
                    payload: ComicsPayload(
                        page: currentPage,
                        c: category,
                        s: .dd,
                        t: nil,
                        a: nil,
                        ct: nil,
                        ca: nil
                    )
                )
            case .favorites:
                guard appState.isLoggedIn else {
                    comics = []
                    currentPage = 1
                    totalPages = 1
                    return
                }
                result = try await PicaAPIService.shared.fetchFavoriteComics(
                    page: currentPage,
                    sort: .dd,
                    generation: capturedSession
                )
                guard appState.isCurrentAuthenticatedSession(capturedSession) else { return }
            }
            
            if reset {
                comics = result.docs
            } else {
                comics.append(contentsOf: result.docs)
            }
            lastLoadedPageIDs = result.docs.map(\.id)
            
            currentPage = result.page
            totalPages = result.pages
        } catch {
            if case .favorites = source, !appState.isCurrentAuthenticatedSession(capturedSession) {
                return
            }
            handleError(error)
        }
    }

    func loadNextPage() async {
        guard !isLoading, currentPage < totalPages else { return }
        currentPage += 1
        await load()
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
            .padding(.top, 16)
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
