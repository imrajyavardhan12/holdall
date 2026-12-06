import Dispatch
import Foundation
import Testing
import os

@testable import ShelfCore

// Serialized: these tests park Dispatch threads on purpose.
@Suite("VolumeReads", .serialized)
struct VolumeReadsTests {
    /// A volume that stops answering: reads of it block until `answer()`.
    final class Hang: Sendable {
        private let gate = DispatchSemaphore(value: 0)
        private let state = OSAllocatedUnfairLock(initialState: (hung: true, blocked: 0))

        var blocked: Int { state.withLock { $0.blocked } }

        func pass() {
            guard state.withLock({ $0.hung }) else { return }
            state.withLock { $0.blocked += 1 }
            _ = gate.wait(timeout: .now() + 30)
        }

        func answer() {
            let blocked = state.withLock {
                $0.hung = false
                return $0.blocked
            }
            for _ in 0..<blocked + 4 { gate.signal() }
        }
    }

    /// Paths under `/Volumes/Hung` hang while `hang` does.
    private func reads(_ hang: Hang, timeout: Duration = .milliseconds(150)) -> VolumeReads {
        VolumeReads(
            lane: BlockingIO(name: "test", limit: 6), timeout: timeout, batchLimit: 4,
            pause: { url in
                if VolumeKey.of(url) == "/Volumes/Hung" { hang.pass() }
            })
    }

    private let hung = (0..<10).map { URL(fileURLWithPath: "/Volumes/Hung/\($0).txt") }
    private let local = (0..<10).map { URL(fileURLWithPath: "/tmp/\($0).txt") }

    @Test func returnsWhatTheReadReturns() async throws {
        let reads = reads(Hang())
        #expect(try await reads.read(URL(fileURLWithPath: "/tmp/a.txt")) { $0.lastPathComponent } == "a.txt")
    }

