import XCTest
@testable import Shirayuki

/// Verifies that the memory portrait and the learned reading signals are
/// account-private, that legacy device-wide data is discarded, and that a stale
/// generation response cannot overwrite a manual edit or a reset.
@MainActor
final class MemoryAccountScopeTests: XCTestCase {
    private func makeDefaults(_ name: String) -> (UserDefaults, String) {
        let suiteName = "\(name)-\(UUID().uuidString)"
        return (UserDefaults(suiteName: suiteName)!, suiteName)
    }

    func testMemoryAndReadingSignalsAreScopedPerAccount() {
        let (defaults, suiteName) = makeDefaults("memory-scope")
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let feed = FeedPreferenceStore(defaults: defaults)
        let memory = UserMemoryStore(defaults: defaults, preferences: feed)

        memory.applyAccountScope("account-a")
        feed.applyAccountScope("account-a")
        memory.saveManual(summary: "A 的私人画像", likedTags: ["治愈"], dislikedTags: ["血腥"])
        feed.markFavorite(comicID: "comic-a", tags: ["治愈"])

        XCTAssertEqual(memory.profile?.summary, "A 的私人画像")
        XCTAssertTrue(memory.promptContext.contains("A 的私人画像"))
        XCTAssertTrue(memory.promptContext.contains("recentTagAffinity="))
        XCTAssertTrue(feed.isFavorited("comic-a"))
        XCTAssertGreaterThan(feed.tagWeights["治愈"] ?? 0, 0)

        // Signing out releases the portrait so the Agent prompt cannot carry it.
        memory.applyAccountScope(nil)
        feed.applyAccountScope(nil)
        XCTAssertNil(memory.profile)
        XCTAssertEqual(memory.promptContext, "")
        XCTAssertFalse(feed.isFavorited("comic-a"))
        XCTAssertTrue(feed.tagWeights.isEmpty)
        XCTAssertFalse(feed.hasSignals)

        // Ephemeral edits made while signed out never persist or enter Agent prompts.
        memory.saveManual(summary: "未登录临时画像", likedTags: ["日常"], dislikedTags: [])
        XCTAssertEqual(memory.promptContext, "")
        XCTAssertNil(defaults.object(forKey: "memory.profile.v1.signedOut"))
        memory.applyAccountScope(nil)
        XCTAssertNil(memory.profile)

        // The next account must not inherit the previous account's memory.
        memory.applyAccountScope("account-b")
        feed.applyAccountScope("account-b")
        XCTAssertNil(memory.profile)
        XCTAssertEqual(memory.promptContext, "")
        XCTAssertFalse(feed.isFavorited("comic-a"))
        XCTAssertTrue(feed.tagWeights.isEmpty)
        XCTAssertFalse(feed.hasSignals)

        // Switching back restores only that account's own data.
        memory.applyAccountScope("account-a")
        feed.applyAccountScope("account-a")
        XCTAssertEqual(memory.profile?.summary, "A 的私人画像")
        XCTAssertTrue(memory.promptContext.contains("A 的私人画像"))
        XCTAssertTrue(feed.isFavorited("comic-a"))
    }

    func testLegacyDeviceWideKeysAreDiscardedWhenScoping() throws {
        let (defaults, suiteName) = makeDefaults("memory-legacy")
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let legacyProfile = StoredMemoryProfile(
            summary: "上一个账号的画像",
            likedTags: ["悬疑"],
            dislikedTags: [],
            updatedAt: Date(),
            model: "legacy",
            isAIGenerated: true
        )
        defaults.set(try JSONEncoder().encode(legacyProfile), forKey: "memory.profile.v1")
        defaults.set(try JSONEncoder().encode(["悬疑": 4.0]), forKey: "feed.tag.affinity.v2")

        let memory = UserMemoryStore(defaults: defaults)
        let feed = FeedPreferenceStore(defaults: defaults)
        memory.applyAccountScope("account-a")
        feed.applyAccountScope("account-a")

        XCTAssertNil(defaults.object(forKey: "memory.profile.v1"))
        XCTAssertNil(defaults.object(forKey: "feed.tag.affinity.v2"))
        XCTAssertNil(memory.profile)
        XCTAssertEqual(memory.promptContext, "")
        XCTAssertTrue(feed.tagWeights.isEmpty)
    }

