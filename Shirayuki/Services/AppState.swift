import Foundation
import Combine
import SwiftUI

/// Owns authentication, session restoration, and the current user profile.
@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()
    
    @Published private(set) var isLoggedIn = false
    private var token: String = ""
    @Published var isLoading = false
    @Published private(set) var isRestoringSession = false
    @Published private(set) var startupState: StartupState = .loading(.preparing)
    @Published var errorMessage: String?
    @Published private(set) var userProfile: UserProfileResponse? {
        didSet { applyAccountScope() }
    }
    
    private var cancellables: Set<AnyCancellable> = []
    private var sessionRecoveryTask: Task<Void, Never>?
    @Published private(set) var sessionGeneration: UInt64 = 0

    var authenticatedSessionGeneration: UInt64? {
        isLoggedIn ? sessionGeneration : nil
    }

    nonisolated struct AccountScope: Equatable {
        let generation: UInt64
        let accountID: String
    }

    var accountScope: AccountScope? {
        guard let generation = authenticatedSessionGeneration,
              let accountID = userProfile?.user.id.trimmingCharacters(in: .whitespacesAndNewlines),
              !accountID.isEmpty else { return nil }
        return AccountScope(generation: generation, accountID: accountID)
    }

    private init() {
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
            self.isRestoringSession = false
            self.userProfile = HomeUITestFixtures.userProfile
            self.startupState = .readyAuthenticated
            applyAccountScope()
            return
        }
        if ScreenshotMockMode.isEnabled {
            self.token = "screenshot-mock-token"
            self.isLoggedIn = true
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
        isRestoringSession = !token.isEmpty || SavedLoginCredentialStore.hasRememberedCredentials
        NotificationCenter.default.publisher(for: .apiClientDidReceiveUnauthorized)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] notification in
                guard let generation = notification.object as? UInt64 else { return }
                self?.recoverSessionAfterUnauthorized(generation: generation)
            }
            .store(in: &cancellables)
        startRestoration()
    }

    func login(username: String, password: String) async throws {
        sessionRecoveryTask?.cancel()
        isRestoringSession = false
        let generation = invalidateSession()
        isLoading = true
        errorMessage = nil
        defer {
            if sessionGeneration == generation { isLoading = false }
        }

        do {
            try await performLogin(
                username: username,
                password: password,
                generation: generation,
                requiresVerifiedProfile: false
            )
            try checkSession(generation)
            startupState = .readyAuthenticated
        } catch {
            guard sessionGeneration == generation else { throw CancellationError() }
            if (error as? APIError) == .unauthorized { logout() }
            startupState = .readyUnauthenticated
            errorMessage = error.localizedDescription
            throw error
        }
    }

    /// Re-runs startup restoration after a recoverable failure.
    func retryStartup() {
        sessionRecoveryTask?.cancel()
        invalidateSession()
        isRestoringSession = !token.isEmpty || SavedLoginCredentialStore.hasRememberedCredentials
        startRestoration()
    }

    private func startRestoration() {
        let generation = sessionGeneration
        Task { await restoreSessionIfNeeded(generation: generation) }
    }

    @discardableResult
    private func invalidateSession() -> UInt64 {
        sessionGeneration += 1
        isLoading = false
        isLoggedIn = false
        userProfile = nil
        return sessionGeneration
    }

    /// Rebinds the account-private stores (memory portrait, reading signals) to
    /// the signed-in account. Signing out releases them so the next account
    /// cannot read the previous account's memory.
    private func applyAccountScope() {
        let accountID = userProfile?.user.id
        UserMemoryStore.shared.applyAccountScope(accountID)
        FeedPreferenceStore.shared.applyAccountScope(accountID)
    }

    func logout() {
        sessionRecoveryTask?.cancel()
        let generation = invalidateSession()
        isRestoringSession = false
        token = ""
        errorMessage = nil
        startupState = .readyUnauthenticated
        KeychainTokenStore.deleteToken()
        Task {
            await APIClient.shared.setToken("", generation: generation)
        }
    }

    func syncAccountProfile(_ profile: UserProfileResponse, generation: UInt64) {
        guard authenticatedSessionGeneration == generation,
              userProfile?.user.id != profile.user.id else { return }
        userProfile = profile
    }

    func loadUserProfile() async {
        guard let generation = authenticatedSessionGeneration else { return }
        do {
            let profile = try await PicaAPIService.shared.fetchUserProfile(generation: generation)
            guard authenticatedSessionGeneration == generation else { return }
            userProfile = profile
        } catch {
            guard authenticatedSessionGeneration == generation else { return }
            errorMessage = error.localizedDescription
        }
    }

    private func restoreSessionIfNeeded(generation: UInt64) async {
        guard sessionGeneration == generation else { return }
        startupState = .loading(.preparing)
        await APIClient.shared.setBaseURL(AppProxyStore.shared.selectedRule.urlString)
        guard sessionGeneration == generation else { return }

        guard isRestoringSession else {
            startupState = .readyUnauthenticated
            return
        }

        startupState = .loading(.validatingSession)
        if !token.isEmpty {
            await APIClient.shared.setToken(token, generation: generation)
            guard sessionGeneration == generation else { return }
            startupState = .loading(.loadingProfile)
            do {
                try await verifyProfile(generation: generation)
                try checkSession(generation)
                finishRestoration()
                return
            } catch {
                guard sessionGeneration == generation else { return }
                if (error as? APIError) != .unauthorized {
                    failRestoration(error)
                    return
                }
                token = ""
                KeychainTokenStore.deleteToken()
            }
        }

        guard SavedLoginCredentialStore.hasRememberedCredentials else {
            logout()
            return
        }

        let recoveryGeneration = invalidateSession()
        await recoverSessionFromSavedCredentials(generation: recoveryGeneration, isStartup: true)
    }

    private func recoverSessionAfterUnauthorized(generation: UInt64) {
        guard authenticatedSessionGeneration == generation, !isRestoringSession else { return }
        sessionRecoveryTask?.cancel()
        let recoveryGeneration = invalidateSession()
        isRestoringSession = true
        sessionRecoveryTask = Task {
            await recoverSessionFromSavedCredentials(generation: recoveryGeneration, isStartup: false)
        }
    }

    private func recoverSessionFromSavedCredentials(generation: UInt64, isStartup: Bool) async {
        guard sessionGeneration == generation else { return }
        guard let credentials = SavedLoginCredentialStore.rememberedCredentials else {
            logout()
            return
        }

        if isStartup { startupState = .loading(.restoringCredentials) }
        do {
            try await performLogin(
                username: credentials.username,
                password: credentials.password,
                generation: generation,
                requiresVerifiedProfile: true
            )
            try checkSession(generation)
            SavedLoginCredentialStore.save(
                username: credentials.username,
                password: credentials.password,
                rememberPassword: true
            )
            finishRestoration()
        } catch {
            guard sessionGeneration == generation else { return }
            if (error as? APIError) == .unauthorized {
                if isStartup { SavedLoginCredentialStore.clearSavedPassword() }
                logout()
            } else {
                // Keep any recovered token so Retry can verify its identity
                // without signing in again. Both private stores stay unbound.
                failRestoration(error)
            }
        }
    }

    private func finishRestoration() {
        isRestoringSession = false
        errorMessage = nil
        startupState = .readyAuthenticated
    }

    private func failRestoration(_ error: Error) {
        isRestoringSession = false
        let message = Self.sanitizedStartupMessage(error)
        errorMessage = message
        startupState = .failed(message: message)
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

    private func performLogin(
        username: String,
        password: String,
        generation: UInt64,
        requiresVerifiedProfile: Bool
    ) async throws {
        try checkSession(generation)
        token = ""
        KeychainTokenStore.deleteToken()
        await APIClient.shared.setToken("", generation: generation)
        try checkSession(generation)
        let restoredToken = try await PicaAPIService.shared.login(username: username, password: password)
        try checkSession(generation)
        token = restoredToken
        KeychainTokenStore.saveToken(restoredToken)
        await APIClient.shared.setToken(restoredToken, generation: generation)
        try checkSession(generation)

        if case .loading = startupState {
            startupState = .loading(.loadingProfile)
        }
        do {
            try await verifyProfile(generation: generation)
        } catch {
            try checkSession(generation)
            if requiresVerifiedProfile || (error as? APIError) == .unauthorized { throw error }
            // Preserve interactive sign-in when only the profile endpoint fails.
            // The private stores are bound only once a profile is available.
            errorMessage = error.localizedDescription
            isLoggedIn = true
        }
    }

    private func verifyProfile(generation: UInt64) async throws {
        let profile = try await PicaAPIService.shared.fetchUserProfile(generation: generation)
        try checkSession(generation)
        userProfile = profile
        isLoggedIn = true
    }

    private func checkSession(_ generation: UInt64) throws {
        guard sessionGeneration == generation else { throw CancellationError() }
        try Task.checkCancellation()
    }
}
