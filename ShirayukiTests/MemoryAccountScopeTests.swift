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
        XCTAssertEqual(
            memory.commitGeneratedProfile(generated, capturedRevision: capturedRevision), .superseded,
            "A response captured before the user saved must not overwrite the edit"
        )
        XCTAssertEqual(memory.profile?.summary, "用户保存的画像")

        // An unchanged profile still accepts a successful response.
        XCTAssertEqual(
            memory.commitGeneratedProfile(generated, capturedRevision: memory.profileRevision), .committed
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
        XCTAssertEqual(memory.commitGeneratedProfile(generated, capturedRevision: resetRevision), .superseded)
        XCTAssertNil(memory.profile, "A response from before the reset must not restore the portrait")

        memory.saveManual(summary: "新账号画像", likedTags: ["日常"], dislikedTags: [])
        let switchRevision = memory.profileRevision
        memory.applyAccountScope("account-other")
        XCTAssertGreaterThan(memory.profileRevision, switchRevision)
        XCTAssertEqual(memory.commitGeneratedProfile(generated, capturedRevision: switchRevision), .superseded)
        XCTAssertNil(memory.profile, "A generation started for another account must not commit here")
    }
}
