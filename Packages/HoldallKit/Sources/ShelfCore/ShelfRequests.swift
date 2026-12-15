/// Requests that must wait for file work. A shelf may need pinning before it hides.
public struct ShelfRequests: Sendable {
    public enum Wait: Sendable { case action, bookmarks }

    public var pinAfterBookmarks = false
    public var closeAfter: Wait?

    public init() {}

    /// Retry missing bookmarks on an explicit save, not when completing the same save.
    public var isWaitingForBookmarks: Bool { pinAfterBookmarks || closeAfter == .bookmarks }

    /// Showing the shelf supersedes either deferred close, never a pin.
    public mutating func show() {
        closeAfter = nil
    }
}
