import Dispatch
import os

/// Runs blocking calls (listing a folder, resolving a host name) away from the threads Swift concurrency shares.
///
/// Swift concurrency keeps one thread per core and never adds more, so a few calls stuck on an unresponsive
/// network volume or DNS server would stall every task in the app. Each `BlockingIO` runs at most `limit` calls
/// at a time on threads of their own; the rest wait in line without holding a thread. The lanes draw on the same
/// few dozen Dispatch threads as the rest of the app, so keep the sum of their limits well below that (see below).
///
/// A call can't be interrupted once it has started. A caller that is cancelled, or whose deadline passes, stops
/// waiting at once: a call still in line is dropped from it, and one already running finishes on its own with
/// its result discarded.
public final class BlockingIO: Sendable {
    public struct TimedOut: Error {}

    // Each limit trades threads against waiting: stuck calls pin up to `limit` threads until they return, and
    // once that many are stuck every later call waits, even a healthy one. The two total 24.

    /// Folder listings. Twelve listings stuck on unresponsive volumes block the next one, even of a local folder.
    public static let fileSystem = BlockingIO(name: "file-system", limit: 12)
    /// DNS lookups for link previews. Wide enough that a drop of many links rarely waits for a turn (a wait
    /// counts against each preview's time budget).
    public static let nameResolution = BlockingIO(name: "name-resolution", limit: 12)

    private struct Line {
        var running = 0
        var waiting: [(id: UInt64, call: @Sendable () -> Void)] = []
        var lastID: UInt64 = 0
    }

    private let limit: Int
    private let threads: DispatchQueue
    private let line = OSAllocatedUnfairLock(initialState: Line())

    init(name: String, limit: Int) {
        self.limit = limit
        threads = DispatchQueue(
            label: "io.github.imrajyavardhan12.Holdall.\(name)", qos: .userInitiated, attributes: .concurrent)
    }

    /// Calls running, and calls waiting for their turn; for tests.
    var load: (running: Int, waiting: Int) {
        line.withLock { ($0.running, $0.waiting.count) }
    }

    /// Runs `work` and returns its result, throwing `TimedOut` if `deadline` passes first (waiting in line counts)
    /// and `CancellationError` if the calling task is cancelled first.
    public func run<T: Sendable>(
        until deadline: ContinuousClock.Instant? = nil, _ work: @escaping @Sendable () throws -> T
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

    private func enqueue<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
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
                    waiter.finish(with: Result(catching: work))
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
                $0.waiting.append((id, call))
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
        line.withLock { $0.waiting.removeAll { $0.id == id } }
    }

    private func start(_ call: @escaping @Sendable () -> Void) {
        threads.async {
            call()
            let next: (@Sendable () -> Void)? = self.line.withLock {
                guard !$0.waiting.isEmpty else {
                    $0.running -= 1
                    return nil
                }
                return $0.waiting.removeFirst().call
            }
            if let next {
                self.start(next)
            }
        }
    }
}

extension ContinuousClock.Instant {
    /// Seconds from `now` until this instant, or `nil` once it has passed.
    public func secondsLeft(from now: ContinuousClock.Instant = .now) -> Double? {
        let left = now.duration(to: self) / .seconds(1)
        return left > 0 ? left : nil
    }
}
