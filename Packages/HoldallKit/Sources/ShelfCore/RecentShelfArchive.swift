import Foundation

/// A closed shelf, saved so it can be reopened later.
public struct ArchivedShelf: Codable, Identifiable, Equatable, Sendable {
    public struct Item: Codable, Equatable, Sendable {
        public let bookmark: Data
        public let origin: ShelfItem.Origin
        public let displayName: String
    }

    public let id: UUID
    public let closedAt: Date
    public let items: [Item]
}

/// A shelf brought back from the archive.
public struct RestoredShelf {
    public let items: [ShelfItem]
    /// Access tokens that must stay alive while the items are on screen.
    public let accessTokens: [SecurityScopedAccess]
    /// Items whose files were moved out of reach or deleted since the shelf was closed.
    public let unavailableCount: Int
}

/// Persists recently closed shelves as bookmarks in a small versioned JSON file.
///
/// Newest shelves come first. The archive keeps at most `capacity` shelves and drops the oldest.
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
    /// - Returns: The archived shelf, or `nil` if none of its items could be saved.
    @discardableResult
    public func archive(id: UUID = UUID(), items: [ShelfItem], closedAt: Date = Date()) throws -> ArchivedShelf? {
        let archivedItems = items.compactMap { item -> ArchivedShelf.Item? in
            guard
                let bookmark = try? item.url.bookmarkData(
                    options: policy.creationOptions, includingResourceValuesForKeys: nil, relativeTo: nil
                )
            else { return nil }
            return ArchivedShelf.Item(bookmark: bookmark, origin: item.origin, displayName: item.displayName)
        }
        guard !archivedItems.isEmpty else { return nil }

        // ISO 8601 stores whole seconds; truncate now so in-memory and reloaded values match.
        let storedDate = Date(timeIntervalSince1970: closedAt.timeIntervalSince1970.rounded(.down))
        let shelf = ArchivedShelf(id: id, closedAt: storedDate, items: archivedItems)
        shelves.removeAll { $0.id == id }
        shelves.insert(shelf, at: 0)
        if shelves.count > capacity {
            shelves.removeLast(shelves.count - capacity)
        }
        try save()
        return shelf
    }

    public func remove(id: UUID) throws {
        shelves.removeAll { $0.id == id }
        try save()
    }

    public func removeAll() throws {
        shelves.removeAll()
        try save()
    }

    /// The files archived shelves refer to, so cleanup keeps those in Holdall's storage while they can be
    /// restored. Every item counts, whatever its origin: a Holdall item dragged onto another shelf arrives there
    /// as a plain file, yet lives in storage. Each is where it was when its shelf closed, read from the path
    /// recorded in its bookmark: no disk access, and it survives the file. A recorded path that no longer spells
    /// storage (the home folder was renamed) still protects its item: cleanup matches item directories by their
    /// unique names, wherever they appear in a path. Only a bookmark without a recorded path is resolved, which
    /// does touch the disk.
    public var referencedFiles: [URL] {
        shelves.flatMap(\.items).compactMap { item in
            if let path = URL.resourceValues(forKeys: [.pathKey], fromBookmarkData: item.bookmark)?.path {
                return URL(fileURLWithPath: path)
            }
            // No recorded path: resolve instead. One that doesn't resolve is left out: `restore` can't bring its
            // file back either, so no restorable shelf depends on it, and holding cleanup back for it would let
            // storage grow until the shelf leaves the archive.
            var isStale = false
            return try? URL(
                resolvingBookmarkData: item.bookmark, options: policy.resolutionOptions.union(.withoutMounting),
                relativeTo: nil, bookmarkDataIsStale: &isStale)
        }
    }

    /// Resolves an archived shelf's bookmarks back into live items.
    public func restore(_ shelf: ArchivedShelf) -> RestoredShelf {
        var items: [ShelfItem] = []
        var tokens: [SecurityScopedAccess] = []
        var unavailable = 0

        for archived in shelf.items {
            var isStale = false
            guard
                let url = try? URL(
                    resolvingBookmarkData: archived.bookmark,
                    options: policy.resolutionOptions,
                    relativeTo: nil,
                    bookmarkDataIsStale: &isStale
                )
            else {
                unavailable += 1
                continue
            }
            let token = policy.startsSecurityScope ? SecurityScopedAccess(url: url) : nil
            guard FileManager.default.fileExists(atPath: url.path) else {
                unavailable += 1
                continue
            }
            items.append(ShelfItem(url: url, origin: archived.origin))
            if let token { tokens.append(token) }
        }

        return RestoredShelf(items: items, accessTokens: tokens, unavailableCount: unavailable)
    }

    private func save() throws {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        let envelope = Envelope(version: Envelope.currentVersion, shelves: shelves)
        try Self.encoder.encode(envelope).write(to: fileURL, options: .atomic)
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}
