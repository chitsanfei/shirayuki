import Foundation
import XCTest

/// Deterministic FIFO gate for async mock calls in unit tests.
/// Ensures expected requests fail fast with a contextual assertion instead of
/// hanging forever, and resumes unconsumed continuations during `defer` cleanup.
actor SuspendedCallGate<Input: Sendable, Output: Sendable> {
    struct Entry {
        let input: Input
        let continuation: CheckedContinuation<Output, Error>
    }

    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<Entry?, Never>
    }

    private actor EarlyOutcomeBox<Outcome: Sendable> {
        private var outcome: Outcome?

        func record(_ value: Outcome) {
            outcome = value
        }

        func value() -> Outcome? {
            outcome
        }
    }

    private var queued: [Entry] = []
    private var waiters: [Waiter] = []
    private var cancelledWaiterIDs: Set<UUID> = []
    private var isClosed = false

    func suspend(input: Input) async throws -> Output {
        try await withCheckedThrowingContinuation { continuation in
            guard !isClosed else {
                continuation.resume(throwing: CancellationError())
                return
            }
            let entry = Entry(input: input, continuation: continuation)
            if !waiters.isEmpty {
                let waiter = waiters.removeFirst()
                waiter.continuation.resume(returning: entry)
            } else {
                queued.append(entry)
            }
        }
    }

    /// Waits up to `timeoutNanoseconds` for the next suspended mock call.
    func nextCall(
        timeoutNanoseconds: UInt64 = 2_000_000_000,
        description: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async -> Entry? {
        if !queued.isEmpty {
            return queued.removeFirst()
        }
        guard !isClosed else {
            XCTFail("Gate closed before receiving \(description)", file: file, line: line)
            return nil
        }

        let waiterID = UUID()
        let timeoutTask = Task {
            try? await Task.sleep(nanoseconds: timeoutNanoseconds)
            self.cancelWaiter(id: waiterID)
        }

        let entry = await awaitWaiter(id: waiterID)
        timeoutTask.cancel()
        cancelledWaiterIDs.remove(waiterID)
        if entry == nil {
            XCTFail("Timed out waiting for \(description)", file: file, line: line)
        }
        return entry
    }

    /// Races waiting for a suspended transport call against `task` finishing
    /// early (e.g. a guard or configuration failure before reaching transport).
    func nextCallRacedWithTask<Outcome: Sendable>(
        _ task: Task<Outcome, Never>,
        timeoutNanoseconds: UInt64 = 2_000_000_000,
        description: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async -> Entry? {
        if !queued.isEmpty {
            return queued.removeFirst()
        }
        guard !isClosed else {
            XCTFail("Gate closed before receiving \(description)", file: file, line: line)
            return nil
        }

        let waiterID = UUID()
        let earlyBox = EarlyOutcomeBox<Outcome>()
        let timeoutTask = Task {
            try? await Task.sleep(nanoseconds: timeoutNanoseconds)
            self.cancelWaiter(id: waiterID)
        }
        let earlyExitWatcher = Task {
            let earlyOutcome = await task.value
            await earlyBox.record(earlyOutcome)
            self.cancelWaiter(id: waiterID)
        }

        let entry = await awaitWaiter(id: waiterID)
        timeoutTask.cancel()
        earlyExitWatcher.cancel()
        cancelledWaiterIDs.remove(waiterID)

        if entry == nil {
            if let earlyOutcome = await earlyBox.value() {
                XCTFail(
                    "Task finished early with \(String(describing: earlyOutcome)) before reaching \(description)",
                    file: file,
                    line: line
                )
            } else {
                XCTFail("Timed out waiting for \(description)", file: file, line: line)
            }
        }
        return entry
    }

    func cancelAllPending() {
        isClosed = true
        let pendingEntries = queued
        queued.removeAll()
        let pendingWaiters = waiters
        waiters.removeAll()
        cancelledWaiterIDs.removeAll()
        for entry in pendingEntries {
            entry.continuation.resume(throwing: CancellationError())
        }
        for waiter in pendingWaiters {
            waiter.continuation.resume(returning: nil)
        }
    }

    private func awaitWaiter(id: UUID) async -> Entry? {
        await withCheckedContinuation { continuation in
            if !queued.isEmpty {
                continuation.resume(returning: queued.removeFirst())
            } else if isClosed || cancelledWaiterIDs.remove(id) != nil {
                continuation.resume(returning: nil)
            } else {
                waiters.append(Waiter(id: id, continuation: continuation))
            }
        }
    }

    private func cancelWaiter(id: UUID) {
        if let index = waiters.firstIndex(where: { $0.id == id }) {
            let waiter = waiters.remove(at: index)
            waiter.continuation.resume(returning: nil)
        } else {
            cancelledWaiterIDs.insert(id)
        }
    }
}

/// Runs `operation` with a `SuspendedCallGate` and guarantees all unconsumed
/// continuations are cancelled when `operation` returns or throws.
func withSuspendedCallGate<Input: Sendable, Output: Sendable, ResultValue>(
    _ operation: (SuspendedCallGate<Input, Output>) async throws -> ResultValue
) async rethrows -> ResultValue {
    let gate = SuspendedCallGate<Input, Output>()
    do {
        let value = try await operation(gate)
        await gate.cancelAllPending()
        return value
    } catch {
        await gate.cancelAllPending()
        throw error
    }
}

/// Polls an observable `@MainActor` predicate up to a bounded deadline rather
/// than guessing with `Task.yield()` loops.
@MainActor
@discardableResult
func waitUntil(
    timeoutNanoseconds: UInt64 = 2_000_000_000,
    description: String,
    file: StaticString = #filePath,
    line: UInt = #line,
    condition: @MainActor () -> Bool
) async -> Bool {
    if condition() { return true }
    let deadline = ContinuousClock.now + .nanoseconds(Int64(timeoutNanoseconds))
    while ContinuousClock.now < deadline {
        try? await Task.sleep(nanoseconds: 1_000_000)
        if condition() { return true }
    }
    XCTFail("Timed out waiting for \(description)", file: file, line: line)
    return false
}
