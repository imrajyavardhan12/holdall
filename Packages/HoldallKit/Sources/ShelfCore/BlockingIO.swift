import Dispatch
import os

/// Runs blocking calls (listing a folder, resolving a host name) away from the threads Swift concurrency shares.
///
/// Swift concurrency keeps one thread per core and never adds more, so a few calls stuck on an unresponsive
/// network volume or DNS server would stall every task in the app. Each `BlockingIO` runs at most `limit` calls
/// at a time on threads of their own; the rest wait in line without holding a thread. The lanes draw on Dispatch's
/// limited thread pool (a few dozen threads) along with the app's other Dispatch work, so the sum of their limits must
/// leave room for it (see below).
///
/// A caller that is cancelled, or whose deadline passes, stops waiting at once: a call still in line is dropped from
/// it, and one already running finishes on its own with its result discarded. A long call can stop early by checking
/// the ``Cancellation`` it is handed; a call blocked inside the system can't be interrupted.
public final class BlockingIO: Sendable {
    public struct TimedOut: Error {}

    // Each limit trades threads against waiting: stuck calls pin up to `limit` threads until they return, and
    // once that many are stuck every later call waits, even a healthy one. The seven total 47, under three
    // quarters of the pool; a new lane, or other code that blocks Dispatch threads, eats into what remains.

    /// Folder listings. Ten listings stuck on unresponsive volumes block the next one, even of a local folder.
    public static let fileSystem = BlockingIO(name: "file-system", limit: 10)
    /// DNS lookups for link previews. Wide enough that a drop of many links rarely waits for a turn (a wait
    /// counts against each preview's time budget).
    public static let nameResolution = BlockingIO(name: "name-resolution", limit: 12)
    /// Sizes, dimensions and other facts the item list shows. Apart from listings, because sizing a large folder
    /// takes a while even when nothing is stuck: ten such scans delay the rest of the facts, never a listing.
    /// Calls are served first come first served, so the item list hands out a few reads at a time (``LoadOrder``),
    /// never more than this runs at once. A read the list stopped waiting for runs on until it notices, or until the
    /// system call it is stuck in returns.
    public static let itemFacts = BlockingIO(name: "item-facts", limit: 10, qos: .utility)
    /// What shelves show of their items before previews (``FileLook``, file icons), read through ``VolumeReads``, which
    /// lets a volume that stops answering hold at most two of these: six leave room for three such volumes.
    public static let fileLooks = BlockingIO(name: "file-looks", limit: 6)
    /// Bookmarks of files on other volumes (``BookmarkMaker``), which a shelf can't be saved without. Read through
    /// ``VolumeReads`` too: five leave one for the rest when two such volumes stop answering.
    static let bookmarks = BlockingIO(name: "bookmarks", limit: 5)
    /// Bookmarks of files on the startup disk and in Holdall's own storage, where a file is often the only copy:
    /// nothing stuck elsewhere may keep them from being saved. Two for the disk, as for any volume, and one for
    /// Holdall's own.
    static let startupBookmarks = BlockingIO(name: "startup-bookmarks", limit: 3)
    /// Copies on their way into Holdall's own storage of shared files (``SharedFile``), in memory only until then, and of
    /// files macOS may delete (``DroppedFiles``): nothing stuck elsewhere may keep them from being written.
    public static let sharedCopies = BlockingIO(name: "shared-copies", limit: 1)

    /// Calls running and calls waiting, first come first served. A list can queue thousands of calls and cancel them
    /// all at once from the main thread, so joining, leaving and taking the next turn each cost O(1) on average.
    private struct Line {
        var running = 0
        var lastID: UInt64 = 0
        private var waiting: [UInt64: @Sendable () -> Void] = [:]
        /// Ids in the order they joined, from `head` on. Ids that left are skipped when their turn comes.
        private var order: [UInt64] = []
        private var head = 0

        var waitingCount: Int { waiting.count }
        /// Ids still kept in `order`, including ones that left: how well the line tidies up.
        var keptCount: Int { order.count - head }

        mutating func join(id: UInt64, call: @escaping @Sendable () -> Void) {
            waiting[id] = call
            order.append(id)
        }

        mutating func leave(id: UInt64) {
            guard waiting.removeValue(forKey: id) != nil else { return }
            // Empty: give back what a burst of calls took, even while every slot is stuck and `next` never runs.
            if waiting.isEmpty {
                order = []
                waiting = [:]
                head = 0
                return
            }
            // Mostly ids that left: drop them, so a long outage with every slot stuck doesn't build a backlog.
            if order.count - head > 2 * waiting.count + 64 {
                order = order[head...].filter { waiting[$0] != nil }
                head = 0
            }
        }

