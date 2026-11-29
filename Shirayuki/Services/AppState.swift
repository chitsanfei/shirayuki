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
    private var profileRetryTask: Task<Void, Never>?
    private var isRecoveringSession = false
    private let memoryStore: UserMemoryStore
    private let preferenceStore: FeedPreferenceStore
    private let loginRequest: @Sendable (String, String) async throws -> String
    private let fetchProfileRequest: @Sendable () async throws -> UserProfileResponse
    private let setClientToken: @Sendable (String, UInt64) async -> Void
    private let savePersistedToken: (String) -> Void
    private let deletePersistedToken: () -> Void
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
        case failed(String)
    }
    
    private init() {
        self.memoryStore = .shared
        self.preferenceStore = .shared
        self.loginRequest = { try await PicaAPIService.shared.login(username: $0, password: $1) }
        self.fetchProfileRequest = { try await PicaAPIService.shared.fetchUserProfile() }
        self.setClientToken = { await APIClient.shared.setToken($0, generation: $1) }
        self.savePersistedToken = { KeychainTokenStore.saveToken($0) }
        self.deletePersistedToken = { KeychainTokenStore.deleteToken() }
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
        isRestoringSession = !token.isEmpty || SavedLoginCredentialStore.hasRememberedCredentials
        NotificationCenter.default.publisher(for: .apiClientDidReceiveUnauthorized)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] notification in
                guard let self else { return }
                if let generation = notification.object as? UInt64,
                   !self.isCurrentAuthenticatedSession(generation) {
                    return
                }
                self.recoverSessionAfterUnauthorized()
            }
            .store(in: &cancellables)
        Task {
            await restoreSessionIfNeeded()
        }
    }

    init(
        forTestingWithInitialToken initialToken: String = "",
        memoryStore: UserMemoryStore,
        preferenceStore: FeedPreferenceStore,
        retryBaseDelayNanoseconds: UInt64 = 1_000_000,
        login: @escaping @Sendable (String, String) async throws -> String = { _, _ in "test-token" },
        fetchProfile: @escaping @Sendable () async throws -> UserProfileResponse,
        setClientToken: @escaping @Sendable (String, UInt64) async -> Void = { _, _ in },
        savePersistedToken: @escaping (String) -> Void = { _ in },
        deletePersistedToken: @escaping () -> Void = {}
    ) {
        self.memoryStore = memoryStore
        self.preferenceStore = preferenceStore
        self.loginRequest = login
        self.fetchProfileRequest = fetchProfile
        self.setClientToken = setClientToken
        self.savePersistedToken = savePersistedToken
        self.deletePersistedToken = deletePersistedToken
        self.retryBaseDelayNanoseconds = retryBaseDelayNanoseconds
        self.token = initialToken
        self.isLoggedIn = !initialToken.isEmpty
        self.sessionGeneration = initialToken.isEmpty ? 0 : 1
        self.isRestoringSession = false
        self.startupState = initialToken.isEmpty ? .readyUnauthenticated : .readyAuthenticated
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
        sessionRecoveryTask?.cancel()
        sessionRecoveryTask = nil
        profileRetryTask?.cancel()
        profileRetryTask = nil
        isRestoringSession = !token.isEmpty || SavedLoginCredentialStore.hasRememberedCredentials
        Task {
            await restoreSessionIfNeeded()
        }
    }

    var hasPendingProfileRetry: Bool {
        profileRetryTask != nil
    }

    func isCurrentAuthenticatedSession(_ generation: UInt64) -> Bool {
        isLoggedIn && !token.isEmpty && sessionGeneration == generation
    }

    /// Commits a user profile response only when it belongs to the active
    /// authenticated session, preventing an earlier account's response from
    /// rebinding the private stores.
    @discardableResult
    func commitFetchedUserProfile(
        _ profile: UserProfileResponse,
        forSessionGeneration generation: UInt64
    ) -> Bool {
        guard isCurrentAuthenticatedSession(generation) else { return false }
        profileRetryTask?.cancel()
        profileRetryTask = nil
        userProfile = profile
        return true
    }

    /// Ensures a logged-in session with an unbound profile retries profile
    /// resolution instead of leaving account-private stores unbound forever.
    func ensureUserProfileLoadedIfNeeded() async {
        guard isLoggedIn, !token.isEmpty, userProfile == nil, profileRetryTask == nil else { return }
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
        sessionRecoveryTask?.cancel()
        sessionRecoveryTask = nil
        profileRetryTask?.cancel()
        profileRetryTask = nil
        isRecoveringSession = false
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
            let fetched = try await fetchProfileRequest()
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
        startupState = .loading(.preparing)
        await APIClient.shared.setBaseURL(AppProxyStore.shared.selectedRule.urlString)
        startupState = .loading(.validatingSession)

        guard isRestoringSession else {
            startupState = .readyUnauthenticated
            return
        }
        defer { isRestoringSession = false }

        if !token.isEmpty {
            let generation = sessionGeneration
            await setClientToken(token, generation)
            startupState = .loading(.loadingProfile)
            do {
                let fetched = try await fetchProfileRequest()
                guard commitFetchedUserProfile(fetched, forSessionGeneration: generation) else { return }
                errorMessage = nil
                startupState = .readyAuthenticated
                return
            } catch let error as APIError {
                guard sessionGeneration == generation else { return }
                if error != .unauthorized {
                    errorMessage = Self.sanitizedStartupMessage(error)
                    startupState = .failed(message: errorMessage ?? "startup_failed")
                    return
                }
                profileRetryTask?.cancel()
                profileRetryTask = nil
                sessionGeneration &+= 1
                let clearedGeneration = sessionGeneration
                token = ""
                isLoggedIn = false
                userProfile = nil
                await setClientToken("", clearedGeneration)
                deletePersistedToken()
            } catch {
                guard sessionGeneration == generation else { return }
                errorMessage = Self.sanitizedStartupMessage(error)
                startupState = .failed(message: errorMessage ?? "startup_failed")
                return
            }
        }

        guard SavedLoginCredentialStore.hasRememberedCredentials else {
            startupState = .readyUnauthenticated
            return
        }

        startupState = .loading(.restoringCredentials)
        switch await recoverSessionFromSavedCredentials(isStartup: true) {
        case .success:
            startupState = .readyAuthenticated
        case .invalidCredentials:
            SavedLoginCredentialStore.clearSavedPassword()
            logout()
        case let .failed(message):
            errorMessage = message
            startupState = .failed(message: message)
        }
    }

    private func recoverSessionAfterUnauthorized() {
        sessionRecoveryTask?.cancel()
        sessionRecoveryTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let outcome = await self.recoverSessionFromSavedCredentials()
            if case .success = outcome { return }
            self.logout()
        }
    }

    @discardableResult
    private func recoverSessionFromSavedCredentials(isStartup: Bool = false) async -> SessionRecoveryOutcome {
        guard !isRecoveringSession else { return isLoggedIn ? .success : .failed("session_recovery_in_progress") }
        guard let credentials = SavedLoginCredentialStore.rememberedCredentials else {
            return .invalidCredentials
        }

        isRecoveringSession = true
        defer { isRecoveringSession = false }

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
            SavedLoginCredentialStore.save(
                username: credentials.username,
                password: credentials.password,
                rememberPassword: true
            )
            return .success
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
        profileRetryTask?.cancel()
        let baseDelay = max(retryBaseDelayNanoseconds, 1)
        profileRetryTask = Task { @MainActor [weak self] in
            guard let self else { return }
            for attempt in 0..<Self.maxProfileRetryAttempts {
                let delay = baseDelay &* UInt64(1 << attempt)
                try? await Task.sleep(nanoseconds: delay)
                guard !Task.isCancelled,
                      self.isCurrentAuthenticatedSession(generation),
                      self.userProfile == nil else {
                    if self.profileRetryTask != nil && !self.isCurrentAuthenticatedSession(generation) {
                        self.profileRetryTask = nil
                    }
                    return
                }
                do {
                    let fetched = try await self.fetchProfileRequest()
                    if self.commitFetchedUserProfile(fetched, forSessionGeneration: generation) {
                        self.errorMessage = nil
                    }
                    return
                } catch let error as APIError {
                    guard self.isCurrentAuthenticatedSession(generation) else {
                        self.profileRetryTask = nil
                        return
                    }
                    if error == .unauthorized {
                        self.profileRetryTask = nil
                        self.recoverSessionAfterUnauthorized()
                        return
                    }
                    self.errorMessage = error.localizedDescription
                } catch {
                    guard self.isCurrentAuthenticatedSession(generation) else {
                        self.profileRetryTask = nil
                        return
                    }
                    self.errorMessage = error.localizedDescription
                }
            }
            self.profileRetryTask = nil
        }
    }

    func simulateSessionRecoveryLoginForTesting(username: String, password: String) async throws {
        try await performLogin(
            username: username,
            password: password,
            isInteractive: false,
            isStartup: false
        )
    }

    private func performLogin(
        username: String,
        password: String,
        isInteractive: Bool,
        isStartup: Bool
    ) async throws {
        if isInteractive {
            isLoading = true
        }
        errorMessage = nil
        defer {
            if isInteractive {
                isLoading = false
            }
        }

        do {
            let restoredToken = try await loginRequest(username, password)
            if !isInteractive {
                try Task.checkCancellation()
            }
            profileRetryTask?.cancel()
            profileRetryTask = nil
            sessionGeneration &+= 1
            let generation = sessionGeneration
            token = restoredToken
            isLoggedIn = true
            // Clear any earlier profile synchronously so account-private stores stay
            // unbound until the newly authenticated identity is verified.
            userProfile = nil
            savePersistedToken(restoredToken)
            await setClientToken(restoredToken, generation)
            if isStartup {
                startupState = .loading(.loadingProfile)
            }

            do {
                let fetched = try await fetchProfileRequest()
                guard commitFetchedUserProfile(fetched, forSessionGeneration: generation) else {
                    return
                }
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
        } catch let error as APIError {
            errorMessage = error.localizedDescription
            throw error
        } catch {
            errorMessage = error.localizedDescription
            throw error
        }
    }
}
