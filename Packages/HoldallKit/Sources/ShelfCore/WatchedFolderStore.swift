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
    private struct Envelope: Codable {
        static let currentVersion = 1
        var version: Int
        var folders: [WatchedFolder]
    }

    public enum StoreError: Error, Equatable {
        case unsupportedVersion(Int)
        case tooMany
    }

    /// The most folders that can be watched at once. Each holds a file handle and is listed whenever it changes.
    public static let limit = 10

    public let fileURL: URL
    public private(set) var folders: [WatchedFolder] = []

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    /// The store under Application Support.
    public static func applicationDefault(fileManager: FileManager = .default) throws -> WatchedFolderStore {
        let support = try fileManager.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return WatchedFolderStore(fileURL: support.appendingPathComponent("WatchedFolders.json"))
    }

    /// Loads the store. A missing file is an empty store. A file from a later version throws, and must then be left
    /// alone: saving over it would lose what it holds.
    public func load() throws {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            folders = []
            return
        }
        let envelope = try JSONDecoder().decode(Envelope.self, from: Data(contentsOf: fileURL))
        guard envelope.version == Envelope.currentVersion else {
            throw StoreError.unsupportedVersion(envelope.version)
        }
        folders = envelope.folders
    }

    public func folder(id: UUID) -> WatchedFolder? {
        folders.first { $0.id == id }
    }

    public func add(_ folder: WatchedFolder) throws {
        guard folders.count < Self.limit else { throw StoreError.tooMany }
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
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(Envelope(version: Envelope.currentVersion, folders: changed))
            .write(to: fileURL, options: .atomic)
        folders = changed
    }
}
