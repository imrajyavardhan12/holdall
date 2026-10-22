import Dispatch
import Testing
import os

@testable import ShelfCore

@Suite("Handoff")
struct HandoffTests {
    struct Refused: Error {}
    struct NeverArrived: Error {}

    /// Waits on `handoff` for an outcome that has already arrived. If it was lost, fails instead of hanging.
    private func collect(_ handoff: Handoff<Int>) async throws -> Int {
        try await withCheckedThrowingContinuation { continuation in
            if handoff.wait(with: continuation) {
                continuation.resume(throwing: NeverArrived())
            }
        }
    }

    @Test func anOutcomeAfterTheWaitResumesIt() async throws {
        let handoff = Handoff<Int>()
        let value = try await withCheckedThrowingContinuation { continuation in
            #expect(handoff.wait(with: continuation))
            #expect(handoff.isWaiting)
            handoff.finish(with: .success(42))
        }
        #expect(value == 42)
        #expect(!handoff.isWaiting)
    }

    @Test func anOutcomeBeforeTheWaitIsKeptForIt() async throws {
        // A URLSession task cancelled before it was resumed can report completing before anyone waits.
        let handoff = Handoff<Int>()
        handoff.finish(with: .failure(Refused()))
        #expect(!handoff.isWaiting)
        await #expect(throws: Refused.self) { try await collect(handoff) }
    }

    @Test func theFirstOutcomeWins() async throws {
        let early = Handoff<Int>()
        early.finish(with: .success(1))
        early.finish(with: .success(2))
        #expect(try await collect(early) == 1)

        let late = Handoff<Int>()
        let value = try await withCheckedThrowingContinuation { continuation in
            _ = late.wait(with: continuation)
            late.finish(with: .success(1))
            late.finish(with: .failure(Refused()))
        }
        #expect(value == 1)
    }

    @Test func anOutcomeRacingTheWaitIsNeverLost() async throws {
        for round in 0..<2000 {
            let handoff = Handoff<Int>()
            let received = OSAllocatedUnfairLock<Int?>(initialState: nil)
            let finish = { DispatchQueue.global().async { handoff.finish(with: .success(round)) } }
            // Alternates which side sets off first, so both orders meet the race.
            if round.isMultiple(of: 2) { finish() }
            // Waits in a task of its own: a lost outcome leaves only that task stuck, and the test fails below.
            Task {
                let value = try await withCheckedThrowingContinuation { _ = handoff.wait(with: $0) }
                received.withLock { $0 = value }
            }
            if !round.isMultiple(of: 2) { finish() }
            let deadline = ContinuousClock.now + .seconds(5)
            while received.withLock({ $0 }) == nil {
                try #require(ContinuousClock.now < deadline, "Outcome lost in round \(round)")
                await Task.yield()
            }
            #expect(received.withLock { $0 } == round)
        }
    }
}
