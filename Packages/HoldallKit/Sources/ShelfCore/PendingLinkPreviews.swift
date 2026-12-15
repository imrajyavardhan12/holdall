import Foundation

/// Quit can skip the picture, not the link. Track previews across all shelves, including closed ones whose
/// deliveries still have to reach Recent or a hidden pin.
@MainActor
public final class PendingLinkPreviews {
    private var pending: [UUID: Task<Void, Never>] = [:]
    public var isPending: Bool { !pending.isEmpty }
    public var onDrained: (() -> Void)?

    public init() {}

    public func start<Preview>(
        fetch: @escaping @MainActor () async -> Preview?, deliver: @escaping @MainActor (Preview?) -> Void
    ) {
        let id = UUID()
        pending[id] = Task {
            let result = Task.isCancelled ? nil : await fetch()
            deliver(Task.isCancelled ? nil : result)
            pending[id] = nil
            if pending.isEmpty { onDrained?() }
        }
    }

    /// Cancel only the fetch. Its task still delivers a plain link through the normal save path.
    public func skip() {
        for task in pending.values { task.cancel() }
    }
}