    @Test func rethrowsTheReadsError() async {
        struct Refused: Error {}
        let reads = reads(Hang())
        await #expect(throws: Refused.self) {
            try await reads.read(URL(fileURLWithPath: "/tmp/a.txt")) { _ in throw Refused() }
        }
    }

    @Test func aVolumeThatHangsHoldsAtMostTwoThreadsAndNeverTheOthers() async throws {
        let hang = Hang()
        let reads = reads(hang)
        let ran = OSAllocatedUnfairLock(initialState: Set<String>())
        let hungReads = hung.map { url in
            Task {
                try await reads.read(url) { url in
                    _ = ran.withLock { $0.insert(url.path) }
                    return 1
                }
            }
        }
        // Files elsewhere are read while it hangs, however many of its reads wait.
        for url in local {
            #expect(try await reads.read(url) { _ in 2 } == 2)
        }
        try await waitUntil("the volume was never found unresponsive") { reads.isUnresponsive("/Volumes/Hung") }
        // One call found it stuck, one more tries again once it's time; none of the rest start.
        try await Task.sleep(for: .milliseconds(2500))
        #expect(hang.blocked <= VolumeHealth.callLimit)
        #expect(ran.withLock { $0.isEmpty })
        hang.answer()
        for task in hungReads {
            #expect(try await task.value == 1)
        }
        #expect(ran.withLock { $0.count } == hung.count)
    }

    @Test func readsHeldBackAreTriedAgainOnceTheVolumeAnswers() async throws {
        let hang = Hang()
        let reads = reads(hang)
        let started = ContinuousClock.now
        let task = Task { try await reads.read(hung[0]) { _ in "read" } }
        try await waitUntil { reads.isUnresponsive("/Volumes/Hung") }
        hang.answer()
        // Not after the longest retry: the stuck call coming back tries again at once.
        #expect(try await task.value == "read")
        #expect(started.duration(to: .now) < VolumeHealth.firstRetry + .seconds(1))
        try await waitUntil { !reads.isUnresponsive("/Volumes/Hung") }
    }

    @Test func aCancelledReadStopsWaitingAtOnceAndNeverRuns() async throws {
        let hang = Hang()
        let reads = reads(hang)
        let blocker = Task { try await reads.read(hung[0]) { _ in 0 } }
        try await waitUntil { hang.blocked == 1 }
        let ran = OSAllocatedUnfairLock(initialState: false)
        let waiting = Task { try await reads.read(hung[1]) { _ in ran.withLock { $0 = true } } }
        try await Task.sleep(for: .milliseconds(50))
        waiting.cancel()
        await #expect(throws: CancellationError.self) { try await waiting.value }
        hang.answer()
        _ = try await blocker.value
        try await Task.sleep(for: .milliseconds(100))
        #expect(!ran.withLock { $0 })
    }

    @Test func readsAVolumeInBatchesOneCallAtATime() async throws {
        let reads = reads(Hang())
        let running = OSAllocatedUnfairLock(initialState: (now: 0, most: 0))
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<40 {
                group.addTask {
                    _ = try await reads.read(URL(fileURLWithPath: "/tmp/\(index)")) { _ in
                        running.withLock {
                            $0.now += 1
                            $0.most = max($0.most, $0.now)
                        }
                        usleep(500)
                        running.withLock { $0.now -= 1 }
                    }
                }
            }
            try await group.waitForAll()
        }
        #expect(running.withLock { $0.most } == 1)
    }

    @Test func readsOnScreenGoBeforeReadsAhead() async throws {
        let hang = Hang()
        let reads = reads(hang, timeout: .seconds(20))
        let order = OSAllocatedUnfairLock(initialState: [String]())
        // Occupies the volume, so the rest queue up behind it.
        let first = Task { try await reads.read(hung[0]) { _ in order.withLock { $0.append("first") } } }
        try await waitUntil { hang.blocked == 1 }
        let ahead = Task {
            try await reads.read(hung[1], urgency: .ahead) { _ in order.withLock { $0.append("ahead") } }
        }
        try await Task.sleep(for: .milliseconds(50))
        let now = Task { try await reads.read(hung[2]) { _ in order.withLock { $0.append("now") } } }
        try await Task.sleep(for: .milliseconds(50))
        hang.answer()
        _ = try await (first.value, ahead.value, now.value)
        #expect(order.withLock { $0 } == ["first", "now", "ahead"])
    }

    @Test func promotingAnAheadReadMovesItAheadWithoutCancelling() async throws {
        let hang = Hang()
        let reads = reads(hang, timeout: .seconds(20))
        let order = OSAllocatedUnfairLock(initialState: [String]())
        let blocker = Task { try await reads.read(hung[0]) { _ in order.withLock { $0.append("blocker") } } }
        try await waitUntil { hang.blocked == 1 }
        let firstAhead = Task {
            try await reads.read(hung[1], urgency: .ahead) { _ in order.withLock { $0.append("firstAhead") } }
        }
        try await Task.sleep(for: .milliseconds(30))
        let promoted = Task {
            try await reads.read(hung[2], urgency: .ahead) { _ in order.withLock { $0.append("promoted") } }
        }
        try await Task.sleep(for: .milliseconds(30))
        reads.promote(hung[2])
        hang.answer()
        _ = try await (blocker.value, firstAhead.value, promoted.value)
        #expect(order.withLock { $0 } == ["blocker", "promoted", "firstAhead"])
    }

    @Test func aReadThatSaysTheVolumeIsGoneIsTriedAgainLater() async throws {
        let reads = reads(Hang())
        let attempts = OSAllocatedUnfairLock(initialState: 0)
        let value = try await reads.read(URL(fileURLWithPath: "/Volumes/Flaky/a")) { _ in
            let attempt = attempts.withLock {
                $0 += 1
                return $0
            }
            if attempt == 1 { throw VolumeReads.Unreachable() }
            return attempt
        }
        #expect(value == 2)
    }

    @Test func aReadThatAlwaysSaysTheVolumeIsGoneGivesUpAndTheRestGoOn() async throws {
        let reads = reads(Hang())
        let flaky = URL(fileURLWithPath: "/Volumes/Flaky/bad")
        let failing = Task { try await reads.read(flaky) { _ -> Int in throw VolumeReads.Unreachable() } }
        let other = Task { try await reads.read(URL(fileURLWithPath: "/Volumes/Flaky/good")) { _ in 1 } }
        await #expect(throws: VolumeReads.Unreachable.self) { try await failing.value }
        let gaveUp = ContinuousClock.now
        #expect(try await other.value == 1)
        // Not held back for the file's last failure.
        #expect(gaveUp.duration(to: .now) < .seconds(1))
        #expect(!reads.isUnresponsive("/Volumes/Flaky"))
    }

    @Test func cancellingThousandsOfWaitingReadsLeavesNothingBehind() async throws {
        let hang = Hang()
        let reads = reads(hang, timeout: .seconds(20))
        let blocker = Task { try await reads.read(hung[0]) { _ in 0 } }
        try await waitUntil { hang.blocked == 1 }
        let waiting = (0..<3000).map { index in
            Task { try await reads.read(URL(fileURLWithPath: "/Volumes/Hung/w\(index)")) { _ in index } }
        }
        try await Task.sleep(for: .milliseconds(100))
        let clock = ContinuousClock()
        let cancelling = clock.measure { waiting.forEach { $0.cancel() } }
        for task in waiting {
            await #expect(throws: CancellationError.self) { try await task.value }
        }
        #expect(cancelling < .milliseconds(500))
        #expect(reads.waitingCount("/Volumes/Hung") == 0)
        hang.answer()
        _ = try await blocker.value
    }

    @Test func aVolumeStillHungIsTriedAgainLaterAndLater() async throws {
        let hang = Hang()
        let reads = reads(hang, timeout: .milliseconds(100))
        let tasks = hung.prefix(3).map { url in Task { try await reads.read(url) { _ in 0 } } }
        try await waitUntil { reads.isUnresponsive("/Volumes/Hung") }
        // The first call is stuck; after the first delay a second one tries the reads still waiting and gets stuck too.
        // No third.
        try await waitUntil(before: .now + .seconds(5)) { hang.blocked == 2 }
        try await Task.sleep(for: .seconds(1))
        #expect(hang.blocked == 2)
        tasks.forEach { $0.cancel() }
        hang.answer()
    }
}
