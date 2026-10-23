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

    // Each round has its own deadline; the limit keeps a slow machine from stretching the rounds into hours.
    @Test(.timeLimit(.minutes(1))) func anOutcomeRacingTheWaitIsNeverLost() async throws {
        // A serial queue of its own runs on a thread Dispatch adds even while every thread of Swift concurrency is
        // busy, as when other tests run beside this one. The global queues wait for one of those threads: don't
        // target them.
        let finishing = DispatchQueue(label: "HandoffTests.finishing")
        for round in 0..<2000 {
            let handoff = Handoff<Int>()
            // A round that fails leaves its waiting task stuck: this lets it go. After the outcome it does nothing.
            defer { handoff.finish(with: .failure(CancellationError())) }
            let received = OSAllocatedUnfairLock<Int?>(initialState: nil)
            let finished = OSAllocatedUnfairLock(initialState: false)
            let finish = {
                finishing.async {
                    handoff.finish(with: .success(round))
                    finished.withLock { $0 = true }
                }
            }
            // Alternates which side sets off first, so either can win the race.
            if round.isMultiple(of: 2) { finish() }
            // Waits in a task of its own, so that a lost outcome fails the test below instead of hanging it.
            _ = Task {
                let value = try await withCheckedThrowingContinuation { _ = handoff.wait(with: $0) }
                received.withLock { $0 = value }
            }
            if !round.isMultiple(of: 2) { finish() }
            // Finished and still waiting means the outcome was lost; anything else, that one side never got to run.
            try await waitUntil(
                checkingEvery: .milliseconds(1),
                "No outcome in round \(round): finished \(finished.withLock { $0 }), waiting \(handoff.isWaiting)"
            ) {
                received.withLock { $0 } != nil
            }
            #expect(received.withLock { $0 } == round)
        }
    }
}
