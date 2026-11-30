import Foundation
import Combine

/// Identifies the currently presented surface without retaining a View.
nonisolated indirect enum AgentPageContext: Equatable, Sendable {
    case startup(StartupLoadingPhase)
    case failed
    case login
    case tab(String)
    case detail(comicID: String)
    case offlineLibrary
    case reader(comicID: String, chapterID: String?, pageIndex: Int)
    case nonSettingsSheet(parent: AgentPageContext, kind: String)
}

/// Opaque registration for one visible app surface.
nonisolated struct AgentContextRegistration: Hashable, Sendable {
    fileprivate let id: UUID
    fileprivate init(id: UUID = UUID()) {
        self.id = id
    }
}


/// Coordinates page context and pending comic/reader routes.
@MainActor
final class AppNavigationCoordinator: ObservableObject {
    static let shared = AppNavigationCoordinator()

    @Published private(set) var currentContext: AgentPageContext = .login
    @Published private(set) var pendingComicID: String?
    @Published private(set) var pendingReaderRequest: AgentReaderRequest?
    @Published private(set) var requestedTab: AppTab?
    @Published private(set) var pendingChatPrompt: String?

    private struct RegisteredContext {
        let context: AgentPageContext
        let rootContext: AgentPageContext
        let sequence: UInt64
    }

    private var rootContext: AgentPageContext = .login
    private var contexts: [AgentContextRegistration: RegisteredContext] = [:]
    private var nextSequence: UInt64 = 0

    init() {}

    /// Makes the selected root tab authoritative over any retained offscreen tab views.
    func setSelectedTab(_ rawValue: String) {
        guard case .tab = rootContext else { return }
        rootContext = .tab(rawValue)
        recomputeContext()
    }

    /// Updates the visible root surface (startup, login, failed, or selected tab).
    func setRootContext(_ context: AgentPageContext) {
        rootContext = context
        recomputeContext()
    }
    @discardableResult
    func register(_ context: AgentPageContext) -> AgentContextRegistration {
        let registration = AgentContextRegistration()
        nextSequence &+= 1
        contexts[registration] = RegisteredContext(
            context: context,
            rootContext: rootContext,
            sequence: nextSequence
        )
        recomputeContext()
        return registration
    }

    func update(_ registration: AgentContextRegistration, context: AgentPageContext) {
        guard let current = contexts[registration] else { return }
        contexts[registration] = RegisteredContext(
            context: context,
            rootContext: current.rootContext,
            sequence: current.sequence
        )
        recomputeContext()
    }

    func unregister(_ registration: AgentContextRegistration) {
        contexts.removeValue(forKey: registration)
        recomputeContext()
    }

 
    #if DEBUG
    func resetForTesting() {
        rootContext = .login
        contexts.removeAll()
        nextSequence = 0
        currentContext = rootContext
        pendingComicID = nil
        pendingReaderRequest = nil
        requestedTab = nil
        pendingChatPrompt = nil
    }
    #endif

    /// Asks the shell to activate a primary tab.
    func requestTab(_ tab: AppTab) {
        requestedTab = tab
    }

    func consumeRequestedTab() -> AppTab? {
        defer { requestedTab = nil }
        return requestedTab
    }

    /// Opens the Agent conversation, optionally with a prefilled prompt.
    func routeToChat(prompt: String? = nil) {
        if let prompt {
            let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
            pendingChatPrompt = trimmed.isEmpty ? nil : trimmed
        }
        requestedTab = .chat
    }

    func consumePendingChatPrompt() -> String? {
        defer { pendingChatPrompt = nil }
        return pendingChatPrompt
    }

    func routeToComic(_ comicID: String) {
        let trimmed = comicID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        pendingComicID = trimmed
    }

    func consumePendingComic() -> String? {
        defer { pendingComicID = nil }
        return pendingComicID
    }

    func routeToReader(comicID: String, chapterID: String? = nil, pageIndex: Int? = nil) {
        let trimmed = comicID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        pendingReaderRequest = AgentReaderRequest(
            comicID: trimmed,
            chapterID: chapterID,
            pageIndex: pageIndex
        )
    }

    func consumePendingReaderRequest() -> AgentReaderRequest? {
        defer { pendingReaderRequest = nil }
        return pendingReaderRequest
    }

    private func recomputeContext() {
        let activeSurface = contexts.values
            .filter { registration in
                registration.rootContext == rootContext &&
                    !isTab(registration.context)
            }
            .max { lhs, rhs in lhs.sequence < rhs.sequence }
        currentContext = activeSurface?.context ?? rootContext
    }

    private func isTab(_ context: AgentPageContext) -> Bool {
        guard case .tab(let rawValue) = context else { return false }
        return AppTab(rawValue: rawValue) != nil
    }
}

nonisolated struct AgentReaderRequest: Equatable, Sendable {
    let comicID: String
    let chapterID: String?
    let pageIndex: Int?
}

extension AgentPageContext {
    nonisolated var isHomeTabSurface: Bool {
        switch self {
        case .tab(let rawValue):
            return rawValue == AppTab.home.rawValue
                || rawValue == "categories"
                || rawValue.hasPrefix("home.grid:")
        default:
            return false
        }
    }

    nonisolated var allowsFloatingAgent: Bool {
        switch self {
        case .detail, .reader:
            return true
        case .tab(let rawValue):
            if rawValue == "categories"
                || rawValue.hasPrefix("home.grid:")
                || rawValue.hasPrefix("browser:") {
                return true
            }
            #if DEBUG
            if rawValue == "ui-test" {
                return true
            }
            #endif
            return false
        case .nonSettingsSheet(_, let kind):
            return kind != "readerLaunch"
        case .startup, .failed, .login, .offlineLibrary:
            return false
        }
    }
}