    func testManualSaveInvalidatesInFlightGeneration() {
        let (defaults, suiteName) = makeDefaults("memory-revision-save")
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let memory = UserMemoryStore(defaults: defaults)
        memory.applyAccountScope("account-revision")
        memory.saveManual(summary: "初始画像", likedTags: ["治愈"], dislikedTags: [])

        let capturedRevision = memory.profileRevision
        memory.saveManual(summary: "用户保存的画像", likedTags: ["治愈", "日常"], dislikedTags: [])
        XCTAssertGreaterThan(memory.profileRevision, capturedRevision)

        let generated = StoredMemoryProfile(
            summary: "AI 生成的画像",
            likedTags: ["治愈"],
            dislikedTags: [],
            updatedAt: Date(),
            model: "model",
            isAIGenerated: true
        )
        XCTAssertFalse(
            memory.commitGeneratedProfile(generated, capturedRevision: capturedRevision),
            "A response captured before the user saved must not overwrite the edit"
        )
        XCTAssertEqual(memory.profile?.summary, "用户保存的画像")

        // An unchanged profile still accepts a successful response.
        XCTAssertTrue(
            memory.commitGeneratedProfile(generated, capturedRevision: memory.profileRevision)
        )
        XCTAssertEqual(memory.profile?.summary, "AI 生成的画像")
    }

    func testResetAndAccountSwitchInvalidateInFlightGeneration() {
        let (defaults, suiteName) = makeDefaults("memory-revision-reset")
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let memory = UserMemoryStore(defaults: defaults)
        memory.applyAccountScope("account-reset")
        memory.saveManual(summary: "要删除的画像", likedTags: ["治愈"], dislikedTags: [])

        let generated = StoredMemoryProfile(
            summary: "AI 生成的画像",
            likedTags: ["治愈"],
            dislikedTags: [],
            updatedAt: Date(),
            model: "model",
            isAIGenerated: true
        )

        let resetRevision = memory.profileRevision
        memory.reset()
        XCTAssertGreaterThan(memory.profileRevision, resetRevision)
        XCTAssertFalse(memory.commitGeneratedProfile(generated, capturedRevision: resetRevision))
        XCTAssertNil(memory.profile, "A response from before the reset must not restore the portrait")

        memory.saveManual(summary: "新账号画像", likedTags: ["日常"], dislikedTags: [])
        let switchRevision = memory.profileRevision
        memory.applyAccountScope("account-other")
        XCTAssertGreaterThan(memory.profileRevision, switchRevision)
        XCTAssertFalse(memory.commitGeneratedProfile(generated, capturedRevision: switchRevision))
        XCTAssertNil(memory.profile, "A generation started for another account must not commit here")
    }

    func testStaleAppStateProfileFetchFromEarlierSessionIsDiscarded() async throws {
        let (defaults, suiteName) = makeDefaults("appstate-session-gen")
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let feed = FeedPreferenceStore(defaults: defaults)
        let memory = UserMemoryStore(defaults: defaults, preferences: feed)
        memory.applyAccountScope("account-a")
        feed.applyAccountScope("account-a")
        memory.saveManual(summary: "A 的私密画像", likedTags: ["治愈"], dislikedTags: [])
        feed.markFavorite(comicID: "comic-a", tags: ["治愈"])
        memory.applyAccountScope(nil)
        feed.applyAccountScope(nil)

        try await withSuspendedCallGate { (profileGate: SuspendedCallGate<UInt64, UserProfileResponse>) in
            let appState = AppState(
                forTestingWithInitialToken: "token-a",
                memoryStore: memory,
                preferenceStore: feed,
                login: { username, _ in "token-\(username)" },
                fetchProfileForGeneration: { generation in
                    try await profileGate.suspend(input: generation)
                }
            )

            // Start a profile fetch in session A and suspend it.
            let loadATask = Task { await appState.loadUserProfile() }
            guard let callA = await profileGate.nextCall(description: "profile request for session A") else {
                loadATask.cancel()
                return
            }
            XCTAssertEqual(callA.input, 1)

            // Switch sessions: logout A and log in as B before A's request returns.
            appState.logout()
            let loginBTask = Task {
                try await appState.login(username: "account-b", password: "secret")
            }
            guard let callB = await profileGate.nextCall(description: "profile request for session B") else {
                callA.continuation.resume(throwing: CancellationError())
                loadATask.cancel()
                loginBTask.cancel()
                return
            }
            XCTAssertGreaterThan(callB.input, callA.input)
            callB.continuation.resume(returning: makeUserProfile(id: "account-b", name: "User B"))
            try await loginBTask.value

            XCTAssertEqual(appState.userProfile?.user.id, "account-b")
            XCTAssertNil(memory.profile)
            XCTAssertFalse(feed.isFavorited("comic-a"))

            // Now resume stale request A; it must not rebind B's stores to A.
            callA.continuation.resume(returning: makeUserProfile(id: "account-a", name: "User A"))
            await loadATask.value

            XCTAssertEqual(appState.userProfile?.user.id, "account-b")
            XCTAssertNil(memory.profile, "Stale session A profile must never reload A's portrait into B's session")
            XCTAssertEqual(memory.promptContext, "")
            XCTAssertFalse(feed.isFavorited("comic-a"))
        }
    }

