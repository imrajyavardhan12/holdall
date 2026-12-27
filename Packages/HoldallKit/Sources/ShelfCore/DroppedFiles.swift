import Foundation

/// Puts dropped files on a shelf (ADR 0026): each as itself, except one that won't last where it is, which Holdall keeps
/// a copy of. A screenshot dragged from its floating preview is one: the file macOS offers is the only one there is.
public enum DroppedFiles {
    public struct Taken: Sendable {
        /// In the order dropped, one for each file.
        public let items: [ShelfItem]
        /// Why files that won't last couldn't be copied. They are on the shelf as themselves.
        public let copyFailures: [any Error]
    }

    /// Whether macOS deletes what is at `url` by itself: each user's temporary and cache folders, emptied at a restart
    /// and of what goes unused. Not `/tmp`, where people put files on purpose. Goes by the path alone.
    public static func isTemporary(_ url: URL) -> Bool {
        ["/var/folders/", "/private/var/folders/"].contains { url.path.hasPrefix($0) }
    }

    /// Whether a temporary file, or a folder it is in, is a symbolic link: it may lead to the user's own files, or to a
    /// drive that doesn't answer. Looks no further than the first link, so it never waits on where that leads.
    private static func isBehindLink(_ url: URL) -> Bool {
        let parts = url.pathComponents
        guard let folders = parts.firstIndex(of: "folders") else { return false }
        var place = URL(fileURLWithPath: NSString.path(withComponents: Array(parts[...folders])), isDirectory: true)
        for part in parts[(folders + 1)...] {
            place.appendPathComponent(part, isDirectory: false)
            // A folder that can't be looked at isn't known to be a link: a screenshot's is one.
            if (try? place.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true { return true }
        }
        return false
    }

    /// Whether these files can't go on a shelf by path alone: a link file is read, a temporary file copied.
    public static func needReading(_ urls: [URL]) -> Bool {
        urls.contains { ShelfItem.isLinkFile($0) || isTemporary($0) }
    }

    /// Takes the files in, copying first: a temporary file may go at any moment. The others are read until `deadline`,
    /// then kept by path, as their volume may have stopped answering. `willRead` runs before each read, for checks.
    public static func take(
        _ urls: [URL], into storage: ItemStorage, readingFor deadline: Duration = .seconds(3),
        willRead: @escaping @Sendable (URL) -> Void = { _ in }
    ) async -> Taken {
        var copies: [Int: ShelfItem] = [:]
        var failures: [any Error] = []
        for (index, url) in urls.enumerated() where isTemporary(url) {
            do {
                copies[index] = try await BlockingIO.sharedCopies.runToEnd { _ in
                    guard !isBehindLink(url) else { return nil }
                    return ShelfItem(reading: try storage.store(copyOf: url), origin: .materialized)
                }
            } catch {
                failures.append(error)
            }
        }
        let rest = urls.indices.filter { copies[$0] == nil }
        let read = try? await BlockingIO.fileSystem.run(until: .now + deadline) {
            rest.map { index in
                willRead(urls[index])
                return ShelfItem(reading: urls[index], origin: .userFile)
            }
        }
        for (index, item) in zip(rest, read ?? rest.map { ShelfItem(url: urls[$0], origin: .userFile) }) {
            copies[index] = item
        }
        return Taken(items: urls.indices.compactMap { copies[$0] }, copyFailures: failures)
    }
}
