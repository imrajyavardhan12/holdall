import Foundation
import os

/// Reads of files that must never wait on a volume that stopped answering, nor hold up files elsewhere: what a shelf
/// shows of its items (whether one is a folder, when it changed, its icon).
///
/// A read of a file on a server that went away, or a cloud provider that is stuck, blocks until the system gives up,
/// which can take minutes. Each volume's reads (`VolumeKey`) therefore take turns, a batch at a time on one call, so a
/// volume that stops answering holds one thread while its other reads wait in line here, holding none. A read running
/// longer than `timeout` marks the volume unresponsive (`VolumeHealth`); its line waits, and is tried again later,
/// on its own: a caller just waits for its answer, however long that takes, or is cancelled.
public final class VolumeReads: Sendable {
    /// How soon a read is wanted.
    public enum Urgency: Sendable {
        /// For something on screen.
        case now
        /// For something that may come into view; read once the volume has no `now` reads waiting.
        case ahead
    }

    /// Thrown by a read whose volume answered but couldn't be reached (a server that dropped the connection): the
    /// read is tried again later, as for a read that didn't answer at all.
    public struct Unreachable: Error {
        public init() {}
    }

    /// A read waiting for its turn. It hands its outcome to its caller, unless the volume couldn't be reached.
    private struct Job: Sendable {
        let id: UInt64
        let path: String
        var urgency: Urgency
        /// Reads and hands over the outcome; `false` when the volume couldn't be reached and nothing was handed over.
        let run: @Sendable () -> Bool
        /// Whether the caller still waits.
        let isWaiting: @Sendable () -> Bool
        /// Tells the caller its file can't be reached, after `attemptLimit` tries.
        let giveUp: @Sendable () -> Void
        /// Times the read found its volume unreachable.
        var attempts = 0
    }

    /// Tries of one read that each found its volume unreachable, before it gives up: a volume held back is tried again
    /// with a read already waiting, and a file that always fails mustn't hold back the rest for good.
    static let attemptLimit = 3

    /// One volume's reads waiting, by urgency, first come first served. A list can cancel thousands of reads at once
    /// from the main thread, so joining, leaving and taking the next each cost O(1) on average.
    private struct Line {
        private var waiting: [UInt64: Job] = [:]
        private var now = Order()
        private var ahead = Order()

        /// Ids in the order they joined, from `head` on; ids that left are skipped when their turn comes.
        private struct Order {
            var ids: [UInt64] = []
            var head = 0

            var kept: Int { ids.count - head }

            mutating func next(in waiting: inout [UInt64: Job]) -> Job? {
                while head < ids.count {
                    let id = ids[head]
                    head += 1
                    if let job = waiting.removeValue(forKey: id) { return job }
                }
                return nil
            }

            mutating func tidy(keeping waiting: [UInt64: Job]) {
                if head > 64, head * 2 > ids.count {
                    ids.removeFirst(head)
                    head = 0
                }
                // Mostly ids that left: drop them, so a volume that stays held back doesn't build a backlog.
                if kept > 2 * waiting.count + 64 {
                    ids = ids[head...].filter { waiting[$0] != nil }
                    head = 0
                }
            }
        }

        var isEmpty: Bool { waiting.isEmpty }
        var count: Int { waiting.count }

        mutating func add(_ job: Job) {
            // Cancelled already: its caller's `onCancel` ran before it joined.
            guard job.isWaiting() else { return }
            waiting[job.id] = job
            switch job.urgency {
            case .now: now.ids.append(job.id)
            case .ahead: ahead.ids.append(job.id)
            }
        }

        mutating func remove(_ id: UInt64) {
            guard waiting.removeValue(forKey: id) != nil else { return }
            tidy()
        }

        /// Moves queued `ahead` reads for `path` into the `now` queue in place, without cancelling them.
        mutating func promote(_ path: String) {
            var promoted: [UInt64] = []
            for id in ahead.ids[ahead.head...] {
                guard var job = waiting[id], job.urgency == .ahead, job.path == path else { continue }
                job.urgency = .now
                waiting[id] = job
                promoted.append(id)
            }
            if !promoted.isEmpty {
                now.ids.append(contentsOf: promoted)
            }
        }

        /// Up to `limit` reads whose callers still wait, `now` ones first.
        mutating func take(_ limit: Int) -> [Job] {
            var taken: [Job] = []
            while taken.count < limit, let job = now.next(in: &waiting) ?? ahead.next(in: &waiting) {
                if job.isWaiting() {
                    taken.append(job)
                }
            }
            tidy()
            return taken
        }

