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
    private var clickRecognizer = ClickRecognizer()
    /// The frame before the item list opened and the one opening produced, to collapse back to.
    private var openedFrames: (from: NSRect, to: NSRect)?
    /// The frame the panel is animating to, while it is.
    private var animatingTo: NSRect?
    private var animationGeneration = 0
    private var accessTokens: [SecurityScopedAccess]
    /// The address (`LinkIdentity` key) of each link item, and of links still being fetched, so a shelf
    /// holds each link once.
    private var linkKeys: [UUID: String] = [:]
    private var pendingLinkKeys: Set<String> = []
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
        itemList.didDisappear()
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
        // Reopened while closing: start from where the panel is heading, not from a frame in between.
        let from = animatingTo ?? panel.frame
        let to = PanelGeometry.resized(from, to: Self.expandedSize, within: visibleFrame)
        openedFrames = (from, to)
        setPanelFrame(to)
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
        // Back to where the shelf was, even if opening had to push the list to stay on screen.
        // Mid-animation the frame is in between; where it is heading counts.
        let current = animatingTo ?? panel.frame
        let target =
            openedFrames.map { PanelGeometry.collapsed(current, to: Self.size, opened: $0, within: visibleFrame) }
            ?? PanelGeometry.resized(current, to: Self.size, within: visibleFrame)
        openedFrames = nil
        setPanelFrame(target)
    }

    private var reducesMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    private var visibleFrame: NSRect {
        (panel.screen ?? NSScreen.main)?.visibleFrame ?? panel.frame
    }

    private func setPanelFrame(_ frame: NSRect) {
        guard !reducesMotion else {
            panel.setFrame(frame, display: true)
            return
        }
        animatingTo = frame
        animationGeneration += 1
        let generation = animationGeneration
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.22
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            panel.animator().setFrame(frame, display: true)
        } completionHandler: { [weak self] in
            Task { @MainActor in
                // Only the latest animation clears it: an earlier one can end while a later one is running.
                guard let self, self.animationGeneration == generation else { return }
                self.animatingTo = nil
            }
        }
    }

    /// Clicks in other apps (global monitor) or on another shelf (local monitor) collapse the list.
    /// Clicks in this shelf, its context menus and the Quick Look panel it opened do not. A left press only
    /// counts once it is released in place (`ClickRecognizer`): a press that turns into a drag, such as
    /// dragging a file from Finder onto the open list, leaves it open. Mouse monitors need no special
    /// permission (ADR 0003).
    private func watchOutsideClicks() {
        guard outsideClickMonitors.isEmpty else { return }
        clickRecognizer.reset()
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseUp, .rightMouseDown, .otherMouseDown]
        if let global = NSEvent.addGlobalMonitorForEvents(
            matching: mask,
            handler: { [weak self] event in
                MainActor.assumeIsolated {
                    // Quick Look draws image and document previews in another process, so clicks on them
                    // arrive here as if they were outside.
                    let location = Self.screenLocation(of: event)
                    let isOutside = event.type == .leftMouseUp || !Self.isOverOwnWindow(location)
                    self?.outsideMouseEvent(event.type, at: location, isOutside: isOutside)
                }
            })
        {
            outsideClickMonitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(
            matching: mask,
            handler: { [weak self] event in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let isOtherShelf = (event.window as? ShelfPanel).map { $0 !== self.panel } ?? false
                    self.outsideMouseEvent(
                        event.type, at: Self.screenLocation(of: event),
                        isOutside: event.type == .leftMouseUp || isOtherShelf)
                }
                return event
            })
        {
            outsideClickMonitors.append(local)
        }
    }

    /// Collapses on a right or middle press outside, or on a left press outside that is released in place.
    /// A press inside (this shelf, its menus, Quick Look) cancels any pending one.
    private func outsideMouseEvent(_ type: NSEvent.EventType, at location: NSPoint, isOutside: Bool) {
        switch type {
        case .leftMouseDown:
            if isOutside {
                clickRecognizer.mouseDown(at: location)
            } else {
                clickRecognizer.reset()
            }
        case .leftMouseUp:
            if clickRecognizer.mouseUp(at: location) {
                collapse()
            }
        default:
            if isOutside {
                collapse()
            }
        }
    }

    /// Where `event` happened on screen. Taken from the event, not the pointer: a handler that runs late (the main
    /// thread was busy) would otherwise see a quick drag's press and release at the same place, as a click.
    static func screenLocation(of event: NSEvent) -> NSPoint {
        // Events for other apps (global monitors) carry no window: their location is already on screen.
        event.window.map { $0.convertPoint(toScreen: event.locationInWindow) } ?? event.locationInWindow
    }

    /// Whether the frontmost window at `point` (screen coordinates) is one of Holdall's: a shelf, the Quick Look
    /// panel or a menu. Asks the window server, so content drawn by other processes counts by its window.
    static func isOverOwnWindow(_ point: NSPoint) -> Bool {
        let number = NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0)
        return NSApp.windows.contains { $0.windowNumber == number && $0.isVisible }
    }

    private func stopWatchingOutsideClicks() {
        outsideClickMonitors.forEach(NSEvent.removeMonitor)
        outsideClickMonitors.removeAll()
    }

    /// Removes items from the shelf. Their files stay where they are.
    private func remove(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        items.removeAll { ids.contains($0.id) }
        linkKeys = linkKeys.filter { !ids.contains($0.key) }
        let remaining = Set(items.map(\.url.standardizedFileURL))
        accessTokens.removeAll { !remaining.contains($0.url.standardizedFileURL) }
        shelfView.setItems(items)
        if items.isEmpty {
            collapse()
        }
    }

    /// Adds items that aren't on the shelf yet. The same file, or a link to the same address, is pointed
    /// out instead of added twice.
    private func add(_ newItems: [ShelfItem]) {
        var itemForFile = Dictionary(items.map { ($0.url.standardizedFileURL, $0.id) }, uniquingKeysWith: { a, _ in a })
        var itemForLink = Dictionary(linkKeys.map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        var fresh: [ShelfItem] = []
        var alreadyHere: Set<UUID> = []
        for item in newItems {
            let file = item.url.standardizedFileURL
            let link = ShelfItem.linkAddress(of: item.url).map(LinkIdentity.key(for:))
            if let existing = itemForFile[file] ?? link.flatMap({ itemForLink[$0] }) {
                alreadyHere.insert(existing)
                continue
            }
            fresh.append(item)
            itemForFile[file] = item.id
            if let link {
                itemForLink[link] = item.id
                linkKeys[item.id] = link
            }
        }
        if !alreadyHere.isEmpty {
            pointOut(alreadyHere)
        }
        guard !fresh.isEmpty else { return }
        items.append(contentsOf: fresh)
        shelfView.setItems(items)
        loadThumbnails(for: fresh)
    }

    /// Shows that dropped items were already on the shelf: the list selects them, the pile says so.
    private func pointOut(_ ids: Set<UUID>) {
        Log.shelf.notice("Skipped \(ids.count, privacy: .public) item(s) already on the shelf")
        if isExpanded {
            itemList.reveal(itemIDs: ids, saying: "Already on this shelf")
        } else {
            shelfView.showNotice("Already on Shelf")
        }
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
        Log.shelf.notice(
            "Dragged \(ids.count, privacy: .public) item(s) out of the list (moved or trashed); \(self.items.count, privacy: .public) left"
        )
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

        if case .webLinks(let urls) = content {
            ingestLinks(urls)
            return true
        }
        let ingestion = ingestor.ingest(content) { [weak self] delivered in
            guard let self else { return }
            pendingDeliveries -= 1
            add(delivered)
        }
        pendingDeliveries += ingestion.pendingCount
        add(ingestion.immediate)
        return true
    }

    /// Links already on the shelf, or still being fetched for it, are pointed out rather than fetched again.
    private func ingestLinks(_ urls: [URL]) {
        let itemForLink = Dictionary(linkKeys.map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        let sorted = LinkIdentity.sort(urls, onShelf: itemForLink, loading: pendingLinkKeys)
        if sorted.hasRepeats {
            pointOut(sorted.alreadyOnShelf)
        }

        for (url, key) in sorted.fresh {
            pendingLinkKeys.insert(key)
            let ingestion = ingestor.ingest(.webLinks([url])) { [weak self] delivered in
                guard let self else { return }
                pendingLinkKeys.remove(key)
                pendingDeliveries -= 1
                add(delivered)
            }
            if ingestion.pendingCount == 0 {
                pendingLinkKeys.remove(key)
            }
            pendingDeliveries += ingestion.pendingCount
            add(ingestion.immediate)
        }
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
