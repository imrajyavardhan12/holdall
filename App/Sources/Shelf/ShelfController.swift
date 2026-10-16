import AppKit
import ShelfCore

/// Owns one shelf: its window, its items, and the security-scoped access those items need.
@MainActor
final class ShelfController {
    static let size = NSSize(width: 180, height: 180)
    /// Size with the item list open: three columns and three rows of tiles.
    static let expandedSize = NSSize(width: 340, height: 452)

    let id: UUID
    private(set) var items: [ShelfItem] = []

    /// Called once, after the shelf has closed.
    var onClose: ((ShelfController) -> Void)?

    private let panel: ShelfPanel
    private let shelfView: ShelfView
    private let ingestor: DropIngestor
    private let storage: ItemStorage
    private let preferences: Preferences
    private let thumbnails: ThumbnailProvider
    private let itemList: ItemListView
    /// Mouse monitors that collapse the item list on a click outside the shelf; empty while collapsed.
    private var outsideClickMonitors: [Any] = []
    private var accessTokens: [SecurityScopedAccess]
    private var isClosed = false
    private var pendingDeliveries = 0 {
        didSet { shelfView.isReceiving = pendingDeliveries > 0 }
    }

    init(
        id: UUID = UUID(),
        items: [ShelfItem] = [],
        accessTokens: [SecurityScopedAccess] = [],
        appearance: ShelfAppearance,
        ingestor: DropIngestor,
        storage: ItemStorage,
        preferences: Preferences,
        thumbnails: ThumbnailProvider
    ) {
        self.id = id
        self.ingestor = ingestor
        self.storage = storage
        self.preferences = preferences
        self.thumbnails = thumbnails
        self.accessTokens = accessTokens
        panel = ShelfPanel(contentRect: NSRect(origin: .zero, size: Self.size))
        itemList = ItemListView(thumbnails: thumbnails)
        itemList.mode = preferences.itemListMode
        shelfView = ShelfView(
            frame: NSRect(origin: .zero, size: Self.size), appearance: appearance, itemList: itemList)
        panel.contentView = shelfView
        panel.hasShadow = !shelfView.backdropDrawsOwnShadow
        shelfView.delegate = self
        itemList.delegate = self
        add(items)
    }

    #if DEBUG
        var debugShelfView: ShelfView? { shelfView }
        var debugItemList: ItemListView { itemList }
    #endif

    var appearance: ShelfAppearance {
        get { shelfView.appearanceStyle }
        set { shelfView.appearanceStyle = newValue }
    }

    /// Shows the shelf centered on `point` (global screen coordinates), kept fully on screen.
    func show(centeredAt point: CGPoint) {
        let screen = NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main
        var frame = NSRect(
            x: point.x - Self.size.width / 2,
            y: point.y - Self.size.height / 2,
            width: Self.size.width,
            height: Self.size.height
        )
        if let visible = screen?.visibleFrame {
            frame.origin.x = min(max(frame.minX, visible.minX), visible.maxX - frame.width)
            frame.origin.y = min(max(frame.minY, visible.minY), visible.maxY - frame.height)
        }
        panel.setFrame(frame, display: true)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
        }
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        let panel = self.panel
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            panel.animator().alphaValue = 0
        } completionHandler: {
            Task { @MainActor in
                panel.orderOut(nil)
                panel.contentView = nil
            }
        }
        stopWatchingOutsideClicks()
        itemList.reset()
        accessTokens.removeAll()
        onClose?(self)
    }

    // MARK: Item list

    var isExpanded: Bool { shelfView.isExpanded }

    /// Opens the item list, growing the shelf downward from its top edge.
    func expand() {
        guard !isClosed, !isExpanded, !items.isEmpty else { return }
        itemList.mode = preferences.itemListMode
        resizePanel(to: Self.expandedSize)
        shelfView.setExpanded(true, animated: !reducesMotion)
        panel.makeKey()
        itemList.focus()
        if preferences.collapsesItemListOnOutsideClick {
            watchOutsideClicks()
        }
    }

    /// Closes the item list and shrinks the shelf back to its pile.
    func collapse() {
        guard isExpanded else { return }
        stopWatchingOutsideClicks()
        shelfView.setExpanded(false, animated: !reducesMotion)
        resizePanel(to: Self.size)
    }

    private var reducesMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    private func resizePanel(to size: NSSize) {
        let visible = (panel.screen ?? NSScreen.main)?.visibleFrame ?? panel.frame
        let frame = PanelGeometry.resized(panel.frame, to: size, within: visible)
        guard !reducesMotion else {
            panel.setFrame(frame, display: true)
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.22
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            panel.animator().setFrame(frame, display: true)
        }
    }

    /// Clicks in other apps (global monitor) or on another shelf (local monitor) collapse the list.
    /// Clicks in this shelf, its context menus and the Quick Look panel it opened do not. Mouse monitors
    /// need no special permission (ADR 0003).
    private func watchOutsideClicks() {
        guard outsideClickMonitors.isEmpty else { return }
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let global = NSEvent.addGlobalMonitorForEvents(
            matching: mask,
            handler: { [weak self] _ in
                MainActor.assumeIsolated { self?.collapse() }
            })
        {
            outsideClickMonitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(
            matching: mask,
            handler: { [weak self] event in
                MainActor.assumeIsolated {
                    guard let self, let other = event.window as? ShelfPanel, other !== self.panel else { return }
                    self.collapse()
                }
                return event
            })
        {
            outsideClickMonitors.append(local)
        }
    }

    private func stopWatchingOutsideClicks() {
        outsideClickMonitors.forEach(NSEvent.removeMonitor)
        outsideClickMonitors.removeAll()
    }

    /// Removes items from the shelf. Their files stay where they are.
    private func remove(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        items.removeAll { ids.contains($0.id) }
        let remaining = Set(items.map(\.url.standardizedFileURL))
        accessTokens.removeAll { !remaining.contains($0.url.standardizedFileURL) }
        shelfView.setItems(items)
        if items.isEmpty {
            collapse()
        }
    }

    private func add(_ newItems: [ShelfItem]) {
        let existing = Set(items.map(\.url.standardizedFileURL))
        let fresh = newItems.filter { !existing.contains($0.url.standardizedFileURL) }
        guard !fresh.isEmpty else { return }
        items.append(contentsOf: fresh)
        shelfView.setItems(items)
        loadThumbnails(for: fresh)
    }

    /// Requests content previews; each appears as soon as it is ready.
    private func loadThumbnails(for newItems: [ShelfItem]) {
        let scale = panel.backingScaleFactor
        for item in newItems {
            Task { [weak self, thumbnails] in
                guard let image = await thumbnails.thumbnail(for: item.url, side: ShelfView.previewSide, scale: scale)
                else { return }
                self?.shelfView.setThumbnail(image, for: item.id)
            }
        }
    }
}

