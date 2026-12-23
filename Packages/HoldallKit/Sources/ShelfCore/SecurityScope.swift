import Foundation

/// How bookmarks are created and resolved.
///
/// The sandboxed app uses security-scoped bookmarks so it can reopen files the user dropped in an
/// earlier session. Tests and unsandboxed tools use plain bookmarks.
public struct BookmarkPolicy: Sendable {
    public var creationOptions: URL.BookmarkCreationOptions
    public var resolutionOptions: URL.BookmarkResolutionOptions
    public var startsSecurityScope: Bool

    public static let securityScoped = BookmarkPolicy(
        creationOptions: [.withSecurityScope],
        resolutionOptions: [.withSecurityScope, .withoutUI],
        startsSecurityScope: true
    )

    public static let plain = BookmarkPolicy(
        creationOptions: [],
        resolutionOptions: [.withoutUI],
        startsSecurityScope: false
    )

    /// The ways to ask for a bookmark, in order. A security-scoped bookmark asks to read and write by default, and
    /// the system refuses that ("Could not open() the item") for a file Holdall may only read: one the user can't
    /// write, or one that came through the Share menu. Such a file is bookmarked for reading, which is all a shelf
    /// needs to show it, hand it on and find it again.
    var creationAttempts: [URL.BookmarkCreationOptions] {
        creationOptions.contains(.withSecurityScope)
            ? [creationOptions, creationOptions.union(.securityScopeAllowOnlyReadAccess)]
            : [creationOptions]
    }

    /// A bookmark for `url`, or `nil` when it can't be bookmarked in any of `creationAttempts`. A round trip to the
    /// system, which blocks on a drive that doesn't answer: off the main thread (`BlockingIO`).
    public func bookmark(
        for url: URL,
        make: (URL, URL.BookmarkCreationOptions) throws -> Data = {
            try $0.bookmarkData(options: $1, includingResourceValuesForKeys: nil, relativeTo: nil)
        }
    ) -> Data? {
        for options in creationAttempts {
            if let bookmark = try? make(url, options) { return bookmark }
        }
        return nil
    }
}

/// Keeps a security-scoped resource accessible for as long as this object lives.
///
/// Holding the token is the only way to keep access; releasing it ends access. This ties access
/// lifetime to ownership instead of relying on paired start/stop calls.
public final class SecurityScopedAccess: Sendable {
    public let url: URL
    private let didStart: Bool

    /// Where the file is, as a shelf item names it: `url` may be spelled as Shortcuts sent it.
    public let fileURL: URL

    public init(url: URL) {
        self.url = url
        self.didStart = url.startAccessingSecurityScopedResource()
        fileURL = ShortcutFiles.location(of: url)
    }

    deinit {
        if didStart {
            url.stopAccessingSecurityScopedResource()
        }
    }
}

extension SecurityScopedAccess {
    /// Opens a folder the user chose earlier, with a new bookmark when its old one is stale. `nil` when it can't be
    /// found. In the Trash (`.Trashes` on other volumes) is as good as gone. Blocks on a drive that doesn't answer.
    public static func reopening(folder bookmark: Data) -> (access: SecurityScopedAccess, freshBookmark: Data?)? {
        let policy = BookmarkPolicy.securityScoped
        var isStale = false
        guard
            let url = try? URL(
                resolvingBookmarkData: bookmark, options: policy.resolutionOptions, relativeTo: nil,
                bookmarkDataIsStale: &isStale),
            url.pathComponents.allSatisfy({ $0 != ".Trash" && $0 != ".Trashes" })
        else { return nil }
        let access = SecurityScopedAccess(url: url)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return (access, isStale ? policy.bookmark(for: url) : nil)
    }
}