    func testRecoveredSessionRetriesProfileWithBackoffAndKeepsStoresUnboundUntilVerified() async throws {
        let (defaults, suiteName) = makeDefaults("appstate-profile-retry")
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let feed = FeedPreferenceStore(defaults: defaults)
        let memory = UserMemoryStore(defaults: defaults, preferences: feed)
        memory.applyAccountScope("account-retry")
        feed.applyAccountScope("account-retry")
        memory.saveManual(summary: "重试用户的私密画像", likedTags: ["悬疑"], dislikedTags: [])
        memory.applyAccountScope(nil)
        feed.applyAccountScope(nil)

        try await withSuspendedCallGate { (profileGate: SuspendedCallGate<UInt64, UserProfileResponse>) in
            let appState = AppState(
                memoryStore: memory,
                preferenceStore: feed,
                retryBaseDelayNanoseconds: 1_000_000,
                login: { _, _ in "recovered-token" },
                fetchProfileForGeneration: { generation in
                    try await profileGate.suspend(input: generation)
                }
            )

            let loginTask = Task {
                try await appState.simulateSessionRecoveryLoginForTesting(username: "u", password: "p")
            }
            guard let initialCall = await profileGate.nextCall(description: "initial profile attempt") else {
                loginTask.cancel()
                return
            }
            initialCall.continuation.resume(throwing: APIError.networkError(URLError(.timedOut)))
            try await loginTask.value

            // Immediately after token recovery succeeds without profile: logged in,
            // profile still nil, stores remain unbound, and backoff retry is scheduled.
            XCTAssertTrue(appState.isLoggedIn)
            XCTAssertNil(appState.userProfile)
            XCTAssertNil(memory.profile)
            XCTAssertEqual(memory.promptContext, "")
            XCTAssertTrue(appState.hasPendingProfileRetry)

            guard let retryCall = await profileGate.nextCall(description: "profile backoff retry") else {
                return
            }
            XCTAssertEqual(retryCall.input, appState.sessionGeneration)
            retryCall.continuation.resume(returning: UserProfileResponse(user: UserProfile(id: "account-retry", name: "Retry User")))

            await waitUntil(description: "profile retry commits and clears pending retry") {
                appState.userProfile != nil && !appState.hasPendingProfileRetry
            }

            XCTAssertEqual(appState.userProfile?.user.id, "account-retry")
            XCTAssertEqual(memory.profile?.summary, "重试用户的私密画像")
            XCTAssertNil(appState.errorMessage)
            XCTAssertFalse(appState.hasPendingProfileRetry)
        }
    }

    func testStaleProfileViewModelResponsesDoNotRebindGlobalSessionScope() async throws {
        let (defaults, suiteName) = makeDefaults("profile-vm-session")
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let feed = FeedPreferenceStore(defaults: defaults)
        let memory = UserMemoryStore(defaults: defaults, preferences: feed)
        memory.applyAccountScope("account-a")
        memory.saveManual(summary: "A 的记忆", likedTags: ["日常"], dislikedTags: [])
        memory.applyAccountScope(nil)

        let appState = AppState(
            forTestingWithInitialToken: "token-a",
            memoryStore: memory,
            preferenceStore: feed,
            login: { username, _ in "token-\(username)" },
            fetchProfile: { UserProfileResponse(user: UserProfile(id: "account-b", name: "B")) }
        )

        try await withSuspendedCallGate { (profileGate: SuspendedCallGate<UInt64, UserProfileResponse>) in
            let profileVM = ProfileViewModel(
                appState: appState,
                profileFetcher: { generation in
                    try await profileGate.suspend(input: generation)
                },
                favoritesFetcher: { _, _, _ in
                    ComicsList(docs: [], limit: 20, page: 1, pages: 1, total: 0)
                },
                punchInAction: { _ in }
            )

            let loadATask = Task { await profileVM.loadUserProfile() }
            guard let staleProfileCall = await profileGate.nextCall(description: "ProfileViewModel fetch in session A") else {
                loadATask.cancel()
                return
            }

            let punchATask = Task { await profileVM.punchIn() }
            guard let stalePunchCall = await profileGate.nextCall(description: "ProfileViewModel punch-in fetch in session A") else {
                staleProfileCall.continuation.resume(throwing: CancellationError())
                loadATask.cancel()
                punchATask.cancel()
                return
            }

            try await appState.login(username: "account-b", password: "pw")
            XCTAssertEqual(appState.userProfile?.user.id, "account-b")

            staleProfileCall.continuation.resume(returning: makeUserProfile(id: "account-a", name: "User A"))
            stalePunchCall.continuation.resume(returning: makeUserProfile(id: "account-a", name: "User A"))
            await loadATask.value
            await punchATask.value

            XCTAssertEqual(appState.userProfile?.user.id, "account-b")
            XCTAssertNil(profileVM.userProfile)
            XCTAssertNil(memory.profile)
        }
    }

