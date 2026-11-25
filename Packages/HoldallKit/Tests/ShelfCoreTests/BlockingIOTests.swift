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

    /// Occupies `io`'s only slot until `gate` is signalled.
    private func occupy(_ io: BlockingIO, until gate: DispatchSemaphore) async throws -> Task<Void, any Error> {
        let blocker = Task { try await io.run { _ = gate.wait(timeout: .now() + Self.stall) } }
        try await waitUntil { io.load.running == 1 }
        return blocker
    }

    /// Runs until `cancellation` says the caller stopped waiting, and reports whether it did before giving up.
    private static func spin(until cancellation: Cancellation) -> Bool {
        let giveUp = ContinuousClock.now + .seconds(30)
        while !cancellation.isCancelled, ContinuousClock.now < giveUp {
            Thread.sleep(forTimeInterval: 0.001)
        }
        return cancellation.isCancelled
    }

    @Test func returnsTheResult() async throws {
        #expect(try await BlockingIO(name: "test", limit: 1).run { 6 * 7 } == 42)
    }

    @Test func runToEndWaitsForWorkAfterTheCallerStops() async throws {
        let io = BlockingIO(name: "test", limit: 1)
        let state = OSAllocatedUnfairLock(initialState: (started: false, sawStop: false, ended: false))
        let task = Task {
            try await io.runToEnd { cancellation in
                state.withLock { $0.started = true }
                while !cancellation.isCancelled { usleep(1000) }
                state.withLock { $0.sawStop = true }
                usleep(50_000)
                state.withLock { $0.ended = true }
            }
        }
        try await waitUntil("work never started") { state.withLock { $0.started } }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        // Returned only once the work had: what it did is over.
        #expect(state.withLock { $0.sawStop && $0.ended })
    }

    @Test func runToEndReturnsTheResult() async throws {
        #expect(try await BlockingIO(name: "test", limit: 1).runToEnd { _ in 6 * 7 } == 42)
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

    /// Enough calls that the line tidies itself up along the way: as many leave (one in `keepingEvery` stays), and as
    /// turns are taken.
    @Test(arguments: [(calls: 260, keepingEvery: 4), (calls: 100, keepingEvery: 1)])
    func callsKeepTheirOrderWhenOthersLeaveTheLine(calls: Int, keepingEvery: Int) async throws {
        let io = BlockingIO(name: "test", limit: 1)
        let gate = DispatchSemaphore(value: 0)
        let blocker = try await occupy(io, until: gate)
        let order = OSAllocatedUnfairLock(initialState: [Int]())
        let numbers = 0..<calls
        let staying = numbers.filter { $0.isMultiple(of: keepingEvery) }
        var queued: [Task<Void, any Error>] = []
        for number in numbers {
            queued.append(Task { try await io.run { order.withLock { $0.append(number) } } })
            // One at a time, so they join in this order; checked often, as there are many.
            try await waitUntil(checkingEvery: .milliseconds(1)) { io.load.waiting == number + 1 }
        }
        for number in numbers where !staying.contains(number) {
            queued[number].cancel()
        }
        try await waitUntil { io.load.waiting == staying.count }
        // Ids that left aren't all kept until their turn would have come.
        #expect(io.lineLength <= 2 * staying.count + 64)

        // Polled rather than awaited, and cancelled at the end: a call the line lost would hang an `await`.
        defer { queued.forEach { $0.cancel() } }
        gate.signal()
        try await blocker.value
        try await waitUntil { io.load == (running: 0, waiting: 0) }
        #expect(order.withLock { $0 } == staying)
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

    @Test func aCallWaitedForIsNotCancelled() async throws {
        #expect(try await BlockingIO(name: "test", limit: 1).run { $0.isCancelled } == false)
    }

    /// Spins until its caller stops waiting, recording that it started and whether it saw the caller stop.
    private static func spinning(
        _ state: OSAllocatedUnfairLock<(started: Bool, stopped: Bool)>
    ) -> @Sendable (Cancellation) -> Void {
        { cancellation in
            state.withLock { $0.started = true }
            let stopped = spin(until: cancellation)
            state.withLock { $0.stopped = stopped }
        }
    }

    // Both wait for the call to start, not for `load.running`: a slot is taken before the call starts on its thread,
    // and a call whose caller stops waiting in between is skipped, never started.

    @Test func aRunningCallLearnsItsCallerWasCancelled() async throws {
        let io = BlockingIO(name: "test", limit: 1)
        let state = OSAllocatedUnfairLock(initialState: (started: false, stopped: false))
        let call = Task { try await io.run(Self.spinning(state)) }
        try await waitUntil(checkingEvery: .milliseconds(1)) { state.withLock { $0.started } }
        call.cancel()
        await #expect(throws: CancellationError.self) { try await call.value }
        // The call stopped early, so its slot is free long before it would have given up.
        try await waitUntil { io.load.running == 0 }
        #expect(state.withLock { $0.stopped })
    }

    @Test func aRunningCallLearnsItsDeadlinePassed() async throws {
        let io = BlockingIO(name: "test", limit: 1)
        let state = OSAllocatedUnfairLock(initialState: (started: false, stopped: false))
        // Far enough off that the call is sure to have started when the deadline passes.
        let call = Task { try await io.run(until: .now + .milliseconds(500), Self.spinning(state)) }
        try await waitUntil(checkingEvery: .milliseconds(1)) { state.withLock { $0.started } }
        await #expect(throws: BlockingIO.TimedOut.self) { try await call.value }
        try await waitUntil { io.load.running == 0 }
        #expect(state.withLock { $0.stopped })
    }

    @Test func secondsLeftCountsDownToNothing() {
        let now = ContinuousClock.now
        #expect((now + .milliseconds(1500)).secondsLeft(from: now) == 1.5)
        #expect(now.secondsLeft(from: now) == nil)
        #expect((now - .seconds(1)).secondsLeft(from: now) == nil)
    }
}
