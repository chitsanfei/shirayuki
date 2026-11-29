import Foundation
import Combine
import SwiftUI

/// Owns authentication, session restoration, and the current user profile.
@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()
    
    @Published var isLoggedIn = false
    @Published private(set) var sessionGeneration: UInt64 = 0
    private var token: String = ""
    @Published var isLoading = false
    @Published private(set) var isRestoringSession = false
    @Published private(set) var startupState: StartupState = .loading(.preparing)
    @Published var errorMessage: String?
    @Published var userProfile: UserProfileResponse? {
        didSet { applyAccountScope() }
    }
    
    private var cancellables: Set<AnyCancellable> = []
    private var sessionRecoveryTask: Task<Void, Never>?
    private var activeRecoveryID: UUID?
    private var recoveryTargetGeneration: UInt64?
    private var profileRetryTask: Task<Void, Never>?
    private var profileRetryID: UUID?
    private var activeLoginAttemptID: UUID?
    private var activeInteractiveLoginAttemptID: UUID?
    private var activeStartupRestoreID: UUID?
    private var isRecoveringSession = false
    private let memoryStore: UserMemoryStore
    private let preferenceStore: FeedPreferenceStore
    private let loginRequest: @Sendable (String, String) async throws -> String
    private let fetchProfileRequest: @Sendable (UInt64) async throws -> UserProfileResponse
    private let setClientToken: @Sendable (String, UInt64) async -> Void
    private let savePersistedToken: (String) -> Void
    private let deletePersistedToken: () -> Void
    private let savedCredentialsProvider: () -> (username: String, password: String)?
    private let persistSavedCredentials: (String, String) -> Void
    private let clearSavedCredentials: () -> Void
    private let prepareStartupClient: @Sendable () async -> Void
    private let retryBaseDelayNanoseconds: UInt64
    private static let maxProfileRetryAttempts = 3

    nonisolated struct AccountScope: Equatable, Sendable {
        let generation: UInt64
        let accountID: String
    }

    var accountScope: AccountScope? {
        guard isLoggedIn,
              !token.isEmpty,
              let rawID = userProfile?.user.id.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawID.isEmpty else {
            return nil
        }
        return AccountScope(generation: sessionGeneration, accountID: rawID)
    }

    private enum SessionRecoveryOutcome {
        case success
        case invalidCredentials
        case cancelled
        case failed(String)
    }
    
    private init() {
        self.memoryStore = .shared
        self.preferenceStore = .shared
        self.loginRequest = { try await PicaAPIService.shared.login(username: $0, password: $1) }
        self.fetchProfileRequest = { generation in
            try await PicaAPIService.shared.fetchUserProfile(generation: generation)
        }
        self.setClientToken = { await APIClient.shared.setToken($0, generation: $1) }
        self.savePersistedToken = { KeychainTokenStore.saveToken($0) }
        self.deletePersistedToken = { KeychainTokenStore.deleteToken() }
        self.savedCredentialsProvider = {
            SavedLoginCredentialStore.rememberedCredentials.map { ($0.username, $0.password) }
        }
        self.persistSavedCredentials = { username, password in
            SavedLoginCredentialStore.save(username: username, password: password, rememberPassword: true)
        }
        self.clearSavedCredentials = { SavedLoginCredentialStore.clearSavedPassword() }
        self.prepareStartupClient = {
            await APIClient.shared.setBaseURL(AppProxyStore.shared.selectedRule.urlString)
        }
        self.retryBaseDelayNanoseconds = 1_000_000_000
        #if DEBUG
        if NSClassFromString("XCTestCase") != nil {
            self.token = ""
            self.isLoggedIn = false
            self.isRestoringSession = false
            self.startupState = .readyUnauthenticated
            return
        }
        if ProcessInfo.processInfo.arguments.contains(ScreenshotMockMode.uiTestUnauthenticatedArgument) {
            self.token = ""
            self.isLoggedIn = false
            self.isRestoringSession = false
            self.startupState = .readyUnauthenticated
            return
        }
        if ProcessInfo.processInfo.arguments.contains("--ui-test-home-layout") {
            self.token = "ui-test-token"
            self.isLoggedIn = true
            self.sessionGeneration = 1
            self.isRestoringSession = false
            self.userProfile = HomeUITestFixtures.userProfile
            self.startupState = .readyAuthenticated
            applyAccountScope()
            return
        }
        if ScreenshotMockMode.isEnabled {
            self.token = "screenshot-mock-token"
            self.isLoggedIn = true
            self.sessionGeneration = 1
            self.isRestoringSession = false
            self.userProfile = ScreenshotMockFixtures.userProfile
            self.startupState = .readyAuthenticated
            applyAccountScope()
            return
        }
        #endif
        // Authentication tokens live only in Keychain. UserDefaults is read
        // once to migrate installations created by older app versions.
        let keychainToken = KeychainTokenStore.readToken()
        let legacyToken = UserDefaults.standard.string(forKey: "pica_token")
        if let keychainToken {
            self.token = keychainToken
        } else if let legacyToken, !legacyToken.isEmpty {
            KeychainTokenStore.saveToken(legacyToken)
            self.token = legacyToken
            UserDefaults.standard.removeObject(forKey: "pica_token")
        } else {
            self.token = ""
        }
        self.isLoggedIn = !token.isEmpty
        if !token.isEmpty {
            self.sessionGeneration = 1
        }
        isRestoringSession = !token.isEmpty || savedCredentialsProvider() != nil
        subscribeToUnauthorizedNotifications()
        Task {
            await restoreSessionIfNeeded()
        }
    }

    #if DEBUG
    init(
        forTestingWithInitialToken initialToken: String = "",
        memoryStore: UserMemoryStore,
        preferenceStore: FeedPreferenceStore,
        retryBaseDelayNanoseconds: UInt64 = 1_000_000,
        login: @escaping @Sendable (String, String) async throws -> String = { _, _ in "test-token" },
        fetchProfile: @escaping @Sendable () async throws -> UserProfileResponse = { throw APIError.emptyData },
        fetchProfileForGeneration: (@Sendable (UInt64) async throws -> UserProfileResponse)? = nil,
        setClientToken: @escaping @Sendable (String, UInt64) async -> Void = { _, _ in },
        savePersistedToken: @escaping (String) -> Void = { _ in },
        deletePersistedToken: @escaping () -> Void = {},
        savedCredentialsProvider: @escaping () -> (username: String, password: String)? = { nil },
        persistSavedCredentials: @escaping (String, String) -> Void = { _, _ in },
        clearSavedCredentials: @escaping () -> Void = {},
        prepareStartupClient: @escaping @Sendable () async -> Void = {}
    ) {
        self.memoryStore = memoryStore
        self.preferenceStore = preferenceStore
        self.loginRequest = login
        self.fetchProfileRequest = fetchProfileForGeneration ?? { _ in try await fetchProfile() }
        self.setClientToken = setClientToken
        self.savePersistedToken = savePersistedToken
        self.deletePersistedToken = deletePersistedToken
        self.savedCredentialsProvider = savedCredentialsProvider
        self.persistSavedCredentials = persistSavedCredentials
        self.clearSavedCredentials = clearSavedCredentials
        self.prepareStartupClient = prepareStartupClient
        self.retryBaseDelayNanoseconds = retryBaseDelayNanoseconds
        self.token = initialToken
        self.isLoggedIn = !initialToken.isEmpty
        self.sessionGeneration = initialToken.isEmpty ? 0 : 1
        self.isRestoringSession = false
        self.startupState = initialToken.isEmpty ? .readyUnauthenticated : .readyAuthenticated
        subscribeToUnauthorizedNotifications()
    }
    #endif

    private func subscribeToUnauthorizedNotifications() {
        NotificationCenter.default.publisher(for: .apiClientDidReceiveUnauthorized)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] notification in
                guard let self else { return }
                if let generation = notification.object as? UInt64 {
                    guard self.isCurrentAuthenticatedSession(generation) else { return }
                    self.recoverSessionAfterUnauthorized(forGeneration: generation)
                } else {
                    self.recoverSessionAfterUnauthorized()
                }
            }
            .store(in: &cancellables)
    }
    
    func login(username: String, password: String) async throws {
        try await performLogin(
            username: username,
            password: password,
            isInteractive: true,
            isStartup: false
        )
    }
    /// Re-runs startup restoration after a recoverable failure.
    func retryStartup() {
        cancelSessionRecovery()
        cancelProfileRetry()
        activeLoginAttemptID = nil
        activeInteractiveLoginAttemptID = nil
        isLoading = false
        isRestoringSession = !token.isEmpty || savedCredentialsProvider() != nil
        Task {
            await restoreSessionIfNeeded()
        }
    }

    #if DEBUG
    func runStartupRestoreForTesting() async {
        isRestoringSession = !token.isEmpty || savedCredentialsProvider() != nil
        await restoreSessionIfNeeded()
    }

    func waitForPendingSessionRecoveryForTesting() async {
        await sessionRecoveryTask?.value
    }

    var hasPendingProfileRetry: Bool {
        profileRetryTask != nil
    }

    var hasPendingSessionRecovery: Bool {
        sessionRecoveryTask != nil
    }
    #endif

    func isCurrentAuthenticatedSession(_ generation: UInt64) -> Bool {
        isLoggedIn && !token.isEmpty && sessionGeneration == generation
    }

    private static func hasNonBlankUserID(_ profile: UserProfileResponse) -> Bool {
        !profile.user.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func validatedFetchedProfile(_ profile: UserProfileResponse) throws -> UserProfileResponse {
        guard hasNonBlankUserID(profile) else {
            throw APIError.decodingError("Empty user profile ID")
        }
        return profile
    }

    private func cancelProfileRetry() {
        profileRetryID = nil
        profileRetryTask?.cancel()
        profileRetryTask = nil
    }

    private func clearProfileRetryIfOwned(_ id: UUID) {
        guard profileRetryID == id else { return }
        profileRetryID = nil
        profileRetryTask = nil
    }

    private func cancelSessionRecovery() {
        activeRecoveryID = nil
        recoveryTargetGeneration = nil
        sessionRecoveryTask?.cancel()
        sessionRecoveryTask = nil
        isRecoveringSession = false
    }

    /// Commits a user profile response only when it belongs to the active
    /// authenticated session and carries a non-blank account ID, preventing an
    /// earlier account's or blank-ID response from rebinding private stores.
    @discardableResult
    func commitFetchedUserProfile(
        _ profile: UserProfileResponse,
        forSessionGeneration generation: UInt64
    ) -> Bool {
        guard isCurrentAuthenticatedSession(generation),
              Self.hasNonBlankUserID(profile) else {
            return false
        }
        cancelProfileRetry()
        userProfile = profile
        return true
    }

    /// Ensures a logged-in session with an unbound profile retries profile
    /// resolution instead of leaving account-private stores unbound forever.
    func ensureUserProfileLoadedIfNeeded() async {
        guard isLoggedIn,
              !token.isEmpty,
              userProfile == nil,
              profileRetryTask == nil,
              activeLoginAttemptID == nil,
              !isRestoringSession else { return }
        let generation = sessionGeneration
        await loadUserProfile()
        if isCurrentAuthenticatedSession(generation), userProfile == nil {
            scheduleProfileLoadRetry(forSessionGeneration: generation)
        }
    }
    
    /// Rebinds the account-private stores (memory portrait, reading signals) to
    /// the signed-in account. Signing out releases them so the next account
    /// cannot read the previous account's memory.
    private func applyAccountScope() {
        let accountID = (isLoggedIn && !token.isEmpty) ? userProfile?.user.id : nil
        memoryStore.applyAccountScope(accountID)
        preferenceStore.applyAccountScope(accountID)
    }

    func logout() {
        cancelSessionRecovery()
        cancelProfileRetry()
        activeStartupRestoreID = nil
        activeLoginAttemptID = nil
        activeInteractiveLoginAttemptID = nil
        isLoading = false
        isRestoringSession = false
        sessionGeneration &+= 1
        let logoutGeneration = sessionGeneration
        token = ""
        isLoggedIn = false
        userProfile = nil
        errorMessage = nil
        startupState = .readyUnauthenticated
        deletePersistedToken()
        let setClientToken = self.setClientToken
        Task {
            await setClientToken("", logoutGeneration)
        }
    }
    
    func loadUserProfile() async {
        guard isLoggedIn, !token.isEmpty else { return }
        let generation = sessionGeneration
        do {
            let fetched = try Self.validatedFetchedProfile(await fetchProfileRequest(generation))
            guard commitFetchedUserProfile(fetched, forSessionGeneration: generation) else { return }
            errorMessage = nil
        } catch let error as APIError {
            guard isCurrentAuthenticatedSession(generation) else { return }
            errorMessage = error.localizedDescription
        } catch {
            guard isCurrentAuthenticatedSession(generation) else { return }
            errorMessage = error.localizedDescription
        }
    }
    
    private func restoreSessionIfNeeded() async {
        let restoreID = UUID()
        activeStartupRestoreID = restoreID
        startupState = .loading(.preparing)
        await prepareStartupClient()
        guard activeStartupRestoreID == restoreID else {
            // A replacement restore owns `startupState`; writing a terminal
            // state here would overwrite its `.loading` with a stale result.
            return
        }
        startupState = .loading(.validatingSession)

        guard isRestoringSession else {
            activeStartupRestoreID = nil
            startupState = (isLoggedIn && !token.isEmpty) ? .readyAuthenticated : .readyUnauthenticated
            return
        }
        defer {
            if activeStartupRestoreID == restoreID {
                activeStartupRestoreID = nil
                isRestoringSession = false
                if activeLoginAttemptID == nil, case .loading = startupState {
                    startupState = (isLoggedIn && !token.isEmpty) ? .readyAuthenticated : .readyUnauthenticated
                }
            }
        }

        if !token.isEmpty {
            let generation = sessionGeneration
            await setClientToken(token, generation)
            guard isCurrentAuthenticatedSession(generation) else { return }
            startupState = .loading(.loadingProfile)
            do {
                let fetched = try Self.validatedFetchedProfile(await fetchProfileRequest(generation))
                guard commitFetchedUserProfile(fetched, forSessionGeneration: generation) else { return }
                guard activeStartupRestoreID == restoreID else { return }
                errorMessage = nil
                startupState = .readyAuthenticated
                return
            } catch let error as APIError {
                guard sessionGeneration == generation else { return }
                guard activeStartupRestoreID == restoreID else { return }
                if error != .unauthorized {
                    errorMessage = Self.sanitizedStartupMessage(error)
                    startupState = .failed(message: errorMessage ?? "startup_failed")
                    return
                }
                cancelProfileRetry()
                sessionGeneration &+= 1
                let clearedGeneration = sessionGeneration
                token = ""
                isLoggedIn = false
                userProfile = nil
                // Delete the rejected token synchronously before awaiting client
                // token reset so a concurrent cancellation cannot leave it in Keychain.
                deletePersistedToken()
                await setClientToken("", clearedGeneration)
                guard sessionGeneration == clearedGeneration, activeLoginAttemptID == nil else { return }
            } catch is CancellationError {
                return
            } catch {
                guard sessionGeneration == generation else { return }
                errorMessage = Self.sanitizedStartupMessage(error)
                startupState = .failed(message: errorMessage ?? "startup_failed")
                return
            }
        }

        guard savedCredentialsProvider() != nil else {
            startupState = .readyUnauthenticated
            return
        }

        startupState = .loading(.restoringCredentials)
        switch await recoverSessionFromSavedCredentials(isStartup: true) {
        case .success:
            startupState = (isLoggedIn && !token.isEmpty) ? .readyAuthenticated : .readyUnauthenticated
        case .invalidCredentials:
            clearSavedCredentials()
            logout()
        case .cancelled:
            return
        case let .failed(message):
            errorMessage = message
            startupState = .failed(message: message)
        }
    }

    private func recoverSessionAfterUnauthorized(forGeneration generation: UInt64? = nil) {
        let targetGeneration = generation ?? sessionGeneration
        guard isCurrentAuthenticatedSession(targetGeneration) else { return }
        if sessionRecoveryTask != nil, recoveryTargetGeneration == targetGeneration {
            return
        }

        cancelSessionRecovery()
        cancelProfileRetry()
        let recoveryID = UUID()
        activeRecoveryID = recoveryID
        recoveryTargetGeneration = targetGeneration

        sessionRecoveryTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let outcome = await self.recoverSessionFromSavedCredentials()
            guard !Task.isCancelled, self.activeRecoveryID == recoveryID else { return }
            self.activeRecoveryID = nil
            self.recoveryTargetGeneration = nil
            self.sessionRecoveryTask = nil

            switch outcome {
            case .success, .cancelled:
                return
            case .invalidCredentials, .failed:
                guard self.sessionGeneration == targetGeneration else { return }
                self.logout()
            }
        }
    }

    @discardableResult
    private func recoverSessionFromSavedCredentials(isStartup: Bool = false) async -> SessionRecoveryOutcome {
        guard !isRecoveringSession else {
            return (isLoggedIn && !token.isEmpty) ? .success : .failed("session_recovery_in_progress")
        }
        guard let credentials = savedCredentialsProvider() else {
            return .invalidCredentials
        }

        isRecoveringSession = true
        defer { isRecoveringSession = false }

        let sessionBeforeLogin = sessionGeneration
        do {
            if isStartup {
                startupState = .loading(.restoringCredentials)
            }
            try await performLogin(
                username: credentials.username,
                password: credentials.password,
                isInteractive: false,
                isStartup: isStartup
            )
            // `performLogin` can return normally after the user signed out or a
            // newer login took over (rejected profile commit / cancelled fetch).
            // Re-persisting the password then would revive a session nobody owns.
            guard isLoggedIn,
                  !token.isEmpty,
                  sessionGeneration != sessionBeforeLogin else {
                return .cancelled
            }
            persistSavedCredentials(credentials.username, credentials.password)
            return .success
        } catch is CancellationError {
            return .cancelled
        } catch let error as APIError {
            if error == .unauthorized {
                return .invalidCredentials
            }
            return .failed(Self.sanitizedStartupMessage(error))
        } catch {
            return .failed(Self.sanitizedStartupMessage(error))
        }
    }

    private static func sanitizedStartupMessage(_ error: Error) -> String {
        guard let error = error as? APIError else { return "startup_failed" }
        switch error {
        case .networkError:
            return "network_error"
        case .serverError(let code, _):
            return "server_error_\(code)"
        case .invalidURL:
            return "invalid_url"
        case .invalidResponse:
            return "invalid_response"
        case .unauthorized:
            return "unauthorized"
        case .emptyData:
            return "empty_data"
        case .encodingError:
            return "encoding_error"
        case .decodingError:
            return "decoding_error"
        }
    }

    private func scheduleProfileLoadRetry(forSessionGeneration generation: UInt64) {
        cancelProfileRetry()
        let retryID = UUID()
        profileRetryID = retryID
        let baseDelay = max(retryBaseDelayNanoseconds, 1)
        profileRetryTask = Task { @MainActor [weak self] in
            guard let self else { return }
            for attempt in 0..<Self.maxProfileRetryAttempts {
                let delay = baseDelay &* UInt64(1 << attempt)
                try? await Task.sleep(nanoseconds: delay)
                guard !Task.isCancelled,
                      self.profileRetryID == retryID,
                      self.isCurrentAuthenticatedSession(generation),
                      self.userProfile == nil else {
                    self.clearProfileRetryIfOwned(retryID)
                    return
                }
                do {
                    let fetched = try Self.validatedFetchedProfile(await self.fetchProfileRequest(generation))
                    guard !Task.isCancelled, self.profileRetryID == retryID else {
                        self.clearProfileRetryIfOwned(retryID)
                        return
                    }
                    if self.commitFetchedUserProfile(fetched, forSessionGeneration: generation) {
                        self.errorMessage = nil
                    }
                    self.clearProfileRetryIfOwned(retryID)
                    return
                } catch is CancellationError {
                    self.clearProfileRetryIfOwned(retryID)
                    return
                } catch let error as APIError {
                    guard !Task.isCancelled,
                          self.profileRetryID == retryID,
                          self.isCurrentAuthenticatedSession(generation) else {
                        self.clearProfileRetryIfOwned(retryID)
                        return
                    }
                    if error == .unauthorized {
                        self.clearProfileRetryIfOwned(retryID)
                        self.recoverSessionAfterUnauthorized(forGeneration: generation)
                        return
                    }
                    self.errorMessage = error.localizedDescription
                } catch {
                    guard !Task.isCancelled,
                          self.profileRetryID == retryID,
                          self.isCurrentAuthenticatedSession(generation) else {
                        self.clearProfileRetryIfOwned(retryID)
                        return
                    }
                    self.errorMessage = error.localizedDescription
                }
            }
            self.clearProfileRetryIfOwned(retryID)
        }
    }

    #if DEBUG
    func simulateSessionRecoveryLoginForTesting(username: String, password: String) async throws {
        try await performLogin(
            username: username,
            password: password,
            isInteractive: false,
            isStartup: false
        )
    }
    #endif

    private func performLogin(
        username: String,
        password: String,
        isInteractive: Bool,
        isStartup: Bool
    ) async throws {
        if isInteractive {
            cancelSessionRecovery()
        }
        let loginAttemptID = UUID()
        activeLoginAttemptID = loginAttemptID
        if isInteractive {
            activeInteractiveLoginAttemptID = loginAttemptID
            isLoading = true
        }
        errorMessage = nil
        defer {
            if isInteractive, activeInteractiveLoginAttemptID == loginAttemptID {
                isLoading = false
                activeInteractiveLoginAttemptID = nil
            }
            if activeLoginAttemptID == loginAttemptID {
                activeLoginAttemptID = nil
            }
        }

        do {
            let restoredToken = try await loginRequest(username, password)
            try Task.checkCancellation()
            guard activeLoginAttemptID == loginAttemptID else {
                throw CancellationError()
            }
            cancelProfileRetry()
            sessionGeneration &+= 1
            let generation = sessionGeneration
            token = restoredToken
            isLoggedIn = true
            // Clear any earlier profile synchronously so account-private stores stay
            // unbound until the newly authenticated identity is verified.
            userProfile = nil
            savePersistedToken(restoredToken)
            await setClientToken(restoredToken, generation)
            guard isCurrentAuthenticatedSession(generation) else {
                throw CancellationError()
            }
            if isStartup {
                startupState = .loading(.loadingProfile)
            }

            do {
                let fetched = try Self.validatedFetchedProfile(await fetchProfileRequest(generation))
                guard commitFetchedUserProfile(fetched, forSessionGeneration: generation) else {
                    return
                }
            } catch is CancellationError {
                return
            } catch let error as APIError {
                guard isCurrentAuthenticatedSession(generation) else { return }
                if error == .unauthorized {
                    sessionGeneration &+= 1
                    let clearedGeneration = sessionGeneration
                    token = ""
                    isLoggedIn = false
                    userProfile = nil
                    deletePersistedToken()
                    await setClientToken("", clearedGeneration)
                    throw error
                }
                if isStartup {
                    throw error
                }
                errorMessage = error.localizedDescription
                scheduleProfileLoadRetry(forSessionGeneration: generation)
            } catch {
                guard isCurrentAuthenticatedSession(generation) else { return }
                if isStartup {
                    throw error
                }
                errorMessage = error.localizedDescription
                scheduleProfileLoadRetry(forSessionGeneration: generation)
            }
            if isInteractive, isCurrentAuthenticatedSession(generation) {
                startupState = .readyAuthenticated
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as APIError {
            if activeLoginAttemptID == loginAttemptID {
                errorMessage = error.localizedDescription
            }
            throw error
        } catch {
            if activeLoginAttemptID == loginAttemptID {
                errorMessage = error.localizedDescription
            }
            throw error
        }
    }
}