    func testDraftTagValidationRejectsOverlongAndThirteenthTagWhileKeepingDraftAndAllowingMoves() {
        var liked: [String] = []
        var disliked: [String] = ["悬疑"]

        // 25 characters exceeds the 24-char store limit and must retain draft text.
        var overlongDraft = String(repeating: "a", count: UserMemoryStore.maximumTagLength + 1)
        XCTAssertEqual(
            UserMemoryStore.addDraftTag(&overlongDraft, to: &liked, removingFrom: &disliked),
            .tooLong(maxLength: UserMemoryStore.maximumTagLength)
        )
        XCTAssertEqual(overlongDraft.count, UserMemoryStore.maximumTagLength + 1)
        XCTAssertTrue(liked.isEmpty)

        // Exact 24 characters is valid and clears the draft.
        var maxLengthDraft = String(repeating: "b", count: UserMemoryStore.maximumTagLength)
        XCTAssertEqual(
            UserMemoryStore.addDraftTag(&maxLengthDraft, to: &liked, removingFrom: &disliked),
            .added
        )
        XCTAssertEqual(maxLengthDraft, "")
        XCTAssertEqual(liked.count, 1)

        // Moving an existing tag from disliked to liked moves it cleanly.
        var moveDraft = "悬疑"
        XCTAssertEqual(
            UserMemoryStore.addDraftTag(&moveDraft, to: &liked, removingFrom: &disliked),
            .added
        )
        XCTAssertEqual(moveDraft, "")
        XCTAssertTrue(disliked.isEmpty)
        XCTAssertEqual(liked.count, 2)

        // Fill up to the 12-tag limit, then verify the 13th distinct tag is rejected.
        for index in 3...UserMemoryStore.maximumTagsPerGroup {
            var draft = "tag-\(index)"
            XCTAssertEqual(
                UserMemoryStore.addDraftTag(&draft, to: &liked, removingFrom: &disliked),
                .added
            )
        }
        XCTAssertEqual(liked.count, UserMemoryStore.maximumTagsPerGroup)

        var thirteenthDraft = "tag-13"
        XCTAssertEqual(
            UserMemoryStore.addDraftTag(&thirteenthDraft, to: &liked, removingFrom: &disliked),
            .limitReached(maxCount: UserMemoryStore.maximumTagsPerGroup)
        )
        XCTAssertEqual(thirteenthDraft, "tag-13")
        XCTAssertEqual(liked.count, UserMemoryStore.maximumTagsPerGroup)
    }

    func testSupersededMemoryGenerationReturnsDiscardedInsteadOfCommitted() async {
        let (defaults, suiteName) = makeDefaults("memory-generation-outcome")
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let feed = FeedPreferenceStore(defaults: defaults)
        let memory = UserMemoryStore(defaults: defaults, preferences: feed)
        memory.applyAccountScope("account-outcome")
        memory.saveManual(summary: "准备重置", likedTags: ["治愈"], dislikedTags: [])

        let llmSettings = LLMSettingsStore(defaults: defaults)
        XCTAssertEqual(
            llmSettings.apply(
                provider: .openAICompatible,
                model: "deepseek-chat",
                baseURL: "https://example.invalid",
                apiKey: "test-key",
                privacyConfirmed: true
            ),
            .applied
        )
        defer { _ = llmSettings.clearAPIKey() }

        final class MockSuspendedTransport: AgentLLMTransport, @unchecked Sendable {
            let gate: SuspendedCallGate<AgentTransportRequest, AgentAssistantEnvelope>
            init(gate: SuspendedCallGate<AgentTransportRequest, AgentAssistantEnvelope>) {
                self.gate = gate
            }
            func complete(_ request: AgentTransportRequest) async throws -> AgentAssistantEnvelope {
                try await gate.suspend(input: request)
            }
        }

        await withSuspendedCallGate { (transportGate: SuspendedCallGate<AgentTransportRequest, AgentAssistantEnvelope>) in
            let transport = MockSuspendedTransport(gate: transportGate)
            let discardedTask = Task {
                await memory.generate(
                    behaviorDigest: "likes 治愈",
                    languageName: "Simplified Chinese",
                    llmSettings: llmSettings,
                    transportOverride: transport
                )
            }
            guard let firstCall = await transportGate.nextCallRacedWithTask(
                discardedTask,
                description: "in-flight transport call"
            ) else {
                discardedTask.cancel()
                return
            }

            memory.reset()
            firstCall.continuation.resume(returning: AgentAssistantEnvelope(
                text: #"{"summary":"过期画像","liked_tags":["治愈"],"disliked_tags":[]}"#,
                toolCalls: []
            ))
            let discardedOutcome = await discardedTask.value
            XCTAssertEqual(discardedOutcome, .discarded)
            XCTAssertNil(memory.profile)
            XCTAssertNil(memory.lastErrorCode)

            // When nothing supersedes it, generation commits and returns .committed.
            let committedTask = Task {
                await memory.generate(
                    behaviorDigest: "likes 治愈",
                    languageName: "Simplified Chinese",
                    llmSettings: llmSettings,
                    transportOverride: transport
                )
            }
            guard let secondCall = await transportGate.nextCallRacedWithTask(
                committedTask,
                description: "second transport call"
            ) else {
                committedTask.cancel()
                return
            }
            secondCall.continuation.resume(returning: AgentAssistantEnvelope(
                text: #"{"summary":"新生成的画像","liked_tags":["日常"],"disliked_tags":[]}"#,
                toolCalls: []
            ))
            let committedOutcome = await committedTask.value
            XCTAssertEqual(committedOutcome, .committed)
            XCTAssertEqual(memory.profile?.summary, "新生成的画像")
        }
    }

