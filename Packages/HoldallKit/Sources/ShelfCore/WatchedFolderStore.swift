import Foundation

/// A folder Holdall watches (ADR 0020).
public struct WatchedFolder: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    /// A security-scoped bookmark to the folder the user chose, which is all the access Holdall has to it.
    public var bookmark: Data
    /// The folder's name when it was chosen, for Settings and the shelf.
    public var name: String
    public var rules: WatchRules
    public var isPaused: Bool
    /// The pinned shelf its files go to; `nil` until the first one arrives, or after that shelf was unpinned.
    public var shelfID: UUID?

    public init(
        id: UUID = UUID(), bookmark: Data, name: String, rules: WatchRules, isPaused: Bool = false,
        shelfID: UUID? = nil
    ) {
        self.id = id
        self.bookmark = bookmark
        self.name = name
        self.rules = rules
        self.isPaused = isPaused
        self.shelfID = shelfID
    }
}

/// Persists the watched folders in a small versioned JSON file, in the order they were added. Every change is written
/// first and made only once written.
public final class WatchedFolderStore {
    private struct Contents: Codable {
        var version = 1
        var folders: [WatchedFolder]
    }

    public struct TooMany: Error {}

    /// The most folders that can be watched at once. Each holds a file handle and is listed whenever it changes.
    public static let limit = 10

    private let file: VersionedFile<Contents>
    public private(set) var folders: [WatchedFolder] = []

    public init(fileURL: URL) {
        file = VersionedFile(url: fileURL)
    }

    /// The store under Application Support.
    public static func applicationDefault() throws -> WatchedFolderStore {
        WatchedFolderStore(fileURL: try .inApplicationSupport("WatchedFolders.json"))
    }

    public func load() throws {
        folders = try file.load()?.folders ?? []
    }

    public func folder(id: UUID) -> WatchedFolder? {
        folders.first { $0.id == id }
    }

    public func add(_ folder: WatchedFolder) throws {
        guard folders.count < Self.limit else { throw TooMany() }
        try write(folders + [folder])
    }

    /// Saves a watched folder as it is now. One that was removed meanwhile stays removed.
    public func update(_ folder: WatchedFolder) throws {
        guard let index = folders.firstIndex(where: { $0.id == folder.id }), folders[index] != folder else { return }
        var changed = folders
        changed[index] = folder
        try write(changed)
    }

    public func remove(id: UUID) throws {
        guard folders.contains(where: { $0.id == id }) else { return }
        try write(folders.filter { $0.id != id })
    }

    private func write(_ changed: [WatchedFolder]) throws {
        try file.save(Contents(folders: changed))
        folders = changed
    }
}
