import Foundation

/// Requests that must wait for file work. A shelf may need pinning before it hides.
public struct ShelfRequests: Sendable {
    public enum Wait: Equatable, Sendable {
        case action, bookmarks
        /// The user has to say whether to close without these items, which can't be saved.
        case answer(without: Set<UUID>)
    }

    public var pinAfterBookmarks = false
    public var closeAfter: Wait?

    public init() {}

    /// Retry missing bookmarks on an explicit save, not when completing the same save.
    public var isWaitingForBookmarks: Bool { pinAfterBookmarks || closeAfter == .bookmarks }

    /// The items a close waits for the user's answer about.
    public var unsaved: Set<UUID>? {
        if case .answer(let items) = closeAfter { items } else { nil }
    }

    /// Showing the shelf supersedes any deferred close, never a pin.
    public mutating func show() {
        closeAfter = nil
    }
}