    func testStartupUnauthorizedDeletesPersistedTokenSynchronouslyBeforeClientReset() async throws {
        let (defaults, suiteName) = makeDefaults("startup-401-sync-delete")
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let feed = FeedPreferenceStore(defaults: defaults)
        let memory = UserMemoryStore(defaults: defaults, preferences: feed)
        var deletedTokenCount = 0

        try await withSuspendedCallGate { (tokenGate: SuspendedCallGate<(String, UInt64), Void>) in
            let appState = AppState(
                forTestingWithInitialToken: "expired-token",
                memoryStore: memory,
                preferenceStore: feed,
                fetchProfileForGeneration: { _ in throw APIError.unauthorized },
                setClientToken: { token, generation in
                    _ = try? await tokenGate.suspend(input: (token, generation))
                },
                deletePersistedToken: {
                    deletedTokenCount += 1
                },
                savedCredentialsProvider: { nil }
            )

            let restoreTask = Task { await appState.runStartupRestoreForTesting() }

            guard let initialSetToken = await tokenGate.nextCall(description: "initial token installation") else {
                restoreTask.cancel()
                return
            }
            XCTAssertEqual(initialSetToken.input.0, "expired-token")
            initialSetToken.continuation.resume(returning: ())

            guard let clearedSetToken = await tokenGate.nextCall(description: "cleared token reset after 401") else {
                restoreTask.cancel()
                return
            }
            XCTAssertEqual(clearedSetToken.input.0, "")
            XCTAssertEqual(deletedTokenCount, 1, "Persisted token must be deleted before suspending on setClientToken")
            XCTAssertFalse(appState.isLoggedIn)

            clearedSetToken.continuation.resume(returning: ())
            await restoreTask.value
            XCTAssertEqual(appState.startupState, .readyUnauthenticated)
        }
    }

    func testStartupRestoreNeverLeavesLoadingStateWhenSessionLogsOutDuringCredentialRecovery() async throws {
        let (defaults, suiteName) = makeDefaults("startup-logout-never-loading")
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let feed = FeedPreferenceStore(defaults: defaults)
        let memory = UserMemoryStore(defaults: defaults, preferences: feed)

        // Scenario 1: Logout during saved-credential login keeps startupState unauthenticated.
        try await withSuspendedCallGate { (loginGate: SuspendedCallGate<String, String>) in
            let appState = AppState(
                memoryStore: memory,
                preferenceStore: feed,
                login: { username, _ in try await loginGate.suspend(input: username) },
                fetchProfileForGeneration: { _ in
                    UserProfileResponse(user: UserProfile(id: "recovered", name: "Recovered"))
                },
                savedCredentialsProvider: { ("saved-user", "saved-pw") }
            )

            let restoreTask = Task { await appState.runStartupRestoreForTesting() }
            guard let recoveryCall = await loginGate.nextCall(description: "startup saved-credential login") else {
                restoreTask.cancel()
                return
            }
            XCTAssertEqual(appState.startupState, .loading(.restoringCredentials))

            appState.logout()
            recoveryCall.continuation.resume(returning: "recovered-token")
            await restoreTask.value

            XCTAssertEqual(appState.startupState, .readyUnauthenticated)
        }

        // Scenario 2: Logout during startup credential-recovery profile fetch returns `.success`
        // while `isLoggedIn == false` and must still resolve out of `.loading(...)`.
        try await withSuspendedCallGate { (profileGate: SuspendedCallGate<UInt64, UserProfileResponse>) in
            let appState = AppState(
                memoryStore: memory,
                preferenceStore: feed,
                login: { _, _ in "recovered-token" },
                fetchProfileForGeneration: { gen in try await profileGate.suspend(input: gen) },
                savedCredentialsProvider: { ("saved-user", "saved-pw") }
            )

            let restoreTask = Task { await appState.runStartupRestoreForTesting() }
            guard let profileCall = await profileGate.nextCall(description: "startup recovery profile fetch") else {
                restoreTask.cancel()
                return
            }
            XCTAssertEqual(appState.startupState, .loading(.loadingProfile))

            appState.logout()
            profileCall.continuation.resume(
                returning: UserProfileResponse(user: UserProfile(id: "recovered", name: "Recovered"))
            )
            await restoreTask.value

            XCTAssertFalse(appState.isLoggedIn)
            XCTAssertEqual(appState.startupState, .readyUnauthenticated)
        }
    }

