import Foundation

extension ItemStorage {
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
        // Only references that can be in storage are resolved: the rest (the user's own files anywhere on disk,
        // network volumes) would cost a disk lookup each, or start a mount.
        let prefixes = [root, rootDirectory.standardizedFileURL.path].map { $0 + "/" }
        let candidates = referenced.filter { url in prefixes.contains { url.standardizedFileURL.path.hasPrefix($0) } }
        let keptNames = Set(candidates.compactMap { Self.itemDirectoryName(of: $0, under: root) })

        let keys: Set<URLResourceKey> = [
            .isDirectoryKey, .isSymbolicLinkKey, .creationDateKey, .contentModificationDateKey,
        ]
        let children = try fileManager.contentsOfDirectory(
            at: URL(fileURLWithPath: root, isDirectory: true), includingPropertiesForKeys: Array(keys))
        var removed: [URL] = []
        for child in children {
            let name = child.lastPathComponent
            guard UUID(uuidString: name) != nil, !keptNames.contains(name),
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

    /// The name of the item directory under `root` that contains `url`, if any.
    private static func itemDirectoryName(of url: URL, under root: String) -> String? {
        let path = resolvedPath(of: url)
        guard path.hasPrefix(root + "/") else { return nil }
        return path.dropFirst(root.count + 1).split(separator: "/").first.map(String.init)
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
