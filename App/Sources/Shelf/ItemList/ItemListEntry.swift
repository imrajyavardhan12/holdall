import AppKit
import ShelfCore

/// One row or tile in the item list: a shelf item, or a file inside a folder being browsed.
struct ItemListEntry: Equatable, Sendable {
    let url: URL
    /// The shelf item this entry shows; `nil` for the contents of a folder.
    let item: ShelfItem?
    /// A folder that can be opened in the list (packages such as apps count as files); `nil` until known. A shelf
    /// item's is learned from the disk, off the main thread (`ThumbnailProvider.look`).
    let isFolder: Bool?

    init(url: URL, item: ShelfItem?, isFolder: Bool? = nil) {
        self.url = url
        self.item = item
        self.isFolder = isFolder
    }

    /// The entry for `url` inside a folder being listed, which asks the disk whether it is a folder itself: call it
    /// off the main thread.
    static func listed(_ url: URL) -> ItemListEntry {
        let values = try? URL(fileURLWithPath: url.path).resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        return ItemListEntry(
            url: url, item: nil, isFolder: values.map { $0.isDirectory == true && $0.isPackage != true })
    }

    /// Stable across renames for shelf items, so selection survives a reload.
    var id: String { item?.id.uuidString ?? url.path }

    /// Lexical name used for sorting without touching the disk (ADR 0022).
    var sortName: String { ShelfItem.displayName(of: url) }

    /// Only files Holdall created are renamed; the user's own files stay as they are (ADR 0006).
    var canRename: Bool { item?.origin == .materialized }

    /// Removing applies to shelf items, not to files inside a folder.
    var canRemove: Bool { item != nil }
}

/// What a grid or table needs from the list that hosts it.
@MainActor
protocol ItemBrowserHost: AnyObject {
    var entries: [ItemListEntry] { get }
    func displayName(for url: URL) -> String
    func image(for entry: ItemListEntry) -> (image: NSImage, isPreview: Bool)
    /// A tile's line under the name: site, dimensions and size, or item count.
    func summary(for entry: ItemListEntry) -> String
    /// A row's line under the name: kind, then the same facts, or a link's address.
    func detail(for entry: ItemListEntry) -> String
    func browserSelectionDidChange()
    /// The browser scrolled or resized, so other entries may be on screen.
    func browserVisibleEntriesDidChange()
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
    /// Entries on screen, even partly; empty until the browser is first laid out.
    var visibleIndexes: IndexSet { get }
    /// Whether `visibleIndexes` describes the current entries. When it doesn't yet, the browser calls
    /// `browserVisibleEntriesDidChange` once it does.
    var knowsVisibleEntries: Bool { get }
    func scrollToEntry(at index: Int)
    func reload()
    /// Applies an incremental diff (`removed` in old indexes; `inserted` and `reloaded` in new indexes), falling back
    /// to `reload()` if the browser's current item count doesn't match `expectedOldCount`.
    func apply(removed: IndexSet, inserted: IndexSet, reloaded: IndexSet, expectedOldCount: Int)
    /// Updates the image and detail of visible entries without disturbing a rename in progress.
    func refresh(at indexes: IndexSet)
    /// The text field showing the name of the entry at `index`, scrolled into view, for renaming.
    func nameField(at index: Int) -> NSTextField?
    /// The entry's image frame in screen coordinates, for the Quick Look zoom.
    func imageFrameOnScreen(at index: Int) -> NSRect?
}

extension NSScrollView {
    /// What both browsers are as scroll views. `selector` is called on them whenever other content may come into view:
    /// scrolling, or resizing.
    func setUpAsBrowser(calling selector: Selector) {
        drawsBackground = false
        hasVerticalScroller = true
        autohidesScrollers = true
        scrollerStyle = .overlay
        automaticallyAdjustsContentInsets = false
        contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: 8, right: 0)
        contentView.postsBoundsChangedNotifications = true
        contentView.postsFrameChangedNotifications = true
        for name in [NSView.boundsDidChangeNotification, NSView.frameDidChangeNotification] {
            NotificationCenter.default.addObserver(self, selector: selector, name: name, object: contentView)
        }
    }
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
