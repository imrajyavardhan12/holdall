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
}

/// Keeps a security-scoped resource accessible for as long as this object lives.
///
/// Holding the token is the only way to keep access; releasing it ends access. This ties access
/// lifetime to ownership instead of relying on paired start/stop calls.
public final class SecurityScopedAccess: Sendable {
    public let url: URL
    private let didStart: Bool

    /// Where the file is, as a shelf item names it: `url` may be spelled as Shortcuts sent it.
    public var fileURL: URL { ShortcutFiles.location(of: url) }

    public init(url: URL) {
        self.url = url
        self.didStart = url.startAccessingSecurityScopedResource()
    }

    deinit {
        if didStart {
            url.stopAccessingSecurityScopedResource()
        }
    }
}