extension ShelfController: ShelfViewDelegate {
    func shelfView(_ view: ShelfView, acceptDropFrom pasteboard: NSPasteboard) -> Bool {
        ingest(from: pasteboard)
    }

    func shelfView(_ view: ShelfView, didEndDraggingItemsWith operation: NSDragOperation) {
        // Items that were moved or trashed are gone from their old location; the shelf is done.
        // Copies and links leave the originals in place, so the shelf stays for further use.
        if operation.contains(.move) || operation.contains(.delete) {
            close()
        }
    }

    func shelfViewDidRequestClose(_ view: ShelfView) {
        close()
    }

    func shelfViewDidRequestExpand(_ view: ShelfView) {
        expand()
    }
}

extension ShelfController: ItemListViewDelegate {
    func itemListView(_ view: ItemListView, removeItemsWithIDs ids: Set<UUID>) {
        remove(ids)
    }

    func itemListView(_ view: ItemListView, renameItemWithID id: UUID, to name: String) throws {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        let item = items[index]
        guard item.origin == .materialized else { throw FileRename.Failure.notOwned }
        let renamed = try storage.rename(item.url, to: name)
        items[index] = ShelfItem(id: item.id, url: renamed, origin: item.origin)
        shelfView.setItems(items)
    }

    func itemListView(_ view: ItemListView, didDragOutItemsWithIDs ids: Set<UUID>, operation: NSDragOperation) {
        remove(ids)
        // As with the pile: once everything has been moved away, the shelf has done its job.
        if items.isEmpty {
            close()
        }
    }

    func itemListView(_ view: ItemListView, didSwitchTo mode: ItemListMode) {
        preferences.itemListMode = mode
    }

    func itemListViewDidRequestCollapse(_ view: ItemListView) {
        collapse()
    }
}

extension ShelfController {
    /// Adds whatever the pasteboard holds. Returns `false` if it held nothing usable.
    @discardableResult
    func ingest(from pasteboard: NSPasteboard) -> Bool {
        let offeredTypes = (pasteboard.types ?? []).map(\.rawValue).joined(separator: ", ")
        guard let content = DroppedContent.read(from: pasteboard) else {
            Log.shelf.error("Drop had no usable content. Offered types: \(offeredTypes, privacy: .public)")
            return false
        }
        Log.shelf.notice(
            "Drop accepted as \(content.kind, privacy: .public). Offered types: \(offeredTypes, privacy: .public)")

        let ingestion = ingestor.ingest(content) { [weak self] delivered in
            guard let self else { return }
            pendingDeliveries -= 1
            add(delivered)
        }
        pendingDeliveries += ingestion.pendingCount
        add(ingestion.immediate)
        return true
    }
}

extension DroppedContent {
    /// Short, privacy-safe description for logs (no paths, URLs, or text).
    fileprivate var kind: String {
        switch self {
        case .files(let urls): "\(urls.count) file(s)"
        case .promises(let receivers, let fallback): "\(receivers.count) promise(s), fallback: \(fallback != nil)"
        case .image(let image): "inline \(image.type.identifier)"
        case .webLinks(let urls): "\(urls.count) web link(s)"
        case .text: "text"
        }
    }
}
