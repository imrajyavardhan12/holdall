import Foundation
import UniformTypeIdentifiers

/// Turns dropped content that has no file of its own into real files.
///
/// Each materialized item lives alone in its own directory (`<root>/<uuid>/<name>`), so files
/// keep human-readable names without ever colliding.
public struct ItemStorage: Sendable {
    public let rootDirectory: URL

    public init(rootDirectory: URL) {
        self.rootDirectory = rootDirectory
    }

    /// Storage under the app's Application Support directory (the sandbox container when sandboxed).
    public static func applicationDefault(fileManager: FileManager = .default) throws -> ItemStorage {
        let support = try fileManager.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )
        return ItemStorage(rootDirectory: support.appendingPathComponent("Items", isDirectory: true))
    }

    /// Creates an empty directory to receive one item, such as a file promise.
    public func makeItemDirectory() throws -> URL {
        let directory = rootDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    public func writeText(_ text: String) throws -> URL {
        let name = Self.fileName(fromText: text) + ".txt"
        return try write(Data(text.utf8), named: name)
    }

    /// Writes image bytes, named after `suggestedName` when the source offered one.
    public func writeImage(_ data: Data, type: UTType, suggestedName: String? = nil) throws -> URL {
        try write(data, named: Self.imageFileName(suggestedName: suggestedName, type: type))
    }

    /// Writes a `.webloc` file, which Finder and browsers open as a link.
    ///
    /// The file is named after the page `title` when known, else the host name.
    public func writeWebLink(_ url: URL, title: String? = nil) throws -> URL {
        let plist = try PropertyListSerialization.data(
            fromPropertyList: ["URL": url.absoluteString], format: .xml, options: 0
        )
        var file = try write(plist, named: Self.webLinkFileName(for: url, title: title))
        // As browsers save links: Finder shows the page title alone.
        var values = URLResourceValues()
        values.hasHiddenExtension = true
        try? file.setResourceValues(values)
        return file
    }

    static func webLinkFileName(for url: URL, title: String?) -> String {
        let host = sanitizedFileName(url.host() ?? "Link", fallback: "Link")
        let trimmedTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let base = trimmedTitle.isEmpty ? host : sanitizedFileName(String(trimmedTitle.prefix(80)), fallback: host)
        return base + ".webloc"
    }

    /// Writes a file that arrived under a name of its own.
    public func store(_ data: Data, named name: String) throws -> URL {
        try write(data, named: Self.sanitizedFileName(name, fallback: "File"))
    }

    /// Writes a shared file piece by piece. One that can't be written whole leaves nothing behind.
    public func store(_ file: SharedFile) throws -> URL {
        let directory = try makeItemDirectory()
        let url = directory.appendingPathComponent(
            Self.sanitizedFileName(file.name, fallback: "File"), isDirectory: false)
        do {
            try Data().write(to: url)
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            for piece in file.pieces { try handle.write(contentsOf: piece) }
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
        return url
    }

    /// Copies a file or folder that won't last where it is, under a name it was sent with, else its own as it is. One that
    /// can't be copied whole leaves nothing behind.
    public func store(copyOf source: URL, named name: String? = nil) throws -> URL {
        let directory = try makeItemDirectory()
        let url = directory.appendingPathComponent(
            name.map { Self.sanitizedFileName($0, fallback: "File") } ?? source.lastPathComponent)
        do {
            try FileManager.default.copyItem(at: source, to: url)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
        return url
    }

    /// Whether `url` is a file this storage created, going by its path alone: the file may be on a volume that doesn't
    /// answer.
    public func owns(_ url: URL) -> Bool {
        Duplicates.comparablePath(of: url).hasPrefix(Duplicates.comparablePath(of: rootDirectory) + "/")
    }

    private func write(_ data: Data, named name: String) throws -> URL {
        let url = try makeItemDirectory().appendingPathComponent(name, isDirectory: false)
        try data.write(to: url, options: .atomic)
        return url
    }

    /// Builds an image file name whose extension always matches the bytes' actual type.
    ///
    /// The suggested name keeps its extension when that extension already denotes `type`
    /// (`photo.jpeg` for JPEG data); otherwise the type's preferred extension replaces it.
    static func imageFileName(suggestedName: String?, type: UTType) -> String {
        let preferredExtension = type.preferredFilenameExtension ?? "img"
        guard let suggestedName, !suggestedName.isEmpty else { return "Image.\(preferredExtension)" }

        let suggested = suggestedName as NSString
        let suggestedExtension = suggested.pathExtension
        let extensionMatches = UTType(filenameExtension: suggestedExtension)?.conforms(to: type) ?? false
        let base = extensionMatches || suggestedExtension.isEmpty ? suggested.deletingPathExtension : suggestedName
        let safeBase = sanitizedFileName(String(base.prefix(80)), fallback: "Image")
        return "\(safeBase).\(extensionMatches ? suggestedExtension : preferredExtension)"
    }

    /// Derives a short file name from the first non-empty line of `text`.
    static func fileName(fromText text: String) -> String {
        let firstLine =
            text
            .split(whereSeparator: \.isNewline)
            .lazy
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
        return sanitizedFileName(String(firstLine.prefix(40)), fallback: "Text")
    }

    /// Replaces characters that are unsafe in file names and trims the result.
    static func sanitizedFileName(_ candidate: String, fallback: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/:\\").union(.controlCharacters)
        let cleaned = candidate.unicodeScalars
            .map { forbidden.contains($0) ? "-" : String($0) }
            .joined()
            .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ".")))
        return cleaned.isEmpty ? fallback : cleaned
    }
}