        mutating func next() -> (@Sendable () -> Void)? {
            while head < order.count {
                let id = order[head]
                head += 1
                if let call = waiting.removeValue(forKey: id) {
                    if head > 64, head * 2 > order.count {
                        order.removeFirst(head)
                        head = 0
                    }
                    return call
                }
            }
            // Empty: give back what a burst of calls took.
            order = []
            waiting = [:]
            head = 0
            return nil
        }
    }

    /// Calls run at once at most.
    public let limit: Int
    private let threads: DispatchQueue
    private let line = OSAllocatedUnfairLock(initialState: Line())

    init(name: String, limit: Int, qos: DispatchQoS = .userInitiated) {
        self.limit = limit
        threads = DispatchQueue(label: "io.github.imrajyavardhan12.Holdall.\(name)", qos: qos, attributes: .concurrent)
    }

    /// Calls running, and calls waiting for their turn; for tests.
    var load: (running: Int, waiting: Int) {
        line.withLock { ($0.running, $0.waitingCount) }
    }

    /// Entries the line keeps for calls waiting or gone; for tests.
    var lineLength: Int {
        line.withLock { $0.keptCount }
    }

    /// Runs `work` and returns its result, throwing `TimedOut` if `deadline` passes first (waiting in line counts)
    /// and `CancellationError` if the calling task is cancelled first.
    public func run<T: Sendable>(
        until deadline: ContinuousClock.Instant? = nil, _ work: @escaping @Sendable () throws -> T
    ) async throws -> T {
        try await run(until: deadline) { _ in try work() }
    }

    /// Runs `work` as `run(until:_:)` does, handing it a ``Cancellation`` that turns true once the caller stops
    /// waiting, so a long call can give up its slot early.
    public func run<T: Sendable>(
        until deadline: ContinuousClock.Instant? = nil, _ work: @escaping @Sendable (Cancellation) throws -> T
    ) async throws -> T {
        guard let deadline else { return try await enqueue(work) }
        return try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await self.enqueue(work) }
            group.addTask {
                try await Task.sleep(until: deadline, clock: .continuous)
                throw TimedOut()
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw TimedOut() }
            return first
        }
    }

    private func enqueue<T: Sendable>(_ work: @escaping @Sendable (Cancellation) throws -> T) async throws -> T {
        let waiter = Handoff<T>()
        let id = line.withLock {
            $0.lastID += 1
            return $0.lastID
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard waiter.wait(with: continuation) else { return }
                submit(id: id) {
                    // Cancelled between waiting and joining the line, so `withdraw` missed it: skip the call.
                    guard waiter.isWaiting else { return }
                    // A deadline ends the wait by cancelling it too (`run`), so both end up in `onCancel` below.
                    waiter.finish(with: Result { try work(Cancellation { !waiter.isWaiting }) })
                }
            }
        } onCancel: {
            waiter.finish(with: .failure(CancellationError()))
            withdraw(id: id)
        }
    }

    private func submit(id: UInt64, _ call: @escaping @Sendable () -> Void) {
        let startsNow = line.withLock {
            guard $0.running < limit else {
                $0.join(id: id, call: call)
                return false
            }
            $0.running += 1
            return true
        }
        if startsNow {
            start(call)
        }
    }

    private func withdraw(id: UInt64) {
        line.withLock { $0.leave(id: id) }
    }

    private func start(_ call: @escaping @Sendable () -> Void) {
        threads.async {
            call()
            let next: (@Sendable () -> Void)? = self.line.withLock {
                guard let next = $0.next() else {
                    $0.running -= 1
                    return nil
                }
                return next
            }
            if let next {
                self.start(next)
            }
        }
    }
}

extension BlockingIO {
    /// Runs `work` and waits for it to end, even when the calling task is cancelled meanwhile: `work` is then told to
    /// stop through its ``Cancellation``, and this throws `CancellationError` once it has returned. For work whose
    /// end must be known, such as cleaning up, or a copy whose results must not be lost; `run` stops waiting at once.
    public func runToEnd<T: Sendable>(_ work: @escaping @Sendable (Cancellation) throws -> T) async throws -> T {
        let stopped = OSAllocatedUnfairLock(initialState: false)
        let result: Result<T, any Error> = await withTaskCancellationHandler {
            // Not a child task: it isn't cancelled with the caller, so the wait lasts until `work` returns.
            await Task {
                do {
                    return .success(
                        try await self.run { cancellation in
                            try work(Cancellation { cancellation.isCancelled || stopped.withLock { $0 } })
                        })
                } catch {
                    return .failure(error)
                }
            }.value
        } onCancel: {
            stopped.withLock { $0 = true }
        }
        let value = try result.get()
        try Task.checkCancellation()
        return value
    }
}

extension ContinuousClock.Instant {
    /// Seconds from `now` until this instant, or `nil` once it has passed.
    public func secondsLeft(from now: ContinuousClock.Instant = .now) -> Double? {
        let left = now.duration(to: self) / .seconds(1)
        return left > 0 ? left : nil
    }
}
