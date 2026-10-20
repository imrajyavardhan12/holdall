import AppKit
import ShelfCore

/// One row or tile in the item list: a shelf item, or a file inside a folder being browsed.
struct ItemListEntry: Equatable, Sendable {
    let url: URL
    /// The shelf item this entry shows; `nil` for the contents of a folder.
    let item: ShelfItem?
    /// A folder that can be opened in the list (packages such as apps count as files).
    let isFolder: Bool

    init(url: URL, item: ShelfItem?) {
        self.url = url
        self.item = item
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        isFolder = values?.isDirectory == true && values?.isPackage != true
    }

    /// Stable across renames for shelf items, so selection survives a reload.
    var id: String { item?.id.uuidString ?? url.path }

    var displayName: String { ShelfItem.displayName(of: url) }

    /// Only files Holdall created are renamed; the user's own files stay as they are (ADR 0006).
    var canRename: Bool { item?.origin == .materialized }

    /// Removing applies to shelf items, not to files inside a folder.
    var canRemove: Bool { item != nil }
}

/// What a grid or table needs from the list that hosts it.
@MainActor
protocol ItemBrowserHost: AnyObject {
    var entries: [ItemListEntry] { get }
    func image(for entry: ItemListEntry) -> (image: NSImage, isPreview: Bool)
    /// A tile's line under the name: site, dimensions and size, or item count.
    func summary(for entry: ItemListEntry) -> String
    /// A row's line under the name: kind, then the same facts, or a link's address.
    func detail(for entry: ItemListEntry) -> String
    func browserSelectionDidChange()
    func browserDidDoubleClick(at index: Int)
    /// Returns `true` when the key was handled.
    func browserHandleKey(_ event: NSEvent) -> Bool
    func browserMenu(forSelection indexes: IndexSet) -> NSMenu?
    /// The entries at `indexes` are being dragged out. The host keeps them, not their positions: the list can
    /// change while the drag is in flight (content arriving from an earlier drop).
    func browserDraggingBegan(indexes: IndexSet)
    func browserDraggingEnded(operation: NSDragOperation)
}

/// A presentation of the list's entries: the grid or the table.
@MainActor
protocol ItemBrowser: NSView {
    var host: ItemBrowserHost? { get set }
    /// The view that takes keyboard focus.
    var keyView: NSView { get }
    /// Setting it calls `browserSelectionDidChange` when the selection changes, as the user's clicks do, so the
    /// footer and Quick Look follow selections made in code.
    var selectedIndexes: IndexSet { get set }
    func scrollToEntry(at index: Int)
    func reload()
    /// Updates the image and detail of visible entries without disturbing a rename in progress.
    func refresh(at indexes: IndexSet)
    /// The text field showing the name of the entry at `index`, scrolled into view, for renaming.
    func nameField(at index: Int) -> NSTextField?
    /// The entry's image frame in screen coordinates, for the Quick Look zoom.
    func imageFrameOnScreen(at index: Int) -> NSRect?
}

extension NSLineBreakMode {
    /// Long names lose their middle, so the extension stays visible; names shown without one (link
    /// titles) read better cut at the end.
    static func forName(_ name: String) -> NSLineBreakMode {
        // "Node.js – Run JavaScript" has a period but no extension.
        let suffix = (name as NSString).pathExtension
        let hasExtension = !suffix.isEmpty && suffix.count <= 8 && !suffix.contains(where: \.isWhitespace)
        return hasExtension ? .byTruncatingMiddle : .byTruncatingTail
    }
}

/// Operations a list item may be dragged out with: whatever the destination picks, as for the pile.
@MainActor
enum ItemDragOperations {
    static func mask(for context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? [.copy, .move, .link, .generic, .delete] : [.copy, .generic]
    }
}
