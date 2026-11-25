import Foundation

/// A folder the user chose to copy or move items to, offered by name after that (ADR 0021).
public struct SavedFolder: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    /// A security-scoped bookmark to the folder, which is all the access Holdall has to it.
    public var bookmark: Data
    /// The folder's name when it was chosen.
    public var name: String
    /// Where it was when chosen, to recognize it when it's chosen again.
    public var path: String
    public var lastUsed: Date

    public init(id: UUID = UUID(), bookmark: Data, name: String, path: String, lastUsed: Date) {
        self.id = id
        self.bookmark = bookmark
        self.name = name
        self.path = path
        self.lastUsed = lastUsed
    }
}

/// Persists the saved folders in a small versioned JSON file, most recently used first. Every change is written first
/// and made only once written.
public final class SavedFolderStore {
    private struct Envelope: Codable {
        static let currentVersion = 1
        var version: Int
        var folders: [SavedFolder]
    }

    public enum StoreError: Error, Equatable {
        case unsupportedVersion(Int)
    }

    /// The most folders remembered; choosing another forgets the one used longest ago.
    public static let limit = 10

    public let fileURL: URL
    /// Most recently used first.
    public private(set) var folders: [SavedFolder] = []

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    /// The store under Application Support.
    public static func applicationDefault(fileManager: FileManager = .default) throws -> SavedFolderStore {
        let support = try fileManager.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return SavedFolderStore(fileURL: support.appendingPathComponent("SavedFolders.json"))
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
        folders = Self.ordered(envelope.folders)
    }

    public func folder(id: UUID) -> SavedFolder? {
        folders.first { $0.id == id }
    }

    /// Remembers a folder just chosen and returns it as saved. One at the same path already is renewed instead, keeping
    /// its id; past the limit, the one used longest ago is forgotten.
    @discardableResult
    public func remember(bookmark: Data, name: String, path: String, at time: Date) throws -> SavedFolder {
        var changed = folders
        let saved: SavedFolder
        if let index = changed.firstIndex(where: { $0.path == path }) {
            changed[index].bookmark = bookmark
            changed[index].name = name
            changed[index].lastUsed = time
            saved = changed[index]
        } else {
            saved = SavedFolder(bookmark: bookmark, name: name, path: path, lastUsed: time)
            changed.append(saved)
        }
        try write(Array(Self.ordered(changed).prefix(Self.limit)))
        return saved
    }

    /// Notes that a saved folder was used, moving it to the front, and keeps a bookmark made again when it was stale.
    public func used(id: UUID, at time: Date, bookmark: Data? = nil) throws {
        guard let index = folders.firstIndex(where: { $0.id == id }) else { return }
        var changed = folders
        changed[index].lastUsed = time
        if let bookmark { changed[index].bookmark = bookmark }
        try write(Self.ordered(changed))
    }

    public func remove(id: UUID) throws {
        guard folders.contains(where: { $0.id == id }) else { return }
        try write(folders.filter { $0.id != id })
    }

    private static func ordered(_ folders: [SavedFolder]) -> [SavedFolder] {
        folders.sorted { $0.lastUsed > $1.lastUsed }
    }

    private func write(_ changed: [SavedFolder]) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(Envelope(version: Envelope.currentVersion, folders: changed))
            .write(to: fileURL, options: .atomic)
        folders = changed
    }
}
