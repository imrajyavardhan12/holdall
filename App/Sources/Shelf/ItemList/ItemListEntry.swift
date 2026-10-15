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

    var displayName: String { FileManager.default.displayName(atPath: url.path) }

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
    /// Secondary text: kind and size.
    func detail(for entry: ItemListEntry) -> String
    func browserSelectionDidChange()
    func browserDidDoubleClick(at index: Int)
    /// Returns `true` when the key was handled.
    func browserHandleKey(_ event: NSEvent) -> Bool
    func browserMenu(forSelection indexes: IndexSet) -> NSMenu?
    func browserDraggingEnded(indexes: IndexSet, operation: NSDragOperation)
}

/// A presentation of the list's entries: the grid or the table.
@MainActor
protocol ItemBrowser: NSView {
    var host: ItemBrowserHost? { get set }
    /// The view that takes keyboard focus.
    var keyView: NSView { get }
    var selectedIndexes: IndexSet { get set }
    func reload()
    /// Updates the image and detail of visible entries without disturbing a rename in progress.
    func refresh(at indexes: IndexSet)
    /// The text field showing the name of the entry at `index`, scrolled into view, for renaming.
    func nameField(at index: Int) -> NSTextField?
    /// The entry's image frame in screen coordinates, for the Quick Look zoom.
    func imageFrameOnScreen(at index: Int) -> NSRect?
}

/// Operations a list item may be dragged out with: whatever the destination picks, as for the pile.
@MainActor
enum ItemDragOperations {
    static func mask(for context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? [.copy, .move, .link, .generic, .delete] : [.copy, .generic]
    }
}
