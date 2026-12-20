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
        /// Where the file was moved, when no bookmark could be made there and `bookmark` is still the one for its
        /// old place; absent otherwise. A file found at the old place may then be another (`isAmbiguous`).
        public var movedTo: String?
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
    /// run it off the main thread (`BookmarkMaker`), while the items' files are within reach.
    public static func bookmarks(for items: [ShelfItem], policy: BookmarkPolicy) -> [UUID: ItemBookmark] {
        var made: [UUID: ItemBookmark] = [:]
        for item in items {
            made[item.id] = bookmarking(item, policy: policy).map {
                ItemBookmark(url: item.url, saved: $0, revision: item.locationRevision)
            }
        }
        return made
    }

    /// Join a late delivery to either store in arrival order. When supplied, prepared bookmarks are the
    /// only source: a file can be unreachable by the time the app is ready to save the result.
    static func additions(
        _ items: [ShelfItem], to existing: [Self], prepared: [UUID: ItemBookmark]?, policy: BookmarkPolicy
    ) -> (saved: [Self], unsaved: [ShelfItem]) {
        var seen = Set(existing.compactMap(\.id))
        let fresh = items.filter { seen.insert($0.id).inserted }
        let made = prepared.map { ItemBookmark.current($0, for: fresh) } ?? bookmarks(for: fresh, policy: policy)
        return (fresh.compactMap { made[$0.id]?.saved }, fresh.filter { made[$0.id] == nil })
    }

    /// A move to another folder can be a copy and delete: the item keeps its identity, not the old file's bookmark or
    /// ownership, even when the shelf closes before the destination's bookmark is ready. When none can be made there
    /// (its drive went away), the old bookmark stands in: an item out of reach shows as such, one left out is gone.
    static func saving(
        _ item: ShelfItem, known: [UUID: ItemBookmark], policy: BookmarkPolicy?, previous: Self? = nil
    ) -> Self? {
        let ahead = known[item.id]
        if let ahead, ahead.isCurrent(for: item) { return ahead.saved }
        // No policy on the UI path: even asking Finder for the name can wait indefinitely.
        if let policy {
            // A pinned file can be reachable only through its saved bookmark. Keep it for a rename in place.
            if item.locationRevision == 0, let previous, previous.movedTo == nil,
                previous.origin == item.origin, previous.isRecorded(besides: item)
            {
                return previous.standing(for: item)
            }
            if let new = bookmarking(item, policy: policy) { return new }
        }
        // During back-to-back moves the live shelf may already have a more recent bookmark than the pin.
        let fallback = item.locationRevision > 0 ? (ahead?.saved ?? previous) : (previous ?? ahead?.saved)
        guard let fallback else { return nil }
        return Self(
            bookmark: fallback.bookmark, origin: item.origin, displayName: ShelfItem.displayName(of: item.url),
            id: item.id, movedTo: item.url.path)
    }

    /// Whether the bookmark was made in the folder `item` is in now, as far as it says.
    private func isRecorded(besides item: ShelfItem) -> Bool {
        guard let recordedURL else { return true }
        return Duplicates.comparablePath(of: recordedURL.deletingLastPathComponent())
            == Duplicates.comparablePath(of: item.url.deletingLastPathComponent())
    }

    /// A fallback bookmark can resolve to an unrelated replacement at the old path. A stale result there
    /// is ambiguous, even if both files have the same creation date. A file put back in Finder can still
    /// match the original bookmark on a volume that supports persistent file IDs.
    fileprivate func isAmbiguous(at url: URL, stale: Bool) -> Bool {
        guard let movedTo else { return false }
        let path = Duplicates.comparablePath(of: url)
        if path == Duplicates.comparablePath(of: URL(fileURLWithPath: movedTo, isDirectory: false)) { return false }
        guard let recordedURL else { return true }
        guard path == Duplicates.comparablePath(of: recordedURL) else { return false }
        if stale { return true }
        let volume = try? url.resourceValues(forKeys: [.volumeSupportsPersistentIDsKey])
        return volume?.volumeSupportsPersistentIDs != true
    }

    func standing(for item: ShelfItem) -> Self {
        Self(bookmark: bookmark, origin: item.origin, displayName: ShelfItem.readDisplayName(of: item.url), id: item.id)
    }

    private var recordedURL: URL? {
        URL.resourceValues(forKeys: [.pathKey], fromBookmarkData: bookmark)?.path.map {
            URL(fileURLWithPath: $0, isDirectory: false)
        }
    }

    /// Safe to use when reconciling unavailable pins: never resolve a bookmark on the main thread.
    var recordedLocation: URL? {
        movedTo.map { URL(fileURLWithPath: $0, isDirectory: false) } ?? recordedURL
    }

    /// Where the item's file was when it was saved, read from the path recorded in its bookmark: no disk
    /// access, and it survives the file. Only a bookmark without a recorded path is resolved, which does touch
    /// the disk; one that doesn't resolve gives `nil`.
    func referencedFile(policy: BookmarkPolicy) -> URL? {
        if let recordedLocation { return recordedLocation }
        var isStale = false
        return try? URL(
            resolvingBookmarkData: bookmark, options: policy.resolutionOptions.union(.withoutMounting),
            relativeTo: nil, bookmarkDataIsStale: &isStale)
    }
}