        /// Back at the front, in their order, for the next call.
        mutating func putBack(_ jobs: [Job]) {
            // Callers that stopped waiting while their reads were in a call aren't kept.
            let jobs = jobs.filter { $0.isWaiting() }
            for job in jobs {
                waiting[job.id] = job
            }
            now.ids = jobs.filter { $0.urgency == .now }.map(\.id) + now.ids[now.head...]
            now.head = 0
            ahead.ids = jobs.filter { $0.urgency == .ahead }.map(\.id) + ahead.ids[ahead.head...]
            ahead.head = 0
        }

        private mutating func tidy() {
            if waiting.isEmpty {
                self = Line()
                return
            }
            now.tidy(keeping: waiting)
            ahead.tidy(keeping: waiting)
        }
    }

    private struct State {
        var health = VolumeHealth()
        var lines: [String: Line] = [:]
        /// When each held-back volume is next tried; at most one wake-up waits per volume and time.
        var wakeUps: [String: ContinuousClock.Instant] = [:]
        var lastID: UInt64 = 0
    }

    private enum Next {
        case nothing
        case run([Job])
        case wakeUp(at: ContinuousClock.Instant)
    }

    private let lane: BlockingIO
    private let timeout: Duration
    private let batchLimit: Int
    private let volume: @Sendable (URL) -> String
    private let pause: @Sendable (URL) -> Void
    private let state = OSAllocatedUnfairLock(initialState: State())

    /// Reads run on `lane`, up to `batchLimit` of one volume's in a call. `volume` says which volume a file is on;
    /// `pause` runs before each read, on its thread, for tests and debug checks that make a volume stop answering.
    public init(
        lane: BlockingIO, timeout: Duration = .seconds(3), batchLimit: Int = 32,
        volume: @escaping @Sendable (URL) -> String = VolumeKey.of, pause: @escaping @Sendable (URL) -> Void = { _ in }
    ) {
        self.lane = lane
        self.timeout = timeout
        self.batchLimit = batchLimit
        self.volume = volume
        self.pause = pause
    }