    func testCancelledAndStaleProfileRetryDoNotPublishErrorOrClearReplacementSlot() async throws {
        let (defaults, suiteName) = makeDefaults("profile-retry-slot-ownership")
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let feed = FeedPreferenceStore(defaults: defaults)
        let memory = UserMemoryStore(defaults: defaults, preferences: feed)

        try await withSuspendedCallGate { (profileGate: SuspendedCallGate<UInt64, UserProfileResponse>) in
            let appState = AppState(
                memoryStore: memory,
                preferenceStore: feed,
                retryBaseDelayNanoseconds: 1_000_000,
                login: { username, _ in "token-\(username)" },
                fetchProfileForGeneration: { generation in
                    try await profileGate.suspend(input: generation)
                }
            )

            // Login A fails initial profile with network error, scheduling retry for gen 1.
            let loginATask = Task { try await appState.login(username: "a", password: "pw") }
            guard let initialA = await profileGate.nextCall(description: "initial profile for A") else {
                loginATask.cancel()
                return
            }
            initialA.continuation.resume(throwing: APIError.networkError(URLError(.timedOut)))
            try await loginATask.value
            let genA = appState.sessionGeneration

            guard let retryA = await profileGate.nextCall(description: "retry request for A") else {
                return
            }
            XCTAssertEqual(retryA.input, genA)

            // Switch to B while A's retry is in flight; B's initial profile also fails so B owns the retry slot.
            let loginBTask = Task { try await appState.login(username: "b", password: "pw") }
            guard let initialB = await profileGate.nextCall(description: "initial profile for B") else {
                retryA.continuation.resume(throwing: CancellationError())
                loginBTask.cancel()
                return
            }
            initialB.continuation.resume(throwing: APIError.networkError(URLError(.timedOut)))
            try await loginBTask.value
            let genB = appState.sessionGeneration
            XCTAssertTrue(appState.hasPendingProfileRetry)

            // Stale retry A fails; it must not clear B's pending retry slot or clobber B's error on cancellation.
            retryA.continuation.resume(throwing: APIError.serverError(500, "stale A error"))
            guard let retryB = await profileGate.nextCall(description: "retry request for B") else {
                return
            }
            XCTAssertEqual(retryB.input, genB)
            XCTAssertTrue(appState.hasPendingProfileRetry)

            retryB.continuation.resume(returning: makeUserProfile(id: "b", name: "User B"))
            await waitUntil(description: "B retry commits profile") {
                appState.userProfile?.user.id == "b" && !appState.hasPendingProfileRetry
            }

            // Now clear and test cancellation of retry before commit does not publish errorMessage.
            appState.logout()
            let loginCTask = Task { try await appState.login(username: "c", password: "pw") }
            guard let initialC = await profileGate.nextCall(description: "initial profile for C") else {
                loginCTask.cancel()
                return
            }
            initialC.continuation.resume(throwing: APIError.networkError(URLError(.timedOut)))
            try await loginCTask.value
            guard let retryC = await profileGate.nextCall(description: "retry request for C") else {
                return
            }
            appState.logout()
            retryC.continuation.resume(throwing: CancellationError())
            await waitUntil(description: "logged out without stale error") {
                !appState.isLoggedIn && !appState.hasPendingProfileRetry
            }
            XCTAssertNil(appState.errorMessage)
        }
    }

