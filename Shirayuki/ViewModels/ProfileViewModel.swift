import Foundation
import Combine

/// Loads account, favorites, and notification content for the profile screen.
@MainActor
final class ProfileViewModel: ObservableViewModel {
    @Published var isLoading = false
    @Published var errorMessage: String?
    @Published var favorites: [ComicSummary] = []
    @Published var favoriteTotalCount: Int?
    @Published var currentPage = 1
    @Published var totalPages = 1
    @Published var userProfile: UserProfileResponse?

    private let appState: AppState
    private let profileFetcher: @Sendable (UInt64) async throws -> UserProfileResponse
    private let favoritesFetcher: @Sendable (Int, ComicSortType, UInt64) async throws -> ComicsList
    private let punchInAction: @Sendable (UInt64) async throws -> Void
    private var observedSessionGeneration: UInt64
    private var lastLoadedSessionGeneration: UInt64?
    /// Generation of the automatic load currently in flight, if any.
    private var inFlightSessionGeneration: UInt64?
    private var hasRequestedInitialLoad = false
    private var sessionCancellable: AnyCancellable?

    init(
        appState: AppState? = nil,
        profileFetcher: @escaping @Sendable (UInt64) async throws -> UserProfileResponse = { generation in
            try await PicaAPIService.shared.fetchUserProfile(generation: generation)
        },
        favoritesFetcher: @escaping @Sendable (Int, ComicSortType, UInt64) async throws -> ComicsList = { page, sort, generation in
            try await PicaAPIService.shared.fetchFavoriteComics(page: page, sort: sort, generation: generation)
        },
        punchInAction: @escaping @Sendable (UInt64) async throws -> Void = { generation in
            try await PicaAPIService.shared.punchIn(generation: generation)
        }
    ) {
        let appState = appState ?? .shared
        self.appState = appState
        self.profileFetcher = profileFetcher
        self.favoritesFetcher = favoritesFetcher
        self.punchInAction = punchInAction
        self.observedSessionGeneration = appState.sessionGeneration
        self.sessionCancellable = appState.$sessionGeneration
            .sink { [weak self] generation in
                guard let self, self.observedSessionGeneration != generation else { return }
                self.observedSessionGeneration = generation
                self.resetForSessionChange()
                if self.hasRequestedInitialLoad, self.appState.isLoggedIn {
                    Task { @MainActor [weak self] in
                        await self?.reloadForCurrentSessionIfNeeded()
                    }
                }
            }
        #if DEBUG
        if ScreenshotMockMode.isEnabled {
            self.userProfile = ScreenshotMockFixtures.userProfile
            self.favorites = ScreenshotMockFixtures.recommendedComics
            self.favoriteTotalCount = ScreenshotMockFixtures.recommendedComics.count
        }
        #endif
    }

    nonisolated deinit {}

    private func resetForSessionChange() {
        userProfile = nil
        favorites = []
        favoriteTotalCount = nil
        currentPage = 1
        totalPages = 1
        errorMessage = nil
        isLoading = false
        lastLoadedSessionGeneration = nil
    }

    func reloadForCurrentSessionIfNeeded() async {
        hasRequestedInitialLoad = true
        guard appState.isLoggedIn else { return }
        let generation = appState.sessionGeneration
        guard userProfile == nil,
              lastLoadedSessionGeneration != generation,
              inFlightSessionGeneration != generation else { return }
        await loadProfile()
    }
    
