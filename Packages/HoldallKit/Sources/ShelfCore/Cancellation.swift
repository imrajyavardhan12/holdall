/// Tells long blocking work when to stop early.
///
/// Work running on a thread of its own (``BlockingIO``) has no current task, so `Task.isCancelled` is always
/// false there. Such work is handed a `Cancellation` instead, and checks it as it goes.
public struct Cancellation: Sendable {
    private let check: @Sendable () -> Bool

    public init(_ isCancelled: @escaping @Sendable () -> Bool) {
        check = isCancelled
    }

    /// For work nobody stops early.
    public static let never = Cancellation { false }

    public var isCancelled: Bool { check() }

    /// Throws `CancellationError` once cancelled, as `Task.checkCancellation()` does.
    public func checkCancellation() throws {
        if isCancelled {
            throw CancellationError()
        }
    }
}
