import Foundation

/// A shelf the user pinned: kept with its items, name, color and place on screen until they unpin it. Closing it
/// only hides it (ADR 0010).
public struct PinnedShelf: Codable, Identifiable, Equatable, Sendable {
    /// Where the shelf was on screen: its origin with the item list closed, and the edge it was docked to.
    public struct Placement: Codable, Equatable, Sendable {
        public var x: Double
        public var y: Double
        public var dockedEdge: EdgeDock.Edge?

        public init(x: Double, y: Double, dockedEdge: EdgeDock.Edge?) {
            self.x = x
            self.y = y
            self.dockedEdge = dockedEdge
        }

        private enum CodingKeys: String, CodingKey {
            case x, y, dockedEdge
        }

        /// An edge this version doesn't know (saved by a later one) reads as undocked, rather than failing the file.
        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            x = try container.decode(Double.self, forKey: .x)
            y = try container.decode(Double.self, forKey: .y)
            dockedEdge = try container.decodeIfPresent(String.self, forKey: .dockedEdge).flatMap(EdgeDock.Edge.init)
        }

        public func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(x, forKey: .x)
            try container.encode(y, forKey: .y)
            try container.encodeIfPresent(dockedEdge?.rawValue, forKey: .dockedEdge)
        }
    }

    public let id: UUID
    public internal(set) var label: ShelfLabel
    public internal(set) var items: [ArchivedShelf.Item]
    /// `nil` until the shelf has been placed; it then opens where new shelves do.
    public internal(set) var placement: Placement?
    /// Whether it is showing; a hidden one is brought back from the menu.
    public internal(set) var isOpen: Bool
}

/// Persists pinned shelves in a small versioned JSON file, in the order they were pinned (ADR 0010).
///
/// Every change is saved at once: a pinned shelf must come back after a crash as it was. Items are kept as
/// bookmarks, like recent shelves (`RecentShelfArchive`).
public final class PinnedShelfStore {
    private struct Envelope: Codable {
        static let currentVersion = 1
        var version: Int
        var shelves: [PinnedShelf]
    }

    public enum StoreError: Error, Equatable {
        case unsupportedVersion(Int)
    }

    public let fileURL: URL
    private let policy: BookmarkPolicy
    public private(set) var shelves: [PinnedShelf] = []

    public init(fileURL: URL, policy: BookmarkPolicy) {
        self.fileURL = fileURL
        self.policy = policy
    }

    /// Store under Application Support, using security-scoped bookmarks.
    public static func applicationDefault(fileManager: FileManager = .default) throws -> PinnedShelfStore {
        let support = try fileManager.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return PinnedShelfStore(fileURL: support.appendingPathComponent("PinnedShelves.json"), policy: .securityScoped)
    }

