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

        let (profileRequests, profileContinuations) = AsyncStream<
            CheckedContinuation<UserProfileResponse, Error>
        >.makeStream()
        var requestIterator = profileRequests.makeAsyncIterator()

        let appState = AppState(
            forTestingWithInitialToken: "token-a",
            memoryStore: memory,
            preferenceStore: feed,
            login: { username, _ in "token-\(username)" },
            fetchProfile: {
                try await withCheckedThrowingContinuation { continuation in
                    profileContinuations.yield(continuation)
                }
            }
        )

        // Start a profile fetch in session A and suspend it.
        let loadATask = Task { await appState.loadUserProfile() }
        guard let continuationA = await requestIterator.next() else {
            return XCTFail("Expected profile request for session A")
        }

        // Switch sessions: logout A and log in as B before A's request returns.
        appState.logout()
        let loginBTask = Task {
            try await appState.login(username: "account-b", password: "secret")
        }
        guard let continuationB = await requestIterator.next() else {
            return XCTFail("Expected profile request for session B")
        }
        continuationB.resume(returning: makeUserProfile(id: "account-b", name: "User B"))
        try await loginBTask.value

        XCTAssertEqual(appState.userProfile?.user.id, "account-b")
        XCTAssertNil(memory.profile)
        XCTAssertFalse(feed.isFavorited("comic-a"))

        // Now resume stale request A; it must not rebind B's stores to A.
        continuationA.resume(returning: makeUserProfile(id: "account-a", name: "User A"))
        await loadATask.value

        XCTAssertEqual(appState.userProfile?.user.id, "account-b")
        XCTAssertNil(memory.profile, "Stale session A profile must never reload A's portrait into B's session")
        XCTAssertEqual(memory.promptContext, "")
        XCTAssertFalse(feed.isFavorited("comic-a"))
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

        actor ProfileAttemptCoordinator {
            private var attempts = 0
            private let completionContinuation: AsyncStream<Void>.Continuation

            init(completionContinuation: AsyncStream<Void>.Continuation) {
                self.completionContinuation = completionContinuation
            }

            func nextResponse() throws -> UserProfileResponse {
                attempts += 1
                if attempts == 1 {
                    throw APIError.networkError(URLError(.timedOut))
                }
                completionContinuation.yield(())
                return UserProfileResponse(user: UserProfile(id: "account-retry", name: "Retry User"))
            }
        }

        let (retrySignals, retryContinuation) = AsyncStream<Void>.makeStream()
        var retryIterator = retrySignals.makeAsyncIterator()
        let coordinator = ProfileAttemptCoordinator(completionContinuation: retryContinuation)

        let appState = AppState(
            memoryStore: memory,
            preferenceStore: feed,
            retryBaseDelayNanoseconds: 1_000_000,
            login: { _, _ in "recovered-token" },
            fetchProfile: { try await coordinator.nextResponse() }
        )

        try await appState.simulateSessionRecoveryLoginForTesting(username: "u", password: "p")

        // Immediately after token recovery succeeds without profile: logged in,
        // profile still nil, stores remain unbound, and backoff retry is scheduled.
        XCTAssertTrue(appState.isLoggedIn)
        XCTAssertNil(appState.userProfile)
        XCTAssertNil(memory.profile)
        XCTAssertEqual(memory.promptContext, "")
        XCTAssertTrue(appState.hasPendingProfileRetry)

        _ = await retryIterator.next()
        for _ in 0..<4 { await Task.yield() }

        XCTAssertEqual(appState.userProfile?.user.id, "account-retry")
        XCTAssertEqual(memory.profile?.summary, "重试用户的私密画像")
        XCTAssertNil(appState.errorMessage)
        XCTAssertFalse(appState.hasPendingProfileRetry)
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

        let (profileRequests, profileContinuations) = AsyncStream<
            CheckedContinuation<UserProfileResponse, Error>
        >.makeStream()
        var profileIterator = profileRequests.makeAsyncIterator()

        let profileVM = ProfileViewModel(
            appState: appState,
            profileFetcher: {
                try await withCheckedThrowingContinuation { continuation in
                    profileContinuations.yield(continuation)
                }
            },
            favoritesFetcher: { _, _ in
                ComicsList(docs: [], limit: 20, page: 1, pages: 1, total: 0)
            },
            punchInAction: { _ in }
        )

        let loadATask = Task { await profileVM.loadUserProfile() }
        guard let staleProfileContinuation = await profileIterator.next() else {
            return XCTFail("Expected ProfileViewModel fetch in session A")
        }

        let punchATask = Task { await profileVM.punchIn() }
        guard let stalePunchProfileContinuation = await profileIterator.next() else {
            return XCTFail("Expected ProfileViewModel punch-in fetch in session A")
        }

        try await appState.login(username: "account-b", password: "pw")
        XCTAssertEqual(appState.userProfile?.user.id, "account-b")

        staleProfileContinuation.resume(returning: makeUserProfile(id: "account-a", name: "User A"))
        stalePunchProfileContinuation.resume(returning: makeUserProfile(id: "account-a", name: "User A"))
        await loadATask.value
        await punchATask.value

        XCTAssertEqual(appState.userProfile?.user.id, "account-b")
        XCTAssertNil(profileVM.userProfile)
        XCTAssertNil(memory.profile)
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

        let (transportRequests, transportContinuations) = AsyncStream<
            CheckedContinuation<AgentAssistantEnvelope, Error>
        >.makeStream()
        var requestIterator = transportRequests.makeAsyncIterator()

        final class MockSuspendedTransport: AgentLLMTransport, @unchecked Sendable {
            let yield: @Sendable (CheckedContinuation<AgentAssistantEnvelope, Error>) -> Void
            init(yield: @escaping @Sendable (CheckedContinuation<AgentAssistantEnvelope, Error>) -> Void) {
                self.yield = yield
            }
            func complete(_ request: AgentTransportRequest) async throws -> AgentAssistantEnvelope {
                try await withCheckedThrowingContinuation { continuation in
                    yield(continuation)
                }
            }
        }

        let transport = MockSuspendedTransport { transportContinuations.yield($0) }
        let discardedTask = Task {
            await memory.generate(
                behaviorDigest: "likes 治愈",
                languageName: "Simplified Chinese",
                llmSettings: llmSettings,
                transportOverride: transport
            )
        }
        guard let firstContinuation = await requestIterator.next() else {
            return XCTFail("Expected in-flight transport call")
        }

        memory.reset()
        firstContinuation.resume(returning: AgentAssistantEnvelope(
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
        guard let secondContinuation = await requestIterator.next() else {
            return XCTFail("Expected second transport call")
        }
        secondContinuation.resume(returning: AgentAssistantEnvelope(
            text: #"{"summary":"新生成的画像","liked_tags":["日常"],"disliked_tags":[]}"#,
            toolCalls: []
        ))
        let committedOutcome = await committedTask.value
        XCTAssertEqual(committedOutcome, .committed)
        XCTAssertEqual(memory.profile?.summary, "新生成的画像")
    }

    private func makeUserProfile(id: String, name: String) -> UserProfileResponse {
        UserProfileResponse(user: UserProfile(id: id, name: name))
    }
}