/// A shelf item's bookmark and name, made ahead of the shelf being saved (`ArchivedShelf.Item.bookmarks`).
public struct ItemBookmark: Equatable, Sendable {
    /// Closing would lose an item that has no usable bookmark.
    public struct NotPrepared: Error {
        /// The items that can't be saved.
        public let items: Set<UUID>
    }

    /// Where the item's file was when this was made. A save takes the name from here only while the item is still
    /// there: one renamed since has its name read again.
    public let url: URL
    public let saved: ArchivedShelf.Item
    /// A stale bookmark from disk can stand in, but never counts as freshly made.
    var revision: Int? = 0

    public func isCurrent(for item: ShelfItem) -> Bool {
        revision == item.locationRevision && url == item.url && saved.origin == item.origin
    }

    /// Those of `made` whose item is among `items` and still where it was bookmarked. Bookmarks are made off the main
    /// thread and arrive later: by then an item may have been removed, or renamed, and its bookmark is not for what
    /// the shelf holds now.
    public static func current(_ made: [UUID: ItemBookmark], for items: [ShelfItem]) -> [UUID: ItemBookmark] {
        var current: [UUID: ItemBookmark] = [:]
        for item in items {
            if let bookmark = made[item.id], bookmark.isCurrent(for: item) { current[item.id] = bookmark }
        }
        return current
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
    /// Whether it holds nothing but moved files whose new place couldn't be bookmarked, none of them found: there is
    /// nothing to open, yet it stays in Recent (`RecentShelfArchive.didRestore`).
    public var isOutOfReach: Bool { items.isEmpty && unavailableItems.allSatisfy { $0.movedTo != nil } }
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
            guard !archived.isAmbiguous(at: url, stale: isStale), FileManager.default.fileExists(atPath: url.path)
            else {
                unavailable.append(archived)
                continue
            }
            let item = ShelfItem(id: archived.id ?? UUID(), reading: url, origin: archived.origin)
            items.append(item)
            if let token { tokens.append(token) }
            // Within reach now, through the token: the moment to replace a stale bookmark, or one standing in.
            let isOutdated = isStale || archived.movedTo != nil
            if refreshesStale, isOutdated, let fresh = ArchivedShelf.Item.bookmarking(item, policy: policy) {
                refreshed.append(fresh)
                bookmarks[item.id] = ItemBookmark(url: url, saved: fresh)
            } else {
                bookmarks[item.id] = ItemBookmark(
                    url: url, saved: archived.standing(for: item), revision: isOutdated ? nil : item.locationRevision)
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
    /// - Parameter known: Current bookmarks save a round trip to the system. An older bookmark is a
    ///   fallback only if the item's current location can't be bookmarked.
    /// - Parameter preparedOnly: Never consult the items' volumes. Throw before writing if an item has no bookmark.
    /// - Returns: The archived shelf, or `nil` if none of its items could be saved.
    @discardableResult
    public func archive(
        id: UUID = UUID(), items: [ShelfItem], label: ShelfLabel = ShelfLabel(), closedAt: Date = Date(),
        known: [UUID: ItemBookmark] = [:], preparedOnly: Bool = false
    ) throws -> ArchivedShelf? {
        var saved: [ArchivedShelf.Item] = []
        var unsaved: Set<UUID> = []
        for item in items {
            if let archived = ArchivedShelf.Item.saving(item, known: known, policy: preparedOnly ? nil : policy) {
                saved.append(archived)
            } else {
                unsaved.insert(item.id)
            }
        }
        if preparedOnly, !unsaved.isEmpty { throw ItemBookmark.NotPrepared(items: unsaved) }
        return try archive(id: id, saved: saved, label: label, closedAt: closedAt)
    }

    @discardableResult
    private func archive(id: UUID, saved: [ArchivedShelf.Item], label: ShelfLabel, closedAt: Date) throws
        -> ArchivedShelf?
    {
        guard !saved.isEmpty else { return nil }
        let shelf = Self.entry(id: id, saved: saved, label: label, closedAt: closedAt)
        try prepend([shelf])
        return shelf
    }

    private static func entry(id: UUID, saved: [ArchivedShelf.Item], label: ShelfLabel, closedAt: Date) -> ArchivedShelf
    {
        // ISO 8601 stores whole seconds; truncate now so in-memory and reloaded values match.
        let storedDate = Date(timeIntervalSince1970: closedAt.timeIntervalSince1970.rounded(.down))
        return ArchivedShelf(id: id, closedAt: storedDate, items: saved, label: label.isEmpty ? nil : label)
    }

    private func prepend(_ entries: [ArchivedShelf]) throws {
        guard !entries.isEmpty else { return }
        let ids = Set(entries.map(\.id))
        let next = entries + shelves.filter { !ids.contains($0.id) }
        try save(Array(next.prefix(capacity)))
    }

    /// One atomic write, newest shelf first. Cancel must not leave a still-open shelf in Recent.
    /// Only explicit permission to quit without unsaved items allows dropping a missing bookmark.
    public func archiveOnQuit(
        _ closing: [(id: UUID, label: ShelfLabel, items: [ShelfItem], known: [UUID: ItemBookmark])],
        skippingUnprepared: Bool = false
    ) throws {
        let now = Date()
        let entries = try closing.reversed().compactMap { shelf -> ArchivedShelf? in
            let saved = shelf.items.compactMap { ArchivedShelf.Item.saving($0, known: shelf.known, policy: nil) }
            if !skippingUnprepared, saved.count != shelf.items.count {
                throw ItemBookmark.NotPrepared(items: Set(shelf.items.map(\.id)).subtracting(saved.compactMap(\.id)))
            }
            guard !saved.isEmpty else { return nil }
            return Self.entry(id: shelf.id, saved: saved, label: shelf.label, closedAt: now)
        }
        try prepend(entries)
    }

    /// Adds items that arrived after their shelf closed (a link preview, a file promise) to it, where it is in the
    /// archive. A shelf that closed empty wasn't kept: its late items archive it, as the newest, with `label`.
    /// - Returns: The items not saved (they couldn't be bookmarked).
    public func add(
        _ items: [ShelfItem], toShelf id: UUID, label: ShelfLabel = ShelfLabel(), closedAt: Date = Date(),
        prepared: [UUID: ItemBookmark]? = nil
    ) throws -> [ShelfItem] {
        let index = shelves.firstIndex { $0.id == id }
        let (added, unsaved) = ArchivedShelf.Item.additions(
            items, to: index.map { shelves[$0].items } ?? [], prepared: prepared, policy: policy)
        guard !added.isEmpty else { return unsaved }
        guard let index else {
            try archive(id: id, saved: added, label: label, closedAt: closedAt)
            return unsaved
        }
        let shelf = shelves[index]
        var next = shelves
        next[index] = ArchivedShelf(
            id: shelf.id, closedAt: shelf.closedAt, items: shelf.items + added, label: shelf.label)
        try save(next)
        return unsaved
    }

    /// The shelf "Reopen Last Shelf" and links open: the newest but `passed`, which can't open or are opening already.
    public func newest(besides passed: Set<UUID>) -> ArchivedShelf? {
        shelves.first { !passed.contains($0.id) }
    }

    /// A failed move fallback isn't a deletion. Keep it in Recent without duplicating any items now open.
    public func didRestore(_ shelf: ArchivedShelf, _ restored: RestoredShelf) throws {
        let waiting = restored.unavailableItems.filter { $0.movedTo != nil }
        guard let index = shelves.firstIndex(of: shelf), !restored.isOutOfReach else { return }
        if waiting.isEmpty { return try remove(id: shelf.id) }
        var next = shelves
        // The open shelf keeps its ID for late arrivals and its next close.
        next[index] = ArchivedShelf(
            id: restored.items.isEmpty ? shelf.id : UUID(), closedAt: shelf.closedAt, items: waiting, label: shelf.label
        )
        try save(next)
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