    /// Loads the store from disk. A missing file is an empty store. A file from a later version throws, and must
    /// then be left alone: saving over it would lose what it holds.
    public func load() throws {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            shelves = []
            return
        }
        let envelope = try Self.decoder.decode(Envelope.self, from: Data(contentsOf: fileURL))
        guard envelope.version == Envelope.currentVersion else {
            throw StoreError.unsupportedVersion(envelope.version)
        }
        shelves = envelope.shelves
    }

    public func shelf(id: UUID) -> PinnedShelf? {
        shelves.first { $0.id == id }
    }

    /// What `save` saved, and the items it couldn't (their files can no longer be bookmarked).
    public struct Saved {
        public let shelf: PinnedShelf
        public let unsaved: [ShelfItem]
    }

    /// Pins a shelf, or saves a pinned one as it is now: a new one goes last, a known one stays where it is.
    ///
    /// An item saved before keeps its bookmark, matched by its identity: a file reachable only through that
    /// bookmark (a shelf shown again from it) may not be bookmarkable afresh, and making a bookmark costs a round
    /// trip to the system. New items are bookmarked. Items out of reach when the shelf was shown (`restore`) stay
    /// pinned, where they were, until they are forgotten (`forgetUnavailableItems`).
    ///
    /// The file is written first: if that fails, nothing changes.
    ///
    /// - Parameter known: Bookmarks made ahead for the shelf's items (`ArchivedShelf.Item.bookmarks`): for those not
    ///   saved before, so pinning a large shelf doesn't make them all at once, and for every item's name.
    @discardableResult
    public func save(
        id: UUID, label: ShelfLabel, items: [ShelfItem], placement: PinnedShelf.Placement?, isOpen: Bool,
        known: [UUID: ItemBookmark] = [:]
    ) throws -> Saved {
        // Saved items of the shelf, or of its earlier pinning this session when it was unpinned since.
        let previous = (shelf(id: id)?.items ?? []) + (unpinned[id] ?? [])
        let byID = Dictionary(
            previous.compactMap { saved in saved.id.map { ($0, saved) } }, uniquingKeysWith: { first, _ in first })

        let fresh = refreshed[id] ?? [:]
        var saved: [ArchivedShelf.Item] = []
        var unsaved: [ShelfItem] = []
        for item in items {
            if let stored = fresh[item.id] ?? byID[item.id] {
                // Its name comes with the bookmark made ahead, when there is one: reading a thousand names from the
                // disk on every save, for a shelf moved or renamed, was a pause each time.
                saved.append(stored.standing(for: item, ahead: known[item.id]))
            } else if let new = ArchivedShelf.Item.saving(item, known: known, policy: policy) {
                saved.append(new)
            } else {
                unsaved.append(item)
            }
        }
        let stillAway = insertUnavailable(of: id, into: &saved, items: items)

        let shelf = PinnedShelf(id: id, label: label, items: saved, placement: placement, isOpen: isOpen)
        var updated = shelves
        if let index = updated.firstIndex(where: { $0.id == id }) {
            updated[index] = shelf
        } else {
            updated.append(shelf)
        }
        try write(updated)
        shelves = updated
        away[id]?.items = stillAway
        refreshed[id] = nil
        unpinned[id] = nil
        return Saved(shelf: shelf, unsaved: unsaved)
    }

    /// Puts the shelf's unavailable items back among `saved`, each after the last item still on the shelf that was
    /// before it when the shelf showed, unless the same item or the same file is on the shelf again (dropped again
    /// once its drive was back): that one is no longer unavailable.
    /// - Returns: The items still unavailable.
    private func insertUnavailable(of id: UUID, into saved: inout [ArchivedShelf.Item], items: [ShelfItem])
        -> [ArchivedShelf.Item]
    {
        guard let (unavailable, order) = away[id], !unavailable.isEmpty else { return [] }
        let paths = Set(items.map { Self.comparablePath(of: $0.url) })
        var stillAway: [ArchivedShelf.Item] = []
        for item in unavailable {
            let sameItem = saved.contains { $0.id != nil && $0.id == item.id }
            let sameFile =
                item.referencedFile(policy: policy).map { paths.contains(Self.comparablePath(of: $0)) } ?? false
            guard !sameItem, !sameFile else { continue }
            stillAway.append(item)
            var anchor: Int?
            for earlier in order.prefix(while: { $0 != item }).reversed() {
                anchor = saved.firstIndex { $0 == earlier || ($0.id != nil && $0.id == earlier.id) }
                if anchor != nil { break }
            }
            saved.insert(item, at: anchor.map { $0 + 1 } ?? 0)
        }
        return stillAway
    }

    /// Adds items that arrived after a pinned shelf was hidden (a file promise) to it as saved, keeping
    /// everything else. A shelf no longer pinned isn't pinned again: its items come back unsaved.
    /// - Returns: The items not saved.
    public func add(_ items: [ShelfItem], toShelf id: UUID) throws -> [ShelfItem] {
        guard let index = shelves.firstIndex(where: { $0.id == id }) else { return items }
        var updated = shelves
        var unsaved: [ShelfItem] = []
        for item in items where !updated[index].items.contains(where: { $0.id == item.id }) {
            if let new = ArchivedShelf.Item.bookmarking(item, policy: policy) {
                updated[index].items.append(new)
            } else {
                unsaved.append(item)
            }
        }
        try write(updated)
        shelves = updated
        return unsaved
    }

    /// How many of a shown shelf's items were out of reach when it was shown.
    public func unavailableCount(id: UUID) -> Int {
        away[id]?.items.count ?? 0
    }

    /// Unpins the items of a shown shelf that were out of reach when it was shown. The file is written first.
    public func forgetUnavailableItems(id: UUID) throws {
        guard let unavailable = away[id]?.items, !unavailable.isEmpty,
            let index = shelves.firstIndex(where: { $0.id == id })
        else { return }
        var updated = shelves
        updated[index].items.removeAll { unavailable.contains($0) }
        try write(updated)
        shelves = updated
        away[id] = nil
    }

    /// A path to compare files by, without touching the disk (a file on a drive that doesn't answer would block):
    /// `/var`, `/tmp` and `/etc` are spelled `/private/…` in bookmarks and plainly elsewhere.
    static func comparablePath(of url: URL) -> String {
        let path = url.standardizedFileURL.path
        for linked in ["/private/var/", "/private/tmp/", "/private/etc/"] where path.hasPrefix(linked) {
            return String(path.dropFirst("/private".count))
        }
        return path
    }

    /// Unpins a shelf. The file is written first: if that fails, nothing changes. Its saved items and its
    /// unavailable ones are remembered for the session, so pinning it again keeps every bookmark.
    public func remove(id: UUID) throws {
        let removed = shelf(id: id)?.items ?? []
        let updated = shelves.filter { $0.id != id }
        try write(updated)
        shelves = updated
        unpinned[id] = removed
    }

    /// The files pinned shelves refer to, shown or hidden, so cleanup keeps those in Holdall's storage
    /// (`RecentShelfArchive.referencedFiles` explains how they are read).
    public var referencedFiles: [URL] {
        Self.referencedFiles(of: shelves, policy: policy)
    }

    /// `referencedFiles` for shelves read earlier, for cleanup to work out off the main thread.
    public static func referencedFiles(of shelves: [PinnedShelf], policy: BookmarkPolicy) -> [URL] {
        shelves.flatMap(\.items).compactMap { $0.referencedFile(policy: policy) }
    }

    /// Resolves a pinned shelf's bookmarks back into live items. Items out of reach stay pinned when the shelf is
    /// saved: under the sandbox a file that can't be reached may as well be refused as deleted, and a drive may be
    /// unmounted, so only the user forgets them (`forgetUnavailableItems`). A drive isn't mounted for it (that could
    /// wait on the network). Stale bookmarks get fresh ones, made while the files are within reach and written by
    /// the next save.
    public func restore(_ shelf: PinnedShelf) -> RestoredShelf {
        let restored = Self.resolve(shelf, policy: policy)
        didRestore(shelf, restored)
        return restored
    }

    /// The resolving half of `restore`, which can block on a drive that doesn't answer: run it off the main thread
    /// (`BlockingIO`), then hand the result to `didRestore`.
    public static func resolve(_ shelf: PinnedShelf, policy: BookmarkPolicy) -> RestoredShelf {
        RestoredShelf(resolving: shelf.items, policy: policy, mounts: false, refreshesStale: true)
    }

    /// Records what showing a shelf found: its unavailable items, kept pinned, and fresh bookmarks for stale ones.
    public func didRestore(_ shelf: PinnedShelf, _ restored: RestoredShelf) {
        away[shelf.id] = (restored.unavailableItems, shelf.items)
        refreshed[shelf.id] = Dictionary(
            restored.refreshedItems.compactMap { item in item.id.map { ($0, item) } },
            uniquingKeysWith: { first, _ in first })
    }

    /// The bookmark policy, for `resolve`.
    public var bookmarkPolicy: BookmarkPolicy { policy }

    /// Saved items of shelves unpinned this session, so pinning one again keeps its bookmarks.
    private var unpinned: [UUID: [ArchivedShelf.Item]] = [:]

    /// Items of each shown shelf that were out of reach when it showed, and the shelf's items then, for their order.
    private var away: [UUID: (items: [ArchivedShelf.Item], order: [ArchivedShelf.Item])] = [:]
    /// Fresh bookmarks for stale ones, made when each shelf showed, by item; saving the shelf writes them.
    private var refreshed: [UUID: [UUID: ArchivedShelf.Item]] = [:]

    private func write(_ shelves: [PinnedShelf]) throws {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let envelope = Envelope(version: Envelope.currentVersion, shelves: shelves)
        try Self.encoder.encode(envelope).write(to: fileURL, options: .atomic)
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()

    private static let decoder = JSONDecoder()
}
