import Foundation

extension ItemStorage {
    /// Everything that keeps an item in storage: the files on open shelves and in each saved list of shelves
    /// (recent, pinned). `nil` when a saved list is unknown because it failed to load: it may hold anything, so
    /// nothing may be cleaned up.
    public static func cleanupReferences(open: [URL], saved: [[URL]?]) -> [URL]? {
        var references = open
        for list in saved {
            guard let list else { return nil }
            references += list
        }
        return references
    }

    /// Deletes item directories that nothing refers to any more: Holdall's copies of dropped text, pictures
    /// and links once no open or restorable shelf holds them (ADR 0004).
    ///
    /// Only directories directly under the storage root and named like the ones `makeItemDirectory` creates
    /// are considered; symbolic links are never followed or removed. A directory changed within
    /// `gracePeriod` is kept, so a drop still being written (a file promise) is never cut short.
    ///
    /// - Parameter referenced: Files on open shelves and in the archive. A reference anywhere inside an item
    ///   directory keeps all of it.
    /// - Returns: The directories deleted.
    @discardableResult
    public func removeUnreferencedItems(
        keeping referenced: [URL], unchangedFor gracePeriod: TimeInterval, now: Date = Date()
    )
        throws -> [URL]
    {
        let fileManager = FileManager.default
        let root = Self.resolvedPath(of: rootDirectory)
        guard fileManager.fileExists(atPath: root) else { return [] }
        // An item directory is kept when its name appears anywhere in a reference's path. Item directories are
        // named with UUIDs, which no other path names by chance, and a reference however spelled (through a
        // linked folder, or recorded before the home folder was renamed) still names its directory. Matching
        // names takes no disk lookups, so the user's own files, on any volume, are never touched; when in doubt,
        // an item is kept.
        let kept = Set(referenced.flatMap { $0.standardizedFileURL.pathComponents.compactMap(UUID.init(uuidString:)) })

        let keys: Set<URLResourceKey> = [
            .isDirectoryKey, .isSymbolicLinkKey, .creationDateKey, .contentModificationDateKey,
        ]
        let children = try fileManager.contentsOfDirectory(
            at: URL(fileURLWithPath: root, isDirectory: true), includingPropertiesForKeys: Array(keys))
        var removed: [URL] = []
        for child in children {
            let name = child.lastPathComponent
            guard let id = UUID(uuidString: name), !kept.contains(id),
                let values = try? child.resourceValues(forKeys: keys),
                values.isSymbolicLink != true, values.isDirectory == true
            else { continue }
            let lastChanged = [values.creationDate, values.contentModificationDate].compactMap { $0 }.max() ?? now
            guard now.timeIntervalSince(lastChanged) >= gracePeriod else { continue }
            do {
                try fileManager.removeItem(at: child)
                removed.append(rootDirectory.appendingPathComponent(name, isDirectory: true).standardizedFileURL)
            } catch {
                continue  // Left for the next cleanup.
            }
        }
        return removed
    }

    /// The path with symbolic links resolved, even when the file itself is gone: the nearest existing folder
    /// is resolved and the rest appended (`/var/...` and `/private/var/...` are the same place).
    static func resolvedPath(of url: URL) -> String {
        var existing = url.standardizedFileURL
        var missing: [String] = []
        while !FileManager.default.fileExists(atPath: existing.path), existing.path != "/" {
            missing.insert(existing.lastPathComponent, at: 0)
            existing = existing.deletingLastPathComponent()
        }
        let resolved = existing.resolvingSymlinksInPath().path
        return ([resolved == "/" ? "" : resolved] + missing).joined(separator: "/")
    }
}
