import Dispatch
import Foundation
import Testing
import os

@testable import ShelfCore

// Serialized: these tests park Dispatch threads on purpose, and running them together could run short of threads.
@Suite("BlockingIO", .serialized)
struct BlockingIOTests {
    struct Refused: Error {}

    /// Long enough that a loaded machine never reaches it in a passing run.
    static let stall: DispatchTimeInterval = .seconds(30)

    /// Polls until `condition` holds, failing the test instead of hanging it if it never does.
    private func waitUntil(
        _ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !condition() {
            try #require(ContinuousClock.now < deadline, "Gave up waiting", sourceLocation: sourceLocation)
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    /// Occupies `io`'s only slot until `gate` is signalled.
    private func occupy(_ io: BlockingIO, until gate: DispatchSemaphore) async throws -> Task<Void, any Error> {
        let blocker = Task { try await io.run { _ = gate.wait(timeout: .now() + Self.stall) } }
        try await waitUntil { io.load.running == 1 }
        return blocker
    }

    @Test func returnsTheResult() async throws {
        #expect(try await BlockingIO(name: "test", limit: 1).run { 6 * 7 } == 42)
    }

    @Test func rethrowsTheError() async {
        await #expect(throws: Refused.self) {
            try await BlockingIO(name: "test", limit: 1).run { () throws -> Int in throw Refused() }
        }
    }

    @Test func stalledCallsLeaveSwiftConcurrencyFree() async throws {
        // More calls stuck at once than Swift concurrency has threads (one per core), as when a network volume
        // or DNS stops answering. Each gives up eventually, so a failure shows as calls that timed out.
        let stalled = ProcessInfo.processInfo.activeProcessorCount + 4
        let io = BlockingIO(name: "test", limit: stalled)
        let gate = DispatchSemaphore(value: 0)
        let started = OSAllocatedUnfairLock(initialState: 0)
        let calls = (0..<stalled).map { _ in
            Task {
                try await io.run {
                    started.withLock { $0 += 1 }
                    return gate.wait(timeout: .now() + Self.stall)
                }
            }
        }
        try await waitUntil { started.withLock { $0 } == stalled }
        // Reaching this line needed a free thread while every call was stuck.
        for _ in 0..<stalled { gate.signal() }

        var outcomes: [DispatchTimeoutResult] = []
        for call in calls { outcomes.append(try await call.value) }
        #expect(outcomes.allSatisfy { $0 == .success })
    }

    @Test func callsBeyondTheLimitWaitTheirTurn() async throws {
        let io = BlockingIO(name: "test", limit: 1)
        let gate = DispatchSemaphore(value: 0)
        let blocker = try await occupy(io, until: gate)
        let ran = OSAllocatedUnfairLock(initialState: false)
        let waiting = Task { try await io.run { ran.withLock { $0 = true } } }
        try await waitUntil { io.load.waiting == 1 }
        try await Task.sleep(for: .milliseconds(100))
        #expect(!ran.withLock { $0 })

        gate.signal()
        try await blocker.value
        try await waiting.value
        #expect(ran.withLock { $0 })
        #expect(io.load == (running: 0, waiting: 0))
    }

    @Test func aCancelledCallerStopsWaitingForAStuckCall() async throws {
        let io = BlockingIO(name: "test", limit: 1)
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        let call = try await occupy(io, until: gate)
        call.cancel()
        await #expect(throws: CancellationError.self) { try await call.value }
    }

    @Test func callsCancelledBeforeTheirTurnLeaveTheLineAndNeverRun() async throws {
        let io = BlockingIO(name: "test", limit: 1)
        let gate = DispatchSemaphore(value: 0)
        let blocker = try await occupy(io, until: gate)
        let ran = OSAllocatedUnfairLock(initialState: false)
        let queued = (0..<20).map { _ in Task { try await io.run { ran.withLock { $0 = true } } } }
        try await waitUntil { io.load.waiting == queued.count }
        for call in queued { call.cancel() }
        for call in queued {
            await #expect(throws: CancellationError.self) { try await call.value }
        }
        // Gone from the line while the slot is still taken, so a long outage doesn't build a backlog.
        #expect(io.load == (running: 1, waiting: 0))

        gate.signal()
        try await blocker.value
        try await io.run {}
        #expect(!ran.withLock { $0 })
    }

    @Test func aCallerAlreadyCancelledNeverStartsTheCall() async throws {
        let io = BlockingIO(name: "test", limit: 1)
        let ran = OSAllocatedUnfairLock(initialState: false)
        let call = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await io.run { ran.withLock { $0 = true } }
        }
        await #expect(throws: CancellationError.self) { try await call.value }
        #expect(!ran.withLock { $0 })
        #expect(io.load == (running: 0, waiting: 0))
    }

    @Test func aCallBeforeItsDeadlineReturnsItsOutcome() async throws {
        let io = BlockingIO(name: "test", limit: 1)
        #expect(try await io.run(until: .now + .seconds(30)) { 6 * 7 } == 42)
        await #expect(throws: Refused.self) {
            try await io.run(until: .now + .seconds(30)) { () throws -> Int in throw Refused() }
        }
    }

    @Test func aCancelledCallerWithADeadlineIsCancelledNotTimedOut() async throws {
        let io = BlockingIO(name: "test", limit: 1)
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        let call = Task { try await io.run(until: .now + .seconds(30)) { _ = gate.wait(timeout: .now() + Self.stall) } }
        try await waitUntil { io.load.running == 1 }
        call.cancel()
        await #expect(throws: CancellationError.self) { try await call.value }
    }

    @Test func aDeadlineStopsTheWait() async throws {
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        await #expect(throws: BlockingIO.TimedOut.self) {
            try await BlockingIO(name: "test", limit: 1).run(until: .now + .milliseconds(50)) {
                _ = gate.wait(timeout: .now() + Self.stall)
            }
        }
    }

    @Test func aCallPastItsDeadlineBeforeItsTurnLeavesTheLine() async throws {
        let io = BlockingIO(name: "test", limit: 1)
        let gate = DispatchSemaphore(value: 0)
        let blocker = try await occupy(io, until: gate)
        let ran = OSAllocatedUnfairLock(initialState: false)
        await #expect(throws: BlockingIO.TimedOut.self) {
            try await io.run(until: .now + .milliseconds(50)) { ran.withLock { $0 = true } }
        }
        #expect(io.load == (running: 1, waiting: 0))

        gate.signal()
        try await blocker.value
        try await io.run {}
        #expect(!ran.withLock { $0 })
    }

    @Test func secondsLeftCountsDownToNothing() {
        let now = ContinuousClock.now
        #expect((now + .milliseconds(1500)).secondsLeft(from: now) == 1.5)
        #expect(now.secondsLeft(from: now) == nil)
        #expect((now - .seconds(1)).secondsLeft(from: now) == nil)
    }
}
