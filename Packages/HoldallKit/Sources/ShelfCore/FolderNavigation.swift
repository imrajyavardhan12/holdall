import Foundation

/// Where the item list is: the shelf's top level, or folders opened from one of its items, and which listing of
/// the open folder it waits for. The list does the listing; this decides which result is still wanted.
public struct FolderNavigation: Equatable, Sendable {
    /// One request to list a folder. Only the latest one's result is shown.
    public struct Listing: Equatable, Sendable {
        public let folder: URL
        let number: Int
    }

    /// Folders opened from the shelf, innermost last. Empty at the shelf's top level.
    public private(set) var path: [URL] = []
    /// The listing whose result is wanted, and whether the list shows "Loading…" until it arrives.
    private struct Awaited: Equatable, Sendable {
        let listing: Listing
        let showsLoading: Bool
    }

    /// Set while a listing runs.
    private var awaited: Awaited?
    private var listingCount = 0

    public init() {}

    public var current: URL? { path.last }
    public var isAtTop: Bool { path.isEmpty }

    /// Whether the list shows "Loading…". Leaving the folder, by any route, ends it.
    public var isLoading: Bool { awaited?.showsLoading ?? false }

    /// Opens `folder`, inside the current one. Then list it (`startListing`).
    public mutating func enter(_ folder: URL) {
        path.append(folder)
        stopListing()
    }

    /// Leaves the open folder and returns it (to select it in its parent), or `nil` at the top level. Back in a
    /// folder, list it again.
    public mutating func goBack() -> URL? {
        guard let left = path.popLast() else { return nil }
        stopListing()
        return left
    }

    public mutating func returnToTop() {
        path = []
        stopListing()
    }

    /// Returns to the top level when the shelf no longer holds the item the open folders start from. Returns
    /// whether it did.
    public mutating func shelfChanged(holding items: [URL]) -> Bool {
        guard let root = path.first?.standardizedFileURL,
            !items.contains(where: { $0.standardizedFileURL == root })
        else { return false }
        returnToTop()
        return true
    }

    /// Starts a listing of the open folder, replacing any running one; `nil` at the top level. With
    /// `showingLoading`, the list shows "Loading…" until it arrives; without (a reload in place), a "Loading…"
    /// already showing stays until this listing arrives.
    public mutating func startListing(showingLoading: Bool) -> Listing? {
        guard let current else { return nil }
        listingCount += 1
        let listing = Listing(folder: current, number: listingCount)
        awaited = Awaited(listing: listing, showsLoading: isLoading || showingLoading)
        return listing
    }

    /// Whether `listing`'s result should be shown: it is the latest listing of the open folder. Ends loading.
    public mutating func finishListing(_ listing: Listing) -> Bool {
        guard listing == awaited?.listing else { return false }
        stopListing()
        return true
    }

    private mutating func stopListing() {
        awaited = nil
    }
}