    func testUnauthorizedRecoveryCoalescesAndRejectsBlankProfileID() async throws {
        let (defaults, suiteName) = makeDefaults("coalesced-401-blank-id")
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let feed = FeedPreferenceStore(defaults: defaults)
        let memory = UserMemoryStore(defaults: defaults, preferences: feed)

        actor LoginAttemptCounter {
            private var count = 0
            func increment() { count += 1 }
            func value() -> Int { count }
        }
        let counter = LoginAttemptCounter()

        try await withSuspendedCallGate { (loginGate: SuspendedCallGate<String, String>) in
            let appState = AppState(
                forTestingWithInitialToken: "token-a",
                memoryStore: memory,
                preferenceStore: feed,
                retryBaseDelayNanoseconds: 1_000_000,
                login: { username, _ in
                    await counter.increment()
                    return try await loginGate.suspend(input: username)
                },
                fetchProfileForGeneration: { _ in
                    // Whitespace ID must be rejected rather than binding stores.
                    UserProfileResponse(user: UserProfile(id: "   ", name: "Blank"))
                },
                savedCredentialsProvider: { ("saved-user", "saved-pw") }
            )

            await appState.ensureUserProfileLoadedIfNeeded()
            XCTAssertNil(appState.userProfile, "Blank user ID must never bind userProfile")
            XCTAssertNil(appState.accountScope)
            XCTAssertTrue(appState.hasPendingProfileRetry)

            // Coalesce duplicate unauthorized notifications for the active session into one recovery.
            let gen = appState.sessionGeneration
            NotificationCenter.default.post(name: .apiClientDidReceiveUnauthorized, object: gen)
            NotificationCenter.default.post(name: .apiClientDidReceiveUnauthorized, object: gen)

            guard let recoveryLogin = await loginGate.nextCall(description: "coalesced recovery login") else {
                return
            }
            let recoveryLoginCount = await counter.value()
            XCTAssertEqual(recoveryLoginCount, 1)

            // While A's recovery fails, interactive B replaces the session; A's failure must not log out B.
            let generationBeforeB = appState.sessionGeneration
            let manualBTask = Task { try await appState.login(username: "manual-b", password: "pw") }
            guard let manualBCall = await loginGate.nextCall(description: "interactive B login") else {
                recoveryLogin.continuation.resume(throwing: APIError.unauthorized)
                manualBTask.cancel()
                return
            }
            manualBCall.continuation.resume(returning: "token-manual-b")
            // B's login must actually succeed; otherwise the test would prove
            // nothing about A's failure sparing B.
            try await manualBTask.value
            let generationAfterB = appState.sessionGeneration
            XCTAssertNotEqual(generationAfterB, generationBeforeB, "Interactive B must own a newer session")
            XCTAssertTrue(appState.isLoggedIn)

            recoveryLogin.continuation.resume(throwing: APIError.unauthorized)
            await appState.waitForPendingSessionRecoveryForTesting()
            XCTAssertTrue(appState.isLoggedIn, "Failed recovery from session A must not log out replacement session B")
            XCTAssertEqual(
                appState.sessionGeneration,
                generationAfterB,
                "Session B must still be the current generation after A's recovery fails"
            )
        }
    }

    func testSupersededLoginDoesNotIncrementGenerationOrOverwriteReplacementSession() async throws {
        let (defaults, suiteName) = makeDefaults("superseded-login")
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let feed = FeedPreferenceStore(defaults: defaults)
        let memory = UserMemoryStore(defaults: defaults, preferences: feed)

        try await withSuspendedCallGate { (loginGate: SuspendedCallGate<String, String>) in
            let appState = AppState(
                memoryStore: memory,
                preferenceStore: feed,
                login: { username, _ in try await loginGate.suspend(input: username) },
                fetchProfileForGeneration: { _ in
                    UserProfileResponse(user: UserProfile(id: "account-b", name: "User B"))
                }
            )

            let loginATask = Task { try await appState.login(username: "account-a", password: "pw") }
            guard let callA = await loginGate.nextCall(description: "login A") else {
                loginATask.cancel()
                return
            }

            let loginBTask = Task { try await appState.login(username: "account-b", password: "pw") }
            guard let callB = await loginGate.nextCall(description: "login B") else {
                callA.continuation.resume(throwing: CancellationError())
                loginATask.cancel()
                loginBTask.cancel()
                return
            }

            callB.continuation.resume(returning: "token-b")
            try await loginBTask.value
            let generationAfterB = appState.sessionGeneration
            XCTAssertEqual(appState.userProfile?.user.id, "account-b")

            // Stale login A resolves after B already took ownership; must throw CancellationError and not mutate B.
            callA.continuation.resume(returning: "token-a")
            do {
                try await loginATask.value
                XCTFail("Expected superseded login A to throw CancellationError")
            } catch is CancellationError {
            }

            XCTAssertEqual(appState.sessionGeneration, generationAfterB)
            XCTAssertEqual(appState.userProfile?.user.id, "account-b")
            XCTAssertNil(appState.errorMessage)
            XCTAssertFalse(appState.isLoading)
        }
    }

