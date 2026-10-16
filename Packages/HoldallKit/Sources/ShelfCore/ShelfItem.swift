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

    public init(id: UUID = UUID(), url: URL, origin: Origin) {
        precondition(url.isFileURL, "Shelf items must be file URLs")
        self.id = id
        self.url = url
        self.origin = origin
    }

    public var displayName: String { Self.displayName(of: url) }

    /// The name to show for a file: as Finder shows it, except that link files never show their
    /// extension. A link is named after its page, and ".webloc" adds nothing but length.
    public static func displayName(of url: URL) -> String {
        isLinkFile(url)
            ? url.deletingPathExtension().lastPathComponent : FileManager.default.displayName(atPath: url.path)
    }

    /// Whether `url` is a link file (`.webloc` for web pages, `.inetloc` for other addresses).
    public static func isLinkFile(_ url: URL) -> Bool {
        ["webloc", "inetloc"].contains(url.pathExtension.lowercased())
    }
}
