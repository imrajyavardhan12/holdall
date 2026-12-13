import Foundation

/// One thing held on a shelf.
///
/// Every item is backed by a file on disk. Content that arrives without a file (text, images,
/// web links, file promises) is first materialized by ``ItemStorage``, so a shelf can always
/// hand out real file URLs when the user drags items back out.
public struct ShelfItem: Identifiable, Hashable, Sendable {
    public enum Origin: String, Codable, Sendable {
        /// A file the user dragged in from somewhere else. Holdall never owns or deletes it.
        case userFile
        /// A file Holdall created from dropped content. Holdall owns it and may clean it up.
        case materialized
    }

    public let id: UUID
    public let url: URL
    public let origin: Origin
    /// In-memory only: going away and back can put a different file at the same URL.
    var locationRevision = 0

    /// Captured on arrival, never by reading the file while comparing items on screen.
    public let linkKey: String?

    public init(id: UUID = UUID(), url: URL, origin: Origin, linkKey: String? = nil) {
        precondition(url.isFileURL, "Shelf items must be file URLs")
        self.id = id
        self.url = url
        self.origin = origin
        self.linkKey = linkKey
    }

    /// For existing files. May read a link file, so call off the main thread.
    public init(id: UUID = UUID(), reading url: URL, origin: Origin) {
        self.init(id: id, url: url, origin: origin, linkKey: Self.readLinkKey(at: url))
    }

    public static func readLinkKey(at url: URL) -> String? {
        linkAddress(of: url).map(LinkIdentity.key(for:))
    }

    /// The name available without consulting the disk. Links never show their extension.
    public static func displayName(of url: URL) -> String {
        isLinkFile(url) ? url.deletingPathExtension().lastPathComponent : url.lastPathComponent
    }

    /// Ask Finder how to show the name. Like a bookmark or a file look, read this off the main thread.
    static func readDisplayName(of url: URL) -> String {
        isLinkFile(url)
            ? url.deletingPathExtension().lastPathComponent : FileManager.default.displayName(atPath: url.path)
    }

    /// The address a link file points to: the `URL` entry of its property list.
    public static func linkAddress(of file: URL) -> URL? {
        guard isLinkFile(file), let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 64 * 1024), data.count < 64 * 1024,
            let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
            let string = plist["URL"] as? String
        else { return nil }
        return URL(string: string)
    }

    /// Whether `url` is a link file (`.webloc` for web pages, `.inetloc` for other addresses).
    public static func isLinkFile(_ url: URL) -> Bool {
        let utf8 = url.path.utf8
        return hasExtension(utf8, matching: "webloc".utf8) || hasExtension(utf8, matching: "inetloc".utf8)
    }

    private static func hasExtension(_ path: String.UTF8View, matching ext: String.UTF8View) -> Bool {
        // Needs at least "<char>.<ext>" with a non-slash character before the dot, matching URL.pathExtension.
        guard path.count > ext.count + 1 else { return false }
        var p = path.endIndex
        var e = ext.endIndex
        while e > ext.startIndex {
            path.formIndex(before: &p)
            ext.formIndex(before: &e)
            let byte = path[p]
            let lower = (byte >= 65 && byte <= 90) ? byte &+ 32 : byte
            if lower != ext[e] { return false }
        }
        path.formIndex(before: &p)
        guard path[p] == 46 else { return false }  // '.'
        path.formIndex(before: &p)
        return path[p] != 47  // '/'
    }
}