    /// Runs `read` on `url` in its volume's turn, and returns what it returns. Waits as long as the volume doesn't
    /// answer, holding no thread; throws `CancellationError` at once if the caller is cancelled first.
    public func read<T: Sendable>(
        _ url: URL, urgency: Urgency = .now, _ read: @escaping @Sendable (URL) throws -> T
    ) async throws -> T {
        let handoff = Handoff<T>()
        let volume = volume(url)
        let pause = pause
        let id = state.withLock {
            $0.lastID += 1
            return $0.lastID
        }
        let job = Job(
            id: id, path: url.path, urgency: urgency,
            run: {
                pause(url)
                do {
                    handoff.finish(with: .success(try read(url)))
                } catch is Unreachable {
                    return false
                } catch {
                    handoff.finish(with: .failure(error))
                }
                return true
            },
            isWaiting: { handoff.isWaiting },
            giveUp: { handoff.finish(with: .failure(Unreachable())) })
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard handoff.wait(with: continuation) else { return }
                state.withLock { $0.lines[volume, default: Line()].add(job) }
                pump(volume)
            }
        } onCancel: {
            handoff.finish(with: .failure(CancellationError()))
            state.withLock {
                $0.lines[volume]?.remove(id)
                if $0.lines[volume]?.isEmpty == true { $0.lines[volume] = nil }
            }
        }
    }

    /// Moves any queued `ahead` reads for `url` into the `now` queue without cancelling work already started.
    public func promote(_ url: URL) {
        let volume = volume(url)
        let path = url.path
        state.withLock { $0.lines[volume]?.promote(path) }
    }

    /// Whether the volume `url` is on stopped answering and hasn't answered since.
    public func isUnresponsive(at url: URL) -> Bool {
        isUnresponsive(volume(url))
    }

    /// Reads of `volume` waiting for a turn; for tests.
    func waitingCount(_ volume: String) -> Int {
        state.withLock { $0.lines[volume]?.count ?? 0 }
    }

    func isUnresponsive(_ volume: String) -> Bool {
        state.withLock { $0.health.isUnresponsive(volume) }
    }

    // MARK: Turns

    /// Starts the volume's next call if it may run now, or has it tried again when it may.
    private func pump(_ volume: String) {
        let now = ContinuousClock.now
        let next: Next = state.withLock { state in
            // Taken out while it changes: a second reference would make taking a batch copy the whole line.
            guard var line = state.lines.removeValue(forKey: volume) else { return .nothing }
            defer {
                if !line.isEmpty { state.lines[volume] = line }
            }
            switch state.health.turn(of: volume, at: now) {
            case .wait:
                return .nothing
            case .retry(let at):
                if let planned = state.wakeUps[volume], planned <= at { return .nothing }
                state.wakeUps[volume] = at
                return .wakeUp(at: at)
            case .start:
                let jobs = line.take(batchLimit)
                guard !jobs.isEmpty else { return .nothing }
                state.health.started(volume)
                return .run(jobs)
            }
        }
        switch next {
        case .nothing:
            break
        case .run(let jobs):
            run(Batch(jobs), on: volume)
        case .wakeUp(let at):
            Task {
                try? await Task.sleep(until: at, clock: .continuous)
                state.withLock {
                    if $0.wakeUps[volume] == at { $0.wakeUps[volume] = nil }
                }
                pump(volume)
            }
        }
    }

    private func run(_ batch: Batch, on volume: String) {
        Task {
            let watchdog = Task { await watch(batch, on: volume) }
            // Never cancelled: this task isn't, and the lane only stops waiting for a cancelled caller.
            let outcome = (try? await lane.run { _ in batch.run() }) ?? .answered
            watchdog.cancel()
            let now = ContinuousClock.now
            state.withLock { state in
                var left = batch.unanswered
                // The first is the read that found the volume unreachable. One that always does is one file's
                // trouble, not its volume's: once it gives up, the rest go on without waiting.
                var gaveUp = false
                if outcome == .unreachable, !left.isEmpty {
                    left[0].attempts += 1
                    if left[0].attempts >= Self.attemptLimit {
                        left.removeFirst().giveUp()
                        gaveUp = true
                    }
                }
                if batch.wasAbandoned {
                    if gaveUp {
                        state.health.gaveUp(volume, late: true)
                    } else {
                        state.health.returnedLate(volume, at: now, answering: outcome == .answered)
                    }
                } else if outcome == .answered {
                    state.health.answered(volume)
                } else if gaveUp {
                    state.health.gaveUp(volume)
                } else {
                    state.health.failed(volume, at: now)
                }
                if !left.isEmpty {
                    state.lines[volume, default: Line()].putBack(left)
                }
            }
            pump(volume)
        }
    }

    /// Gives up waiting for `batch` once a read in it runs longer than `timeout`, and has its reads not yet started
    /// wait for another call.
    private func watch(_ batch: Batch, on volume: String) async {
        while true {
            let deadline = (batch.readStarted ?? .now) + timeout
            do {
                try await Task.sleep(until: deadline, clock: .continuous)
            } catch {
                return
            }
            let now = ContinuousClock.now
            // Given up under the same lock as the run's end takes: a read coming back meanwhile then finds the
            // volume marked, and its return counts against that.
            let gaveUp = state.withLock { state in
                guard let left = batch.abandon(ifReadStartedBefore: now - timeout) else { return false }
                state.health.timedOut(volume, at: now)
                if !left.isEmpty {
                    state.lines[volume, default: Line()].putBack(left)
                }
                return true
            }
            guard gaveUp else { continue }
            pump(volume)
            return
        }
    }

    /// One call's reads, run in turn on a thread of the lane, while the watchdog checks on them from another.
    private final class Batch: Sendable {
        enum Outcome: Sendable { case answered, unreachable }

        private struct Progress {
            /// The read running, or the next to run.
            var index = 0
            var readStarted: ContinuousClock.Instant?
            /// Reads from here on were handed back when the watchdog gave up.
            var handedBackFrom: Int?
            /// The read that found the volume unreachable.
            var unreachableAt: Int?
        }

        private let jobs: [Job]
        private let progress = OSAllocatedUnfairLock(initialState: Progress())

        init(_ jobs: [Job]) {
            self.jobs = jobs
        }

        var readStarted: ContinuousClock.Instant? { progress.withLock { $0.readStarted } }
        var wasAbandoned: Bool { progress.withLock { $0.handedBackFrom != nil } }

        /// Reads that handed nothing over and weren't handed back already: from the one that found the volume
        /// unreachable on.
        var unanswered: [Job] {
            progress.withLock { progress in
                guard let from = progress.unreachableAt else { return [] }
                return Array(jobs[from..<(progress.handedBackFrom ?? jobs.count)])
            }
        }

        func run() -> Outcome {
            for index in jobs.indices {
                let job: Job? = progress.withLock { progress in
                    guard progress.handedBackFrom == nil else { return nil }
                    progress.index = index
                    progress.readStarted = .now
                    return jobs[index]
                }
                guard let job else { break }
                let answered = !job.isWaiting() || job.run()
                progress.withLock { progress in
                    progress.readStarted = nil
                    progress.index = index + 1
                    if !answered { progress.unreachableAt = index }
                }
                if !answered { return .unreachable }
            }
            return .answered
        }

        /// Gives up on the batch if its running read started before `limit`, and returns the reads that haven't
        /// started; `nil` when it didn't give up.
        func abandon(ifReadStartedBefore limit: ContinuousClock.Instant) -> [Job]? {
            progress.withLock { progress in
                guard let started = progress.readStarted, started <= limit, progress.handedBackFrom == nil else {
                    return nil
                }
                progress.handedBackFrom = progress.index + 1
                return Array(jobs[(progress.index + 1)...])
            }
        }
    }
}
