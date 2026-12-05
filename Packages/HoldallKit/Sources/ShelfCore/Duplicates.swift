import Foundation

/// Keeps a shelf from holding the same thing twice: the same file, or link files with the same address.
public enum Duplicates {
    public struct Sorted: Sendable {
        /// Items to add.
        public var fresh: [ShelfItem] = []
        /// The address keys (`LinkIdentity`) of the fresh items that are link files.
        public var links: [String: UUID] = [:]
        /// Items already on the shelf that dropped items repeat.
        public var repeated: Set<UUID> = []
    }

    /// Sorts dropped items against a shelf. A repeat of something on the shelf is reported in `repeated`;
    /// the same thing twice within one drop is kept once without being reported.
    ///
    /// - Parameters:
    ///   - links: The address keys of the link files on the shelf, with their items.
    ///   - linkKey: Reads an item's address key, or `nil` when it isn't a link file.
    public static func sort(
        _ newItems: [ShelfItem], onShelf: [ShelfItem], links: [String: UUID],
        linkKey: (ShelfItem) -> String? = linkKey(of:)
    ) -> Sorted {
        let shelfFiles = Dictionary(
            onShelf.map { (comparablePath(of: $0.url), $0.id) }, uniquingKeysWith: { a, _ in a })
        var droppedFiles: Set<String> = []
        var sorted = Sorted()
        for item in newItems {
            let file = comparablePath(of: item.url)
            // The same file is the cheap check; reading a link file's address only comes after.
            if let existing = shelfFiles[file] {
                sorted.repeated.insert(existing)
                continue
            }
            guard !droppedFiles.contains(file) else { continue }
            let link = linkKey(item)
            if let existing = link.flatMap({ links[$0] }) {
                sorted.repeated.insert(existing)
                continue
            }
            droppedFiles.insert(file)
            // The same address twice in one drop: the first file is kept.
            if let link, sorted.links[link] != nil { continue }
            sorted.fresh.append(item)
            if let link {
                sorted.links[link] = item.id
            }
        }
        return sorted
    }

    /// A path to compare files by without touching the disk: `URL.standardizedFileURL` asks the filesystem for every
    /// item (stalling large drops and hanging on unresponsive volumes). Resolves `.` / `..` lexically and normalizes
    /// macOS's `/private/{var,tmp,etc}` aliases.
    public static func comparablePath(of url: URL) -> String {
        let raw = url.path
        let path = needsStandardizing(raw) ? url.standardized.path : raw
        let utf8 = path.utf8
        if utf8.starts(with: "/private/var/".utf8)
            || utf8.starts(with: "/private/tmp/".utf8)
            || utf8.starts(with: "/private/etc/".utf8)
        {
            return String(path.dropFirst("/private".count))
        }
        return path
    }

    /// Scans UTF-8 bytes once for `/.` so clean paths skip Unicode substring scans and `URL.standardized`.
    private static func needsStandardizing(_ path: String) -> Bool {
        var sawSlash = false
        for byte in path.utf8 {
            if sawSlash, byte == 46 {  // '.'
                return true
            }
            sawSlash = byte == 47  // '/'
        }
        return false
    }

    /// The address key of a link file (`.webloc`, `.inetloc`), read from the file.
    public static func linkKey(of item: ShelfItem) -> String? {
        ShelfItem.linkAddress(of: item.url).map(LinkIdentity.key(for:))
    }
}
