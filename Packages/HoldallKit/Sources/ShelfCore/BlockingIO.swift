import Dispatch
import os

/// Runs blocking calls (listing a folder, resolving a host name) away from the threads Swift concurrency shares.
///
/// Swift concurrency keeps one thread per core and never adds more, so a few calls stuck on an unresponsive
/// network volume or DNS server would stall every task in the app. Each `BlockingIO` runs at most `limit` calls
/// at a time on threads of their own; the rest wait in line without holding a thread, so stuck calls can't
/// exhaust Dispatch's threads either.
///
/// A call can't be interrupted once it has started. A caller that is cancelled, or whose deadline passes, stops
/// waiting at once: a call still in line is dropped from it, and one already running finishes on its own with
/// its result discarded.
public final class BlockingIO: Sendable {
    public struct TimedOut: Error {}

    /// Folder listings.
    public static let fileSystem = BlockingIO(name: "file-system", limit: 16)
    /// DNS lookups for link previews.
    public static let nameResolution = BlockingIO(name: "name-resolution", limit: 4)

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
        let waiter = Waiter<T>()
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

    /// Hands a call's outcome to its caller exactly once, whichever comes first: the result or a cancellation.
    private final class Waiter<T: Sendable>: Sendable {
        private enum State {
            case starting
            /// Cancelled before the caller began waiting.
            case cancelledEarly(Result<T, any Error>)
            case waiting(CheckedContinuation<T, any Error>)
            case delivered
        }

        private let state = OSAllocatedUnfairLock(initialState: State.starting)

        var isWaiting: Bool {
            state.withLock { if case .waiting = $0 { true } else { false } }
        }

        /// Called once per waiter. Returns `false` when the caller was cancelled before it began waiting; the
        /// continuation has then been resumed already.
        func wait(with continuation: CheckedContinuation<T, any Error>) -> Bool {
            let early: Result<T, any Error>? = state.withLock {
                switch $0 {
                case .starting:
                    $0 = .waiting(continuation)
                    return nil
                case .cancelledEarly(let outcome):
                    $0 = .delivered
                    return outcome
                case .waiting, .delivered:
                    preconditionFailure("A waiter waits once")
                }
            }
            guard let early else { return true }
            continuation.resume(with: early)
            return false
        }

        func finish(with outcome: Result<T, any Error>) {
            let continuation: CheckedContinuation<T, any Error>? = state.withLock {
                switch $0 {
                case .starting:
                    $0 = .cancelledEarly(outcome)
                    return nil
                case .waiting(let continuation):
                    $0 = .delivered
                    return continuation
                case .cancelledEarly, .delivered:
                    return nil
                }
            }
            continuation?.resume(with: outcome)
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