    func testProfileViewModelReloadsForNewSessionWhenMountedAndActive() async throws {
        let (defaults, suiteName) = makeDefaults("profile-vm-reload")
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let feed = FeedPreferenceStore(defaults: defaults)
        let memory = UserMemoryStore(defaults: defaults, preferences: feed)

        let appState = AppState(
            forTestingWithInitialToken: "token-a",
            memoryStore: memory,
            preferenceStore: feed,
            login: { username, _ in "token-\(username)" },
            fetchProfileForGeneration: { generation in
                UserProfileResponse(user: UserProfile(id: "app-\(generation)", name: "App \(generation)"))
            }
        )

        let profileVM = ProfileViewModel(
            appState: appState,
            profileFetcher: { generation in
                UserProfileResponse(user: UserProfile(id: "account-gen-\(generation)", name: "User \(generation)"))
            },
            favoritesFetcher: { _, _, generation in
                ComicsList(
                    docs: [ComicSummary(id: "fav-\(generation)", title: "Fav \(generation)")],
                    limit: 20,
                    page: 1,
                    pages: 1,
                    total: 1
                )
            },
            punchInAction: { _ in }
        )

        await profileVM.reloadForCurrentSessionIfNeeded()
        XCTAssertEqual(profileVM.userProfile?.user.id, "account-gen-1")
        XCTAssertEqual(profileVM.favorites.map(\.id), ["fav-1"])

        try await appState.login(username: "account-b", password: "pw")
        await waitUntil(description: "ProfileViewModel reloads for replacement session") {
            profileVM.userProfile?.user.id == "account-gen-\(appState.sessionGeneration)"
                && profileVM.favorites.map(\.id) == ["fav-\(appState.sessionGeneration)"]
        }
        XCTAssertEqual(profileVM.favorites.map(\.id), ["fav-\(appState.sessionGeneration)"])
    }

    func testPreviousAccountInFlightGenerationDoesNotBlockNewAccount() async throws {
        let (defaults, suiteName) = makeDefaults("memory-cross-account-generating")
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let feed = FeedPreferenceStore(defaults: defaults)
        let memory = UserMemoryStore(defaults: defaults, preferences: feed)
        memory.applyAccountScope("account-a")

        let llmSettings = LLMSettingsStore(defaults: defaults)
        XCTAssertEqual(
            llmSettings.apply(
                provider: .openAICompatible,
                model: "deepseek-chat",
                baseURL: "https://example.invalid",
                apiKey: "test-key",
                privacyConfirmed: true
            ),
            .applied
        )
        defer { _ = llmSettings.clearAPIKey() }

        final class MockSuspendedTransport: AgentLLMTransport, @unchecked Sendable {
            let gate: SuspendedCallGate<AgentTransportRequest, AgentAssistantEnvelope>
            init(gate: SuspendedCallGate<AgentTransportRequest, AgentAssistantEnvelope>) {
                self.gate = gate
            }
            func complete(_ request: AgentTransportRequest) async throws -> AgentAssistantEnvelope {
                try await gate.suspend(input: request)
            }
        }

        await withSuspendedCallGate { (transportGate: SuspendedCallGate<AgentTransportRequest, AgentAssistantEnvelope>) in
            let transport = MockSuspendedTransport(gate: transportGate)

            let taskA = Task {
                await memory.generate(
                    behaviorDigest: "likes 治愈",
                    languageName: "Simplified Chinese",
                    llmSettings: llmSettings,
                    transportOverride: transport
                )
            }
            guard let callA = await transportGate.nextCallRacedWithTask(
                taskA,
                description: "Account A memory generation"
            ) else {
                taskA.cancel()
                return
            }
            XCTAssertTrue(memory.isGenerating)

            // Switch to Account B while A's request is still in flight; B must not be blocked.
            memory.applyAccountScope("account-b")
            XCTAssertFalse(memory.isGenerating)

            let taskB = Task {
                await memory.generate(
                    behaviorDigest: "likes 科幻",
                    languageName: "Simplified Chinese",
                    llmSettings: llmSettings,
                    transportOverride: transport
                )
            }
            guard let callB = await transportGate.nextCallRacedWithTask(
                taskB,
                description: "Account B memory generation"
            ) else {
                callA.continuation.resume(throwing: CancellationError())
                taskA.cancel()
                taskB.cancel()
                return
            }
            XCTAssertTrue(memory.isGenerating)

            // Resume A with failure: A must be discarded and must not clear B's isGenerating or set B's lastErrorCode.
            callA.continuation.resume(throwing: URLError(.timedOut))
            let outcomeA = await taskA.value
            XCTAssertEqual(outcomeA, .discarded)
            XCTAssertTrue(memory.isGenerating)
            XCTAssertNil(memory.lastErrorCode)

            callB.continuation.resume(returning: AgentAssistantEnvelope(
                text: #"{"summary":"B 的画像","liked_tags":["科幻"],"disliked_tags":[]}"#,
                toolCalls: []
            ))
            let outcomeB = await taskB.value
            XCTAssertEqual(outcomeB, .committed)
            XCTAssertEqual(memory.profile?.summary, "B 的画像")
            XCTAssertFalse(memory.isGenerating)
        }
    }

    private func makeUserProfile(id: String, name: String) -> UserProfileResponse {
        UserProfileResponse(user: UserProfile(id: id, name: name))
    }
}
