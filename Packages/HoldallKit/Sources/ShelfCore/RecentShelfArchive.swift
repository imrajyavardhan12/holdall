import Foundation

/// A closed shelf, saved so it can be reopened later.
public struct ArchivedShelf: Codable, Identifiable, Equatable, Sendable {
    /// A shelf item saved as a bookmark to its file.
    public struct Item: Codable, Equatable, Sendable {
        public let bookmark: Data
        public let origin: ShelfItem.Origin
        public let displayName: String
        /// The shelf item's identity, kept so the same item is known again when it is saved after being shown;
        /// absent in files saved before items had one.
        public let id: UUID?
    }

    public let id: UUID
    public let closedAt: Date
    public let items: [Item]
    /// Its name and color; absent when it had neither (and in files saved before shelves had labels).
    public let label: ShelfLabel?
}

extension ArchivedShelf.Item {
    /// `item` saved as a bookmark, or `nil` when its file can't be bookmarked any more.
    static func bookmarking(_ item: ShelfItem, policy: BookmarkPolicy) -> Self? {
        guard let bookmark = policy.bookmark(for: item.url) else { return nil }
        return Self(
            bookmark: bookmark, origin: item.origin, displayName: ShelfItem.readDisplayName(of: item.url), id: item.id)
    }

    /// Bookmarks for `items`, by item, leaving out those that can't be bookmarked: made ahead, while a shelf is open,
    /// so that closing or pinning it doesn't have to (`RecentShelfArchive.archive`, `PinnedShelfStore.save`). Making
    /// one is a round trip to the system, as reading a file's name is, and both block on a drive that doesn't answer:
    /// run it off the main thread (`BlockingIO`), while the items' files are within reach.
    public static func bookmarks(for items: [ShelfItem], policy: BookmarkPolicy) -> [UUID: ItemBookmark] {
        var made: [UUID: ItemBookmark] = [:]
        for item in items {
            made[item.id] = bookmarking(item, policy: policy).map { ItemBookmark(url: item.url, saved: $0) }
        }
        return made
    }

    /// A move to another folder can be a copy and delete. Keep the item's identity, not the old file's
    /// bookmark or ownership. Closing before the destination bookmark is ready must work too.
    static func saving(
        _ item: ShelfItem, known: [UUID: ItemBookmark], policy: BookmarkPolicy, previous: Self? = nil
    ) -> Self? {
        if let ahead = known[item.id], ahead.url == item.url { return ahead.saved }
        // A pinned file can be reachable only through its saved bookmark. Keep it for a rename in place.
        guard let previous, previous.origin == item.origin else { return bookmarking(item, policy: policy) }
        if let recorded = previous.recordedURL,
            Duplicates.comparablePath(of: recorded.deletingLastPathComponent())
                != Duplicates.comparablePath(of: item.url.deletingLastPathComponent())
        {
            return bookmarking(item, policy: policy)
        }
        return previous.standing(for: item)
    }

    func standing(for item: ShelfItem) -> Self {
        Self(bookmark: bookmark, origin: item.origin, displayName: ShelfItem.readDisplayName(of: item.url), id: item.id)
    }

    private var recordedURL: URL? {
        URL.resourceValues(forKeys: [.pathKey], fromBookmarkData: bookmark)?.path.map {
            URL(fileURLWithPath: $0, isDirectory: false)
        }
    }

    /// Where the item's file was when it was saved, read from the path recorded in its bookmark: no disk
    /// access, and it survives the file. Only a bookmark without a recorded path is resolved, which does touch
    /// the disk; one that doesn't resolve gives `nil`.
    func referencedFile(policy: BookmarkPolicy) -> URL? {
        if let recordedURL { return recordedURL }
        var isStale = false
        return try? URL(
            resolvingBookmarkData: bookmark, options: policy.resolutionOptions.union(.withoutMounting),
            relativeTo: nil, bookmarkDataIsStale: &isStale)
    }
}

/// A shelf item's bookmark and name, made ahead of the shelf being saved (`ArchivedShelf.Item.bookmarks`).
public struct ItemBookmark: Equatable, Sendable {
    /// Where the item's file was when this was made. A save takes the name from here only while the item is still
    /// there: one renamed since has its name read again.
    public let url: URL
    public let saved: ArchivedShelf.Item

    /// Those of `made` whose item is among `items` and still where it was bookmarked. Bookmarks are made off the main
    /// thread and arrive later: by then an item may have been removed, or renamed, and its bookmark is not for what
    /// the shelf holds now.
    public static func current(_ made: [UUID: ItemBookmark], for items: [ShelfItem]) -> [UUID: ItemBookmark] {
        let places = Dictionary(items.map { ($0.id, $0.url) }, uniquingKeysWith: { first, _ in first })
        return made.filter { places[$0.key] == $0.value.url }
    }
}