    func loadProfile() async {
        #if DEBUG
        if HomeUITestFixtures.isEnabled {
            isLoading = true
            errorMessage = nil
            defer { isLoading = false }
            await HomeUITestFixtures.ensureImagesSeeded()
            userProfile = HomeUITestFixtures.userProfile
            favorites = HomeUITestFixtures.comics
            favoriteTotalCount = HomeUITestFixtures.comics.count
            currentPage = 1
            totalPages = 1
            return
        }
        if ScreenshotMockMode.isEnabled {
            errorMessage = nil
            userProfile = ScreenshotMockFixtures.userProfile
            favorites = ScreenshotMockFixtures.recommendedComics
            favoriteTotalCount = ScreenshotMockFixtures.recommendedComics.count
            currentPage = 1
            totalPages = 1
            return
        }
        #endif

        guard appState.isLoggedIn else { return }
        let sessionGeneration = appState.sessionGeneration
        hasRequestedInitialLoad = true
        inFlightSessionGeneration = sessionGeneration
        isLoading = true
        errorMessage = nil
        defer {
            if appState.sessionGeneration == sessionGeneration {
                isLoading = false
            }
        }
        
        let profileFetcher = self.profileFetcher
        let favoritesFetcher = self.favoritesFetcher
        let profileTask = Task { try await profileFetcher(sessionGeneration) }
        let favoritesTask = Task { try await favoritesFetcher(1, .dd, sessionGeneration) }
        defer {
            profileTask.cancel()
            favoritesTask.cancel()
        }

        var resolvedError: String?

        do {
            let fetchedProfile = try await profileTask.value
            guard appState.isCurrentAuthenticatedSession(sessionGeneration) else { return }
            userProfile = fetchedProfile
            syncAppAccountScopeIfNeeded(fetchedProfile, sessionGeneration: sessionGeneration)
        } catch {
            guard appState.isCurrentAuthenticatedSession(sessionGeneration) else { return }
            userProfile = nil
            resolvedError = error.localizedDescription
        }

        do {
            let favoritesList = try await favoritesTask.value
            guard appState.isCurrentAuthenticatedSession(sessionGeneration) else { return }
            favorites = favoritesList.docs
            favoriteTotalCount = favoritesList.total
            currentPage = favoritesList.page
            totalPages = favoritesList.pages
        } catch {
            guard appState.isCurrentAuthenticatedSession(sessionGeneration) else { return }
            favorites = []
            favoriteTotalCount = nil
            currentPage = 1
            totalPages = 1
            resolvedError = resolvedError ?? error.localizedDescription
        }

        guard appState.isCurrentAuthenticatedSession(sessionGeneration) else { return }
        if inFlightSessionGeneration == sessionGeneration {
            inFlightSessionGeneration = nil
            // Only a successful load may block later automatic attempts; a
            // failure leaves `userProfile` nil so reopening the tab retries.
            lastLoadedSessionGeneration = userProfile == nil ? nil : sessionGeneration
        }
        errorMessage = resolvedError
    }
    
    func loadUserProfile() async {
        guard appState.isLoggedIn else { return }
        let sessionGeneration = appState.sessionGeneration
        do {
            let fetchedProfile = try await profileFetcher(sessionGeneration)
            guard appState.isCurrentAuthenticatedSession(sessionGeneration) else { return }
            userProfile = fetchedProfile
            syncAppAccountScopeIfNeeded(fetchedProfile, sessionGeneration: sessionGeneration)
        } catch {
            guard appState.isCurrentAuthenticatedSession(sessionGeneration) else { return }
            handleError(error)
        }
    }
    
    func loadFavorites(reset: Bool = false) async {
        guard appState.isLoggedIn else { return }
        let sessionGeneration = appState.sessionGeneration
        if reset {
            currentPage = 1
            favorites = []
            favoriteTotalCount = nil
        }
        
        isLoading = true
        errorMessage = nil
        defer {
            if appState.sessionGeneration == sessionGeneration {
                isLoading = false
            }
        }
        do {
            let result = try await favoritesFetcher(currentPage, .dd, sessionGeneration)
            guard appState.isCurrentAuthenticatedSession(sessionGeneration) else { return }
            favoriteTotalCount = result.total
            if reset {
                favorites = result.docs
            } else {
                favorites.append(contentsOf: result.docs)
            }
            totalPages = result.pages
        } catch {
            guard appState.isCurrentAuthenticatedSession(sessionGeneration) else { return }
            handleError(error)
        }
    }
    
    func loadNextPage() async {
        guard currentPage < totalPages else { return }
        currentPage += 1
        await loadFavorites()
    }
    
    func punchIn() async {
        guard appState.isLoggedIn else { return }
        let sessionGeneration = appState.sessionGeneration
        do {
            try await punchInAction(sessionGeneration)
            guard appState.isCurrentAuthenticatedSession(sessionGeneration) else { return }
            let fetchedProfile = try await profileFetcher(sessionGeneration)
            guard appState.isCurrentAuthenticatedSession(sessionGeneration) else { return }
            userProfile = fetchedProfile
            syncAppAccountScopeIfNeeded(fetchedProfile, sessionGeneration: sessionGeneration)
        } catch {
            guard appState.isCurrentAuthenticatedSession(sessionGeneration) else { return }
            handleError(error)
        }
    }

    func logout() {
        appState.logout()
    }

    private func syncAppAccountScopeIfNeeded(
        _ profile: UserProfileResponse,
        sessionGeneration: UInt64
    ) {
        guard appState.isCurrentAuthenticatedSession(sessionGeneration),
              appState.userProfile?.user.id != profile.user.id else {
            return
        }
        appState.commitFetchedUserProfile(profile, forSessionGeneration: sessionGeneration)
    }
}
