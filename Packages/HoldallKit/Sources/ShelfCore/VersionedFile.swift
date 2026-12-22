import Foundation

/// A small JSON file in Application Support that says which version of its format it is in. `Contents` has a `version`
/// of its own, written with the rest.
struct VersionedFile<Contents: Codable> {
    let url: URL
    var version = 1
    /// Dates as ISO 8601 text rather than numbers. Part of a file's format: never change it for one users have.
    var writesDatesAsText = false

    private struct Header: Decodable {
        var version: Int
    }

    /// What is saved, or `nil` when nothing was yet. A file from a later version throws, and must then be left alone:
    /// saving over it would lose what it holds.
    func load() throws -> Contents? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        if writesDatesAsText { decoder.dateDecodingStrategy = .iso8601 }
        let found = try decoder.decode(Header.self, from: data).version
        guard found == version else { throw UnsupportedVersion(version: found) }
        return try decoder.decode(Contents.self, from: data)
    }

    /// Makes way for a new file without losing one that can't be read.
    func setAside() throws {
        let manager = FileManager.default
        guard manager.fileExists(atPath: url.path) else { return }
        let folder = url.deletingLastPathComponent()
        let name = "\(url.deletingPathExtension().lastPathComponent) (unreadable).\(url.pathExtension)"
        let free = FileNaming.unoccupied(name) {
            manager.fileExists(atPath: folder.appendingPathComponent($0).path)
        }
        try manager.moveItem(at: url, to: folder.appendingPathComponent(free))
    }

    func save(_ contents: Contents) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        if writesDatesAsText { encoder.dateEncodingStrategy = .iso8601 }
        try encoder.encode(contents).write(to: url, options: .atomic)
    }
}

/// A file written by a later Holdall.
struct UnsupportedVersion: Error, Equatable {
    let version: Int
}

extension URL {
    static func inApplicationSupport(_ name: String) throws -> URL {
        try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        ).appendingPathComponent(name)
    }
}