/// A shelf brought back from the archive or the pinned shelves.
public struct RestoredShelf: Sendable {
    public let items: [ShelfItem]
    /// Access tokens that must stay alive while the items are on screen.
    public let accessTokens: [SecurityScopedAccess]
    /// Saved items whose files are out of reach (deleted, on a drive that isn't mounted, or refused).
    public let unavailableItems: [ArchivedShelf.Item]
    public var unavailableCount: Int { unavailableItems.count }
    /// Whether every saved item is within reach, so reopening loses nothing.
    public var isComplete: Bool { unavailableItems.isEmpty && !items.isEmpty }
    /// Fresh bookmarks for items whose bookmark resolved but is stale (the file moved): saving them keeps the item
    /// findable.
    public let refreshedItems: [ArchivedShelf.Item]
    /// Warm bookmarks for resolved items, ready to seed `ShelfController.bookmarksMadeAhead` so reopening or showing a
    /// large shelf never re-bookmarks every file or reads display names on the main thread.
    public let bookmarks: [UUID: ItemBookmark]

    /// Resolves saved items' bookmarks back into live items.
    /// - Parameters:
    ///   - mounts: Whether a drive that isn't mounted is mounted for an item. That can wait on the network; without
    ///     it the item is out of reach for now.
    ///   - refreshesStale: Whether stale bookmarks get fresh ones (`refreshedItems`), for saved items that are kept.
    init(resolving saved: [ArchivedShelf.Item], policy: BookmarkPolicy, mounts: Bool, refreshesStale: Bool) {
        var items: [ShelfItem] = []
        var tokens: [SecurityScopedAccess] = []
        var unavailable: [ArchivedShelf.Item] = []
        var refreshed: [ArchivedShelf.Item] = []
        var bookmarks: [UUID: ItemBookmark] = [:]
        bookmarks.reserveCapacity(saved.count)

        for archived in saved {
            var isStale = false
            guard
                let url = try? URL(
                    resolvingBookmarkData: archived.bookmark,
                    options: mounts ? policy.resolutionOptions : policy.resolutionOptions.union(.withoutMounting),
                    relativeTo: nil,
                    bookmarkDataIsStale: &isStale
                )
            else {
                unavailable.append(archived)
                continue
            }
            let token = policy.startsSecurityScope ? SecurityScopedAccess(url: url) : nil
            guard FileManager.default.fileExists(atPath: url.path) else {
                unavailable.append(archived)
                continue
            }
            let item = ShelfItem(id: archived.id ?? UUID(), reading: url, origin: archived.origin)
            items.append(item)
            if let token { tokens.append(token) }
            // Within reach now, through the token: the moment to replace a stale bookmark.
            if refreshesStale, isStale, let fresh = ArchivedShelf.Item.bookmarking(item, policy: policy) {
                refreshed.append(fresh)
                bookmarks[item.id] = ItemBookmark(url: url, saved: fresh)
            } else if !isStale {
                bookmarks[item.id] = ItemBookmark(url: url, saved: archived.standing(for: item))
            }
        }

        self.items = items
        accessTokens = tokens
        unavailableItems = unavailable
        refreshedItems = refreshed
        self.bookmarks = bookmarks
    }
}

/// Persists recently closed shelves as bookmarks in a small versioned JSON file.
///
/// Newest shelves come first. The archive keeps at most `capacity` shelves and drops the oldest. Every change is saved
/// before it shows in memory, so a failed save changes nothing: cleanup trusts `referencedFiles`, and a shelf still
/// on disk must keep its files.
public final class RecentShelfArchive {
    private struct Envelope: Codable {
        static let currentVersion = 1
        var version: Int
        var shelves: [ArchivedShelf]
    }

    public enum ArchiveError: Error {
        case unsupportedVersion(Int)
    }

    public let fileURL: URL
    public let capacity: Int
    private let policy: BookmarkPolicy
    public private(set) var shelves: [ArchivedShelf] = []

    public init(fileURL: URL, capacity: Int = 20, policy: BookmarkPolicy) {
        precondition(capacity > 0)
        self.fileURL = fileURL
        self.capacity = capacity
        self.policy = policy
    }

