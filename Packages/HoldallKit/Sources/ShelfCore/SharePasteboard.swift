import AppKit

/// What the share extension and the app agree on about the pasteboards between them (ADR 0019), by the extension's
/// bundle ID. The system keeps such a pasteboard until someone lets go of it: the app does once it has taken what is on
/// it, and the extension when the share failed.
public struct SharePasteboard: Sendable {
    private let extensionID: String
    /// Where the app says why it refused a share.
    public var refusalType: NSPasteboard.PasteboardType { .init("\(extensionID).refused") }

    public init(extensionID: String) {
        self.extensionID = extensionID
    }

    /// One for a single share, so that two at once can't mix.
    public func make() -> NSPasteboard {
        NSPasteboard(name: .init("\(extensionID).\(UUID().uuidString)"))
    }

    /// Whether `pasteboard` carries a share. Any app could name one so.
    public func isShare(_ pasteboard: NSPasteboard) -> Bool {
        pasteboard.name.rawValue.hasPrefix("\(extensionID).")
    }
}
