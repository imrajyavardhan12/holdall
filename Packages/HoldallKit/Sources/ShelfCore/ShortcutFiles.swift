import Foundation

/// A file a shortcut passed to an action, as the app received it (ADR 0018).
public struct ShortcutFile: Sendable {
    /// The file's own path as Shortcuts sent it, security-scoped, if it has one.
    public let fileURL: URL?
    public let name: String
    /// The file's bytes. Read only when the path is no use: it may be a very large file.
    public let data: @Sendable () -> Data

    public init(fileURL: URL?, name: String, data: @escaping @Sendable () -> Data) {
        self.fileURL = fileURL
        self.name = name
        self.data = data
    }
}

/// Puts what a shortcut passed on a shelf as a drop would be (ADR 0018): a file or folder in place goes on as itself,
/// with the access Shortcuts gave to it; anything else is written to Holdall's storage, since it won't last.
public enum ShortcutFiles {
    public struct Delivery: Sendable {
        public let items: [ShelfItem]
        /// Access to the files on the shelf as themselves. Holding these is what keeps them readable, and lets their
        /// bookmarks be made.
        public let accessTokens: [SecurityScopedAccess]
        /// Files that could be neither reached nor read.
        public let failed: Int
    }

    private static let noFollowPrefix = "/.nofollow/"
    /// The name Shortcuts gives text it turns into a file.
    private static let untitledTextName = "text.txt"

    /// Where the file is: Shortcuts' paths begin `/.nofollow`, which only the system reads.
    public static func location(of url: URL) -> URL {
        guard url.path.hasPrefix(noFollowPrefix) else { return url }
        return URL(fileURLWithPath: "/" + url.path.dropFirst(noFollowPrefix.count))
    }

    /// Whether a file lives where it won't last: Shortcuts' own storage, or the system's temporary folders. `/tmp` counts
    /// here, unlike for a drop (`DroppedFiles.isTemporary`): a shortcut's steps put files there, not a person.
    public static func isTemporary(path: String) -> Bool {
        let shortcutsStorage = [
            "/Library/Group Containers/group.com.apple.shortcuts",
            "/Library/Group Containers/group.is.workflow.shortcuts",
            "/Library/Containers/com.apple.shortcuts", "/Library/Containers/com.apple.WorkflowKit",
        ]
        let sharedFolders = ["/tmp/", "/private/tmp/", "/var/tmp/", "/private/var/tmp/"]
        return DroppedFiles.isTemporary(URL(fileURLWithPath: path)) || shortcutsStorage.contains { path.contains($0) }
            || sharedFolders.contains { path.hasPrefix($0) }
    }

    /// The web links among `urls`: a shelf holds no other kind of address, as with a drop.
    public static func webLinks(in urls: [URL]) -> [URL] {
        urls.filter { ["http", "https"].contains($0.scheme?.lowercased()) }
    }

    /// May wait on a drive that doesn't answer, and read or copy large files: not for the main thread.
    public static func receive(
        _ files: [ShortcutFile], storage: ItemStorage,
        isTemporary: (String) -> Bool = ShortcutFiles.isTemporary(path:)
    ) -> Delivery {
        var items: [ShelfItem] = []
        var tokens: [SecurityScopedAccess] = []
        var failed = 0
        for file in files {
            // A copy or a read below may depend on this, so it lasts to the end of the file's turn.
            let access = file.fileURL.map(SecurityScopedAccess.init(url:))
            defer { withExtendedLifetime(access) {} }
            if let access, FileManager.default.isReadableFile(atPath: access.fileURL.path) {
                let place = access.fileURL
                if !isTemporary(place.path) {
                    items.append(ShelfItem(reading: place, origin: .userFile))
                    tokens.append(access)
                    continue
                }
                if let copied = try? copy(place, named: file.name, into: storage) {
                    items.append(ShelfItem(reading: copied, origin: .materialized))
                    continue
                }
            }
            if let written = try? write(file, into: storage) {
                items.append(ShelfItem(reading: written, origin: .materialized))
            } else {
                failed += 1
            }
        }
        return Delivery(items: items, accessTokens: tokens, failed: failed)
    }

    private static func copy(_ source: URL, named name: String, into storage: ItemStorage) throws -> URL {
        if isUntitledText(name), let text = try? String(contentsOf: source, encoding: .utf8) {
            return try storage.writeText(text)
        }
        return try storage.store(copyOf: source, named: name)
    }

    private static func write(_ file: ShortcutFile, into storage: ItemStorage) throws -> URL {
        let data = file.data()
        guard !data.isEmpty else { throw CocoaError(.fileReadUnknown) }
        if isUntitledText(file.name), let text = String(data: data, encoding: .utf8) {
            return try storage.writeText(text)
        }
        return try storage.store(data, named: file.name)
    }

    private static func isUntitledText(_ name: String) -> Bool {
        name.compare(untitledTextName, options: .caseInsensitive) == .orderedSame
    }
}