    /// Archive under Application Support, using security-scoped bookmarks.
    public static func applicationDefault(fileManager: FileManager = .default) throws -> RecentShelfArchive {
        let support = try fileManager.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )
        return RecentShelfArchive(
            fileURL: support.appendingPathComponent("RecentShelves.json"), policy: .securityScoped
        )
    }

    /// Loads the archive from disk. A missing file is an empty archive.
    public func load() throws {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            shelves = []
            return
        }
        let envelope = try Self.decoder.decode(Envelope.self, from: Data(contentsOf: fileURL))
        guard envelope.version == Envelope.currentVersion else {
            throw ArchiveError.unsupportedVersion(envelope.version)
        }
        shelves = envelope.shelves
    }

    /// Saves a closing shelf. Items that can no longer be bookmarked are skipped.
    ///
    /// - Parameter known: Bookmarks made ahead for its items (`ArchivedShelf.Item.bookmarks`), used as they are: a
    ///   bookmark follows its file through a rename or a move, as a pinned shelf's saved ones do. Only items without
    ///   one are bookmarked here, which takes a round trip to the system each.
    /// - Returns: The archived shelf, or `nil` if none of its items could be saved.
    @discardableResult
    public func archive(
        id: UUID = UUID(), items: [ShelfItem], label: ShelfLabel = ShelfLabel(), closedAt: Date = Date(),
        known: [UUID: ItemBookmark] = [:]
    ) throws -> ArchivedShelf? {
        let archivedItems = items.compactMap { ArchivedShelf.Item.saving($0, known: known, policy: policy) }
        guard !archivedItems.isEmpty else { return nil }

        // ISO 8601 stores whole seconds; truncate now so in-memory and reloaded values match.
        let storedDate = Date(timeIntervalSince1970: closedAt.timeIntervalSince1970.rounded(.down))
        let shelf = ArchivedShelf(
            id: id, closedAt: storedDate, items: archivedItems, label: label.isEmpty ? nil : label)
        var next = shelves.filter { $0.id != id }
        next.insert(shelf, at: 0)
        try save(Array(next.prefix(capacity)))
        return shelf
    }

    /// Adds items that arrived after their shelf closed (a link preview, a file promise) to it, where it is in the
    /// archive. A shelf that closed empty wasn't kept: its late items archive it, as the newest, with `label`.
    /// - Returns: The items not saved (they couldn't be bookmarked).
    public func add(
        _ items: [ShelfItem], toShelf id: UUID, label: ShelfLabel = ShelfLabel(), closedAt: Date = Date()
    ) throws -> [ShelfItem] {
        guard let index = shelves.firstIndex(where: { $0.id == id }) else {
            let archived = try archive(id: id, items: items, label: label, closedAt: closedAt)
            let saved = Set(archived?.items.compactMap(\.id) ?? [])
            return items.filter { !saved.contains($0.id) }
        }
        let shelf = shelves[index]
        var added: [ArchivedShelf.Item] = []
        var unsaved: [ShelfItem] = []
        for item in items where !shelf.items.contains(where: { $0.id == item.id }) {
            if let new = ArchivedShelf.Item.bookmarking(item, policy: policy) {
                added.append(new)
            } else {
                unsaved.append(item)
            }
        }
        guard !added.isEmpty else { return unsaved }
        var next = shelves
        next[index] = ArchivedShelf(
            id: shelf.id, closedAt: shelf.closedAt, items: shelf.items + added, label: shelf.label)
        try save(next)
        return unsaved
    }

    public func remove(id: UUID) throws {
        try save(shelves.filter { $0.id != id })
    }

    public func removeAll() throws {
        try save([])
    }

    /// The files archived shelves refer to, so cleanup keeps those in Holdall's storage while they can be
    /// restored. Every item counts, whatever its origin: a Holdall item dragged onto another shelf arrives there
    /// as a plain file, yet lives in storage. Each is where it was when its shelf closed
    /// (`ArchivedShelf.Item.referencedFile`). A recorded path that no longer spells storage (the home folder was
    /// renamed) still protects its item: cleanup matches item directories by their unique names, wherever they
    /// appear in a path. An item that can't be located is left out: `restore` can't bring its file back either, so
    /// no restorable shelf depends on it, and holding cleanup back for it would let storage grow until the shelf
    /// leaves the archive.
    public var referencedFiles: [URL] {
        Self.referencedFiles(of: shelves, policy: policy)
    }

    /// `referencedFiles` for shelves read earlier, so that cleanup works them out off the main thread: with a full
    /// archive of large shelves that is thousands of bookmarks to read.
    public static func referencedFiles(of shelves: [ArchivedShelf], policy: BookmarkPolicy) -> [URL] {
        shelves.flatMap(\.items).compactMap { $0.referencedFile(policy: policy) }
    }

    /// Resolves an archived shelf's bookmarks back into live items, leaving the archive as it is. Resolving can block
    /// on a drive that doesn't answer, so run it off the main thread (`BlockingIO`).
    /// - Parameter mounts: Whether a drive that isn't mounted is mounted for an item: yes when the user reopens the
    ///   shelf (⌃⌥⌘R, the menu), rather than its items lost; never for a link (ADR 0016).
    public static func resolve(_ shelf: ArchivedShelf, policy: BookmarkPolicy, mounts: Bool) -> RestoredShelf {
        // The shelf leaves the archive as it opens: its bookmarks aren't kept, so there's nothing to refresh.
        RestoredShelf(resolving: shelf.items, policy: policy, mounts: mounts, refreshesStale: false)
    }

    /// The bookmark policy, for `resolve`.
    public var bookmarkPolicy: BookmarkPolicy { policy }

    /// Writes `next`, then makes it the archive's shelves.
    private func save(_ next: [ArchivedShelf]) throws {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        let envelope = Envelope(version: Envelope.currentVersion, shelves: next)
        try Self.encoder.encode(envelope).write(to: fileURL, options: .atomic)
        shelves = next
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}
