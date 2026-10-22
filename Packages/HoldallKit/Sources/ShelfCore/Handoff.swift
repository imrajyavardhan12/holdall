import os

/// Hands one outcome to one waiting continuation, in whichever order the two arrive. The first outcome wins;
/// later ones are ignored.
///
/// For callbacks that can fire before the caller has begun waiting, such as a cancellation, or a URLSession task
/// that completes before it was ever resumed.
public final class Handoff<T: Sendable>: Sendable {
    private enum State {
        case empty
        /// The outcome arrived before anyone waited for it.
        case arrived(Result<T, any Error>)
        case waiting(CheckedContinuation<T, any Error>)
        case delivered
    }

    private let state = OSAllocatedUnfairLock(initialState: State.empty)

    public init() {}

    /// Whether a continuation is waiting and no outcome has arrived yet.
    public var isWaiting: Bool {
        state.withLock { if case .waiting = $0 { true } else { false } }
    }

    /// Waits with `continuation`, once per handoff. Returns `false` when the outcome had already arrived:
    /// `continuation` has then been resumed with it, and there is nothing left to start.
    public func wait(with continuation: CheckedContinuation<T, any Error>) -> Bool {
        let arrived: Result<T, any Error>? = state.withLock {
            switch $0 {
            case .empty:
                $0 = .waiting(continuation)
                return nil
            case .arrived(let outcome):
                $0 = .delivered
                return outcome
            case .waiting, .delivered:
                preconditionFailure("A handoff is waited for once")
            }
        }
        guard let arrived else { return true }
        continuation.resume(with: arrived)
        return false
    }

    public func finish(with outcome: Result<T, any Error>) {
        let continuation: CheckedContinuation<T, any Error>? = state.withLock {
            switch $0 {
            case .empty:
                $0 = .arrived(outcome)
                return nil
            case .waiting(let continuation):
                $0 = .delivered
                return continuation
            case .arrived, .delivered:
                return nil
            }
        }
        continuation?.resume(with: outcome)
    }
}
