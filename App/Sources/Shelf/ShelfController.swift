import AppKit
import ShelfCore

/// Owns one shelf: its window, its items, and the security-scoped access those items need.
@MainActor
final class ShelfController {
    static let size = NSSize(width: 180, height: 180)
    /// Size with the item list open: three columns and three rows of tiles.
    static let expandedSize = NSSize(width: 340, height: 452)

    let id: UUID
    private var contents: ShelfContents
    var items: [ShelfItem] { contents.items }
    var undoableURLs: [URL] { contents.undoableURLs }

    /// Called once, after the shelf has closed.
    var onClose: ((ShelfController) -> Void)?
    /// Called when shared files couldn't be kept.
    var onUnkept: (() -> Void)?
    /// Called when something a pinned shelf saves changed: its items, label or place on screen.
    var onChange: ((ShelfController) -> Void)?
    /// Called when the user pins (`true`) or unpins the shelf from its menu.
    var onPinChange: ((ShelfController, Bool) -> Void)?
    /// Called with items that arrived after the shelf closed (a file promise, a link preview), for whichever shelf now
    /// holds them: open again, pinned and hidden, or in Recent.
    var onLateItems: ((ShelfController, [ShelfItem]) -> Void)?
    /// File drops have been identified and their bookmarks made, or given up on.
    var onSavePrepared: ((ShelfController) -> Void)?
    /// Called as bookmarks arrive that the shelf's saved record doesn't have yet; `onSavePrepared` follows.
    var onBookmarks: ((ShelfController) -> Void)?
    /// Asked before the shelf closes; `false` keeps it open (it couldn't be saved: as hidden, pinned, or to Recent).
    var shouldClose: ((ShelfController) -> Bool)?
    /// Called when the user forgets the pinned items that were out of reach (`unavailableItemCount`).
    var onForgetUnavailable: ((ShelfController) -> Void)?
    /// Called when the user has moved the shelf and left it somewhere, undocked.
    var onMoved: ((ShelfController) -> Void)?
    /// Docked frames of other open shelves on `edge`, so docking along the same edge stacks instead of overlapping.
    var otherDockedFrames: ((ShelfController, EdgeDock.Edge) -> [CGRect])?
    var onMoveToNewShelf: ((ShelfContents) -> Void)?
    /// How many of a pinned shelf's items were out of reach when it showed; they stay pinned until forgotten.
    var unavailableItemCount = 0
    /// Whether the shelf is pinned (ADR 0010): closing it hides it, and moving its items away leaves it in place.
    var isPinned = false {
        didSet { shelfView.isPinned = isPinned }
    }
    /// Whether it can be pinned: not while the pinned shelves are unavailable (they failed to load).
    var canPin = true {
        didSet { shelfView.canPin = canPin }
    }

    /// The shelf's name and color.
    var label: ShelfLabel {
        get { shelfView.label }
        set {
            guard newValue != shelfView.label else { return }
            shelfView.label = newValue
            noteChange()
        }
    }

    private let panel: ShelfPanel
    private let shelfView: ShelfView
    private let ingestor: DropIngestor
    private let storage: ItemStorage
    private let preferences: Preferences
    private let thumbnails: ThumbnailProvider
    private let itemList: ItemListView
    /// Makes the bookmarks the shelf's items are saved with.
    private let bookmarkMaker: BookmarkMaker
    /// Bookmarks made ahead for the shelf's items, off the main thread, so that pinning or closing it doesn't have to
    /// make them all at once, nor read every item's name again each time a pinned shelf is saved: a thousand took most
    /// of a second, during which nothing answered. Pinning, closing and quitting wait for these results.
    var bookmarksMadeAhead: [UUID: ItemBookmark] { contents.bookmarks }
    /// Rounds of bookmarks still being made (`bookmarkAhead`). Saves wait for them, never for disk on the main thread.
    private var bookmarkingAhead: [UUID: Task<Void, Never>] = [:]
    private var identifyingDrops = 0
    /// Whether dropped files are on their way to the shelf, and not on it yet.
    var isIdentifyingDrops: Bool { identifyingDrops > 0 }
    var isChangingFiles: Bool { actions.isChangingFiles }
    var isPreparingSave: Bool { isIdentifyingDrops || (!items.isEmpty && !bookmarkingAhead.isEmpty) }
    var requests = ShelfRequests()
    /// Pictures being made for the pile, by item.
    private var pileLoads: [UUID: Task<Void, Never>] = [:]
    /// Mouse monitors that collapse the item list on a click outside the shelf; empty while collapsed.
    private var outsideClickMonitors: [Any] = []
    private var clickRecognizer = ClickRecognizer()
    /// The frame before the item list opened and the one opening produced, to collapse back to.
    private var openedFrames: (from: NSRect, to: NSRect)?
    /// The frame the panel is animating to, while it is.
    private var animatingTo: NSRect?
    private var animationGeneration = 0
    /// The edge the shelf is docked to, if it is (ADR 0009).
    private(set) var dockedEdge: EdgeDock.Edge?
    /// Whether the shelf may dock (a setting, ADR 0012). Turned off, a docked shelf slides out and stays out.
    var docksAtEdges: Bool {
        didSet {
            if !docksAtEdges { undock() }
        }
    }
    /// Whether a docked shelf is slid out, and when it should slide.
    private var reveal = DockReveal()
    /// The slide `reveal` last decided on, waiting for its delay.
    private var revealTask: Task<Void, Never>?
    /// While the user moves the shelf: where the panel was when the move began, the pointer's velocity, the
    /// displays for the fade on each step (read again on release), when the pointer last moved (event time), and
    /// whether letting go right now would dock it.
    private var move:
        (
            origin: NSPoint, velocity: DragVelocity, screens: [EdgeDock.Screen], lastMoved: TimeInterval,
            willDock: Bool
        )?
    /// Whether the slide `revealTask` waits for is out (`true`) or in.
    private var pendingSlide: Bool?
    private var screenObserver: NSObjectProtocol?
    private var displayObserver: NSObjectProtocol?
    private var pendingLinkKeys: Set<String> = []
    private(set) var isClosed = false
    private var pendingDeliveries = 0 {
        didSet { shelfView.isReceiving = pendingDeliveries > 0 }
    }
    /// Runs actions on the items (ADR 0021).
    private let actions: ActionRunner

    init(
        id: UUID = UUID(),
        contents: ShelfContents,
        label: ShelfLabel = ShelfLabel(),
        bookmarkMaker: BookmarkMaker,
        appearance: ShelfAppearance,
        docksAtEdges: Bool,
        ingestor: DropIngestor,
        storage: ItemStorage,
        preferences: Preferences,
        thumbnails: ThumbnailProvider,
        savedFolders: SavedFolders? = nil
    ) {
        self.id = id
        actions = ActionRunner(storage: storage, savedFolders: savedFolders)
        self.ingestor = ingestor
        self.storage = storage
        self.preferences = preferences
        self.thumbnails = thumbnails
        self.contents = contents
        self.bookmarkMaker = bookmarkMaker
        self.docksAtEdges = docksAtEdges
        panel = ShelfPanel(contentRect: NSRect(origin: .zero, size: Self.size))
        itemList = ItemListView(thumbnails: thumbnails)
        itemList.mode = preferences.itemListMode
        itemList.sort = preferences.itemListSort
        shelfView = ShelfView(
            frame: NSRect(origin: .zero, size: Self.size), appearance: appearance, itemList: itemList,
            pictures: thumbnails)
        panel.contentView = shelfView
        panel.hasShadow = !shelfView.backdropDrawsOwnShadow
        shelfView.label = label
        shelfView.delegate = self
        itemList.delegate = self
        if !items.isEmpty { itemsChanged(bookmarking: items) }
        configureActions()
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.screensDidChange() }
        }
        displayObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.shelfView.refreshAccessibilityDisplay() }
        }
    }

    #if DEBUG
        var debugShelfView: ShelfView? { shelfView }
        var debugItemList: ItemListView { itemList }
        var debugDockState: String {
            dockedEdge.map { "docked=\($0.rawValue) revealed=\(reveal.isOut)" } ?? "undocked"
        }
        func debugRemove(itemIDs: Set<UUID>) {
            remove(itemIDs, recordUndo: true)
        }
    #endif

    var appearance: ShelfAppearance {
        get { shelfView.appearanceStyle }
        set { shelfView.appearanceStyle = newValue }
    }

    /// Shows the shelf in `frame` (global screen coordinates), as `NewShelfPlacement` placed it.
    func show(in frame: NSRect) {
        present(frame)
    }

    /// Shows a pinned shelf where it was, docked again if it was (slid out instead, while docking is off). A place
    /// no display shows any more gives way to one that does (`EdgeDock.rearranged`).
    func show(at placement: PinnedShelf.Placement) {
        var frame = NSRect(x: placement.x, y: placement.y, width: Self.size.width, height: Self.size.height)
        var savedEdge = placement.dockedEdge
        if !docksAtEdges, let edge = savedEdge {
            if let screen = EdgeDock.screen(forDocked: frame, at: edge, screens: Self.screens) {
                frame = EdgeDock.revealedFrame(frame, at: edge, on: screen)
            }
            savedEdge = nil
        }
        switch EdgeDock.rearranged(frame, dockedTo: savedEdge, slidOut: false, screens: Self.screens) {
        case .stay:
            dockedEdge = savedEdge
        case .moveOnScreen(let moved):
            frame = moved
            dockedEdge = nil
        case .dock(let edge, let docked):
            frame = docked
            dockedEdge = edge
        }
        if dockedEdge != nil {
            reveal.didDock(inUse: false)
        }
        present(frame)
    }

    /// Where the shelf is, as a pinned shelf saves it: its origin with the list closed, tucked in when docked.
    var placement: PinnedShelf.Placement {
        let current = animatingTo ?? panel.frame
        var frame =
            isExpanded
            ? openedFrames.map { PanelGeometry.collapsed(current, to: Self.size, opened: $0, within: visibleFrame) }
                ?? PanelGeometry.resized(current, to: Self.size, within: visibleFrame)
            : current
        if let dockedEdge, let screen = dockScreen(for: frame) {
            frame = EdgeDock.dockedFrame(frame, at: dockedEdge, on: screen)
        }
        return PinnedShelf.Placement(x: frame.minX, y: frame.minY, dockedEdge: dockedEdge)
    }

    /// Brings an open shelf in front of the others.
    func bringToFront() {
        requests.show()
        panel.orderFrontRegardless()
    }

    private func present(_ frame: NSRect) {
        panel.setFrame(frame, display: true)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        shelfView.animateAppear()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
        }
    }

    func close() {
        guard !isClosed else { return }
        if actions.isRunning {
            actions.cancel()
            requests.closeAfter = .action
            return
        }
        shelfView.finishRenaming()
        guard shouldClose?(self) ?? true else { return }
        finishClose()
    }

    /// - Parameter isKept: Whether anything will save the shelf: its bookmarks are for nothing otherwise.
    func prepareForQuit(isKept: Bool) {
        shelfView.finishRenaming()
        if isKept { _ = needsBookmarksForSave() }
    }

    /// Ordinary close has saved this shelf; quit has made a single decision for every window.
    func finishClose() {
        if actions.isRunning { actions.cancel() }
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
        cancelSlide()
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
        }
        if let displayObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(displayObserver)
        }
        itemList.didDisappear()
        itemList.reset()
        // A picture waits as long as its file's volume doesn't answer: none is wanted any more.
        pileLoads.values.forEach { $0.cancel() }
        pileLoads = [:]
        // Saved (archived, or kept pinned) while the items are still within reach: a file reachable only through
        // these tokens can't be bookmarked once they are gone.
        onClose?(self)
        contents.close()
        // Nothing uses them any more, and other shelves' files on the same volumes wait behind them.
        bookmarkingAhead.values.forEach { $0.cancel() }
    }

    /// Tells the coordinator something a pinned shelf saves changed. Not once closed: the shelf as it was then
    /// would overwrite what has happened since (it may be showing again); late items go through `onLateItems`.
    private func noteChange() {
        guard !isClosed else { return }
        onChange?(self)
    }

    /// Adds items that arrived for this shelf after an earlier showing of it closed.
    func receive(_ items: [ShelfItem]) {
        add(items)
    }

    /// Adds what a shortcut passed, keeping the access that came with it (ADR 0018).
    func receive(_ delivery: ShortcutFiles.Delivery) {
        add(delivery.items, accessTokens: delivery.accessTokens)
    }

    // MARK: Item list

    var isExpanded: Bool { shelfView.isExpanded }

    /// Opens the item list, growing the shelf downward from its top edge.
    func expand() {
        guard !isClosed, !isExpanded, !items.isEmpty else { return }
        itemList.mode = preferences.itemListMode
        itemList.sort = preferences.itemListSort
        // Reopened while closing: start from where the panel is heading, not from a frame in between. A docked
        // shelf opens from where it shows slid out.
        var from = animatingTo ?? panel.frame
        if let dockedEdge, let screen = dockScreen(for: from) {
            from = EdgeDock.revealedFrame(from, at: dockedEdge, on: screen)
            reveal.didSlide(out: true)
            cancelSlide()
        }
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
        updateReveal()
    }

    private var reducesMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    private var visibleFrame: NSRect {
        (panel.screen ?? NSScreen.main)?.visibleFrame ?? panel.frame
    }

    /// Stops a frame animation where it is, so the user can take hold of the shelf.
    private func stopFrameAnimation() {
        guard animatingTo != nil else { return }
        animatingTo = nil
        animationGeneration += 1
        let panel = self.panel
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            panel.animator().setFrame(panel.frame, display: true)
        }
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

    // MARK: Docking

    static var screens: [EdgeDock.Screen] {
        NSScreen.screens.map { EdgeDock.Screen(frame: $0.frame, visibleFrame: $0.visibleFrame) }
    }

    private func dockScreen(for frame: NSRect) -> EdgeDock.Screen? {
        dockedEdge.flatMap { EdgeDock.screen(forDocked: frame, at: $0, screens: Self.screens) }
    }

    /// Where the shelf goes once the user lets go of it.
    private func place(_ placement: EdgeDock.Placement) {
        let wasDocked = dockedEdge
        switch placement {
        case .stay:
            dockedEdge = nil
        case .moveOnScreen(let frame):
            dockedEdge = nil
            setPanelFrame(frame)
        case .dock(let edge, var frame):
            if let screen = EdgeDock.screen(forDocked: frame, at: edge, screens: Self.screens) {
                let others = otherDockedFrames?(self, edge) ?? []
                frame = EdgeDock.avoidingOverlap(frame, on: screen, others: others)
            }
            dockedEdge = edge
            reveal.didDock(inUse: shelfView.isInUse)
            setPanelFrame(frame)
        }
        noteChange()
        if dockedEdge != wasDocked {
            Log.shelf.notice(
                "Shelf \(self.dockedEdge.map { "docked to the \($0.rawValue) edge" } ?? "undocked", privacy: .public)")
        }
    }

    /// Slides a docked shelf out and leaves it there, undocked, against the edge it was docked to.
    private func undock() {
        guard let edge = dockedEdge else { return }
        cancelSlide()
        let current = animatingTo ?? panel.frame
        // With its list open, it is slid out already, and closing the list returns it there.
        if !isExpanded, let screen = dockScreen(for: current) {
            setPanelFrame(EdgeDock.revealedFrame(current, at: edge, on: screen))
        }
        place(.stay)
    }

    /// Slides a docked shelf out while the user works with it (or its list is open), and back in shortly after.
    private func updateReveal() {
        endStaleMove()
        guard dockedEdge != nil, move == nil, !isClosed else { return }
        let out: Bool
        let delay: Duration
        switch reveal.update(inUse: shelfView.isInUse || isExpanded) {
        case .stay:
            cancelSlide()
            return
        case .slideOut(let after): (out, delay) = (true, after)
        case .tuckIn(let after): (out, delay) = (false, after)
        }
        // The same slide is already waiting: flickers of use (a drag passing over) don't postpone it.
        guard pendingSlide != out else { return }
        cancelSlide()
        pendingSlide = out
        revealTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, !Task.isCancelled else { return }
            pendingSlide = nil
            slide(out: out)
        }
    }

    private func cancelSlide() {
        revealTask?.cancel()
        revealTask = nil
        pendingSlide = nil
    }

    private func slide(out: Bool) {
        let current = animatingTo ?? panel.frame
        guard let edge = dockedEdge, let screen = dockScreen(for: current) else { return }
        reveal.didSlide(out: out)
        setPanelFrame(
            out
                ? EdgeDock.revealedFrame(current, at: edge, on: screen)
                : EdgeDock.dockedFrame(current, at: edge, on: screen))
    }

    /// Ends a move whose release never arrived (the system took over the mouse): the button is up and the pointer
    /// hasn't moved for a while, so no release is still on its way.
    private func endStaleMove() {
        let now = ProcessInfo.processInfo.systemUptime
        guard let move, NSEvent.pressedMouseButtons & 1 == 0, now - move.lastMoved > 0.5 else { return }
        shelfView.cancelMoving(at: now)
    }

    /// Keeps a docked shelf docked to the same edge of its display, and every shelf where it can be seen, when
    /// displays are added, removed or rearranged, or the Dock moves (`EdgeDock.rearranged`).
    private func screensDidChange() {
        endStaleMove()
        guard !isClosed else { return }
        let screens = Self.screens
        if move != nil {
            // Mid-move: the fade follows the new displays; the release reads them again.
            move?.screens = screens
            return
        }
        if isExpanded {
            // An open list that still fits stays open, though its edge may now lead to another display; its
            // frames to collapse back to no longer hold otherwise.
            if EdgeDock.placement(forReleased: panel.frame, velocityX: 0, screens: screens, allowsDocking: false)
                == .stay
            {
                if let dockedEdge, case .moveOnScreen = EdgeDock.redocked(panel.frame, at: dockedEdge, screens: screens)
                {
                    place(.stay)
                }
                return
            }
            collapse()
        }
        let current = animatingTo ?? panel.frame
        // A slide decided for the old displays no longer fits.
        cancelSlide()
        switch EdgeDock.rearranged(current, dockedTo: dockedEdge, slidOut: reveal.isOut, screens: screens) {
        case .stay:
            break
        case .moveOnScreen(let frame):
            place(.moveOnScreen(frame))
        case .dock(_, let frame):
            setPanelFrame(frame)
        }
        updateReveal()
        noteChange()
    }

    /// Points items at where their files are now, after an action moved them (ADR 0021). All at once: a move of a
    /// thousand items updates the shelf, its previews and its saved state once.
    private func replaceItems(_ moved: [(id: UUID, url: URL, origin: ShelfItem.Origin)]) {
        let replaced = contents.replace(moved)
        guard !replaced.isEmpty else { return }
        // A picture already shown can stay. One still loading needs to start again at the new location.
        for item in replaced { pileLoads.removeValue(forKey: item.id)?.cancel() }
        itemsChanged(bookmarking: replaced)
    }

    /// Closes without the items that can't be saved, once `save` has kept the others: until then they stay on the shelf.
    func closeAnyway(_ save: () -> Bool) {
        guard !isClosed else { return }
        // Something else began meanwhile. Close as usual, which asks again about what can't be saved by then.
        if actions.isRunning || isPreparingSave { return close() }
        shelfView.finishRenaming()
        if save() { finishClose() }
    }

    /// Shared files Holdall couldn't write: the app they came from may have deleted its copies already.
    /// The shelf stays to say so, whatever was waiting to close it.
    private func reportUnkept(_ count: Int) {
        requests.closeAfter = nil
        onUnkept?()
        NSSound.beep()
        let files = count == 1 ? "1 file" : "\(count) files"
        if isExpanded {
            itemList.showReport("Couldn’t keep \(files). The disk may be full.", isError: true)
        } else {
            shelfView.showNotice("Couldn’t keep \(files)")
        }
    }

    private func remove(_ ids: Set<UUID>, recordUndo: Bool = false) {
        let removedCount = contents.remove(ids, recordUndo: recordUndo)
        guard removedCount > 0 else { return }
        itemsChanged()
        if recordUndo {
            let plural = removedCount == 1 ? "1 item" : "\(removedCount) items"
            if isExpanded {
                itemList.showReport("Removed \(plural) · ⌘Z to undo", isError: false)
            } else {
                shelfView.showNotice("Removed \(removedCount) · ⌘Z")
            }
        }
    }

    /// Moves `ids` off this shelf onto a brand-new shelf, transferring their security-scoped tokens and warm bookmarks.
    private func moveToNewShelf(_ ids: Set<UUID>) {
        guard !isClosed else { return }
        let moved = contents.split(ids)
        guard !moved.items.isEmpty else { return }
        itemsChanged()
        onMoveToNewShelf?(moved)
        Haptics.confirm()
        if items.isEmpty, !isPinned {
            close()
        }
    }

    /// Restores the most recent user removal from this shelf (⌘Z).
    func undoLastRemoval() {
        guard !isClosed else { return }
        let restored = contents.undoRemoval()
        guard !restored.isEmpty else {
            NSSound.beep()
            return
        }
        itemsChanged(bookmarking: restored)
        let message = restored.count == 1 ? "Restored 1 item" : "Restored \(restored.count) items"
        if isExpanded {
            itemList.showReport(message, isError: false)
        } else {
            shelfView.showNotice(message)
        }
    }

    /// Pastes the clipboard's content onto this shelf (⌘V).
    func pasteFromClipboard() {
        guard !isClosed else { return }
        guard let content = DroppedContent.read(from: .general) else {
            NSSound.beep()
            return
        }
        ingest(content)
        shelfView.confirmDrop()
    }

    /// Docks the shelf toward `edge` (⌘← / ⌘→), or undocks if already docked on the opposite edge.
    func dock(toward edge: EdgeDock.Edge) {
        guard !isClosed, !isExpanded else { return }
        if let current = dockedEdge, current != edge {
            undock()
            Haptics.align()
            return
        }
        if dockedEdge == edge, !reveal.isOut {
            return
        }
        guard allowsDocking else {
            NSSound.beep()
            return
        }
        let currentFrame = animatingTo ?? panel.frame
        if case .dock(let resolvedEdge, let docked) = EdgeDock.docking(
            currentFrame, toward: edge, screens: Self.screens)
        {
            place(.dock(resolvedEdge, docked))
            Haptics.align()
        } else {
            NSSound.beep()
        }
    }

    /// Adds items that aren't on the shelf yet. The same file, or a link to the same address, is pointed
    /// out instead of added twice (`Duplicates`).
    private func add(_ newItems: [ShelfItem], accessTokens: [SecurityScopedAccess] = []) {
        if isClosed {
            onLateItems?(self, newItems)
            return
        }
        let sorted = contents.add(newItems, accessTokens: accessTokens)
        if !sorted.repeated.isEmpty { pointOut(sorted.repeated) }
        if !sorted.fresh.isEmpty { itemsChanged(bookmarking: sorted.fresh) }
    }

    private func itemsChanged(bookmarking changed: [ShelfItem] = []) {
        shelfView.setItems(items)
        updatePilePreviews()
        if items.isEmpty { collapse() }
        bookmarkAhead(changed)
        noteChange()
    }

    /// Retry missing and outdated bookmarks once on each explicit save, never in the completion callback.
    func needsBookmarksForSave() -> Bool {
        if !isPreparingSave, !requests.isWaitingForBookmarks {
            bookmarkAhead(items)
        }
        if isPreparingSave { shelfView.showNotice("Saving…") }
        return isPreparingSave
    }

    func reportMissingBookmark() {
        if isExpanded {
            itemList.showReport("Can’t save. Reconnect the file or remove it.", isError: true)
        } else {
            shelfView.showNotice("File unavailable")
        }
    }

    /// Reopened without items that couldn't be found: they are still in Recent. Shown for longer than other notices:
    /// it starts while the shelf is still appearing, and whoever misses it takes the files for lost.
    func reportUnavailable(_ count: Int) {
        shelfView.showNotice(count == 1 ? "1 file unavailable" : "\(count) files unavailable", for: .seconds(8))
    }

    /// Makes bookmarks while their files are within reach through this shelf's access.
    private func bookmarkAhead(_ newItems: [ShelfItem]) {
        // A bookmark made before a move is only a fallback.
        let missing = newItems.filter { bookmarksMadeAhead[$0.id]?.isCurrent(for: $0) != true }
        guard !missing.isEmpty else { return }
        let round = UUID()
        bookmarkingAhead[round] = Task { [weak self, bookmarkMaker] in
            _ = await bookmarkMaker.bookmarks(for: missing) { made in
                // Closed: it was saved with what it had, and its access is gone.
                guard let self, !self.isClosed else { return }
                self.contents.receiveBookmarks(made)
                self.onBookmarks?(self)
            }
            self?.finishedBookmarkingAhead(round)
        }
    }

    private func finishedBookmarkingAhead(_ round: UUID) {
        bookmarkingAhead[round] = nil
        if !isPreparingSave { onSavePrepared?(self) }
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

    /// Has pictures made for the items the pile shows and the one under them (content previews, or the files' own
    /// icons), each appearing as soon as it is ready, and lets go of the others (`PreviewKeeping`): a shelf of a thousand
    /// pictures shows four.
    private func updatePilePreviews() {
        // A closed shelf shows nothing: a picture started now would have no one to stop it.
        guard !isClosed else { return }
        let plan = PreviewKeeping.plan(
            wanted: PileLayout.previewedItems(of: items).map(\.id),
            held: shelfView.pictureIDs, loading: Set(pileLoads.keys))
        for id in plan.stop {
            pileLoads.removeValue(forKey: id)?.cancel()
        }
        shelfView.dropPictures(plan.drop)
        let scale = panel.backingScaleFactor
        for id in plan.load {
            guard let item = items.first(where: { $0.id == id }) else { continue }
            pileLoads[id] = Task { [weak self, thumbnails] in
                // Waits as long as the file's volume doesn't answer; the pile shows what it can meanwhile.
                let picture = await thumbnails.load(item.url, side: ShelfView.previewSide, scale: scale)
                guard let self, let picture, !Task.isCancelled else { return }
                pileLoads[id] = nil
                // A stand-in isn't held, so the next change asks again.
                if !picture.isStandIn {
                    shelfView.setPicture(picture, for: id)
                }
            }
        }
    }
}

extension ShelfController: ShelfViewDelegate {
    func shelfView(_ view: ShelfView, acceptDropFrom pasteboard: NSPasteboard) -> Bool {
        ingest(from: pasteboard)
    }

    func shelfView(_ view: ShelfView, didEndDraggingItemsWithIDs ids: Set<UUID>, operation: NSDragOperation) {
        // Items that were moved or trashed are gone from their old location; the shelf is done, unless it is
        // pinned, which stays for the next ones. Copies and links leave the originals in place, so the shelf stays
        // for further use.
        guard operation.contains(.move) || operation.contains(.delete) else { return }
        // Only what was dragged: items arriving meanwhile (a file promise) stay, on a pinned shelf or in Recent. The
        // dragged ones leave first, so a closing shelf doesn't remember files that were just moved away: their
        // bookmarks, made ahead, would follow them to wherever they went, the Trash included.
        remove(ids)
        if !isPinned {
            close()
        }
    }

    func shelfViewDidRequestClose(_ view: ShelfView) {
        close()
    }

    func shelfViewDidRequestExpand(_ view: ShelfView) {
        expand()
    }

    func shelfViewDidTogglePin(_ view: ShelfView) {
        guard isPinned || canPin else { return }
        onPinChange?(self, !isPinned)
    }

    func shelfViewDidRequestPaste(_ view: ShelfView) {
        pasteFromClipboard()
    }

    func shelfViewDidRequestUndo(_ view: ShelfView) {
        undoLastRemoval()
    }

    func shelfViewDidRequestCopyAll(_ view: ShelfView) {
        guard !items.isEmpty else {
            NSSound.beep()
            return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects(items.map { $0.url as NSURL })
        shelfView.showNotice(items.count == 1 ? "Copied 1 Item" : "Copied \(items.count) Items")
    }

    func shelfViewDidRequestQuickLook(_ view: ShelfView) {
        guard !items.isEmpty else { return }
        expand()
        itemList.quickLookSelection(nil)
    }

    func shelfViewDidRequestFilter(_ view: ShelfView) {
        guard !items.isEmpty else { return }
        expand()
        itemList.openFilter()
    }

    func shelfView(_ view: ShelfView, didRequestDock edge: EdgeDock.Edge) {
        dock(toward: edge)
    }

    func shelfViewDidBeginMoving(_ view: ShelfView, time: TimeInterval) {
        stopFrameAnimation()
        cancelSlide()
        var velocity = DragVelocity()
        velocity.add(.zero, at: time)
        move = (panel.frame.origin, velocity, Self.screens, time, false)
    }

    func shelfView(_ view: ShelfView, didMoveBy translation: CGVector, time: TimeInterval) {
        guard var move else { return }
        move.velocity.add(CGPoint(x: translation.dx, y: translation.dy), at: time)
        move.lastMoved = time
        panel.setFrameOrigin(NSPoint(x: move.origin.x + translation.dx, y: move.origin.y + translation.dy))
        // Smoothly fades the shelf and gives a light haptic tap when crossing into the docking edge.
        let docks =
            EdgeDock.dockingEdge(
                for: panel.frame, screens: move.screens, dockedTo: dockedEdge, allowsDocking: allowsDocking) != nil
        if docks != move.willDock {
            move.willDock = docks
            if docks { Haptics.align() }
            let alpha: CGFloat = docks ? 0.6 : 1
            if reducesMotion {
                panel.alphaValue = alpha
            } else {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.14
                    panel.animator().alphaValue = alpha
                }
            }
        }
        self.move = move
    }

    func shelfView(_ view: ShelfView, didEndMovingAt time: TimeInterval, freely: Bool) {
        guard let move else { return }
        self.move = nil
        if panel.alphaValue != 1 {
            if reducesMotion {
                panel.alphaValue = 1
            } else {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.14
                    panel.animator().alphaValue = 1
                }
            }
        }
        let screens = Self.screens
        // Command leaves a shelf where it is, but not with its list open, which would then be out of reach.
        place(
            freely && !isExpanded
                ? EdgeDock.freePlacement(for: panel.frame, screens: screens)
                : EdgeDock.placement(
                    forReleased: panel.frame, velocityX: move.velocity.velocity(at: time).dx, screens: screens,
                    dockedTo: dockedEdge, allowsDocking: allowsDocking))
        if dockedEdge == nil {
            onMoved?(self)
        }
    }

    /// Docking is off while the item list is open, and while the setting is.
    private var allowsDocking: Bool { docksAtEdges && !isExpanded }

    func shelfViewDidChangeInUse(_ view: ShelfView) {
        updateReveal()
    }

    func shelfViewDidRequestActions(_ view: ShelfView) {
        showActions()
    }

    func shelfViewMenu(_ view: ShelfView) -> NSMenu? {
        let menu = NSMenu()
        if let actions = actionsMenu() {
            menu.addItem(actions)
            menu.addItem(.separator())
        }
        menu.addItem(ActionMenuItem("Rename Shelf…") { [weak self] in self?.beginRenaming() })
        let colors = NSMenu()
        let none = ActionMenuItem("None") { [weak self] in self?.setColor(nil) }
        none.state = label.color == nil ? .on : .off
        colors.addItem(none)
        colors.addItem(.separator())
        for color in ShelfColor.allCases {
            let item = ActionMenuItem(color.title) { [weak self] in self?.setColor(color) }
            item.image = Self.swatch(for: color)
            item.state = label.color == color ? .on : .off
            colors.addItem(item)
        }
        let colorItem = NSMenuItem(title: "Color", action: nil, keyEquivalent: "")
        colorItem.submenu = colors
        menu.addItem(colorItem)
        menu.addItem(.separator())
        let pin = ActionMenuItem(isPinned ? "Unpin Shelf" : "Pin Shelf", enabled: isPinned || canPin) {
            [weak self] in
            guard let self else { return }
            onPinChange?(self, !isPinned)
        }
        pin.toolTip = isPinned ? nil : "Keep this shelf, with its items, until you unpin it"
        menu.addItem(pin)
        if isPinned, let scheme = LinkReceiver.scheme {
            let copyLink = ActionMenuItem("Copy Link") { [id] in
                Self.copy(ShelfLink.showing(id, scheme: scheme))
            }
            copyLink.toolTip = "A link that shows this shelf from other apps, even after it is renamed"
            menu.addItem(copyLink)
        }
        if isPinned, unavailableItemCount > 0 {
            let forget = ActionMenuItem("Forget \(unavailableItemCount) Unavailable Item(s)") { [weak self] in
                guard let self else { return }
                onForgetUnavailable?(self)
            }
            forget.toolTip = "Items whose files couldn't be reached (deleted, or on a drive that isn't connected)"
            menu.addItem(forget)
        }
        menu.addItem(.separator())
        menu.addItem(ActionMenuItem(isPinned ? "Hide Shelf" : "Close Shelf") { [weak self] in self?.close() })
        return menu
    }

    // MARK: Actions (ADR 0021)

    private func configureActions() {
        actions.addItems = { [weak self] items in self?.add(items) }
        actions.removeItems = { [weak self] ids in
            guard let self else { return }
            remove(ids)
            if items.isEmpty, !isPinned { close() }
        }
        actions.replaceItems = { [weak self] moved in self?.replaceItems(moved) }
        actions.onActivity = { [weak self] message in
            guard let self else { return }
            itemList.setActivity(message)
            guard message == nil else { return }
            if requests.closeAfter == .action {
                requests.closeAfter = nil
                close()
            }
            // A failed or stopped move may finish without starting any new bookmark reads.
            if !isClosed, !isPreparingSave { onSavePrepared?(self) }
        }
        actions.isShelfOpen = { [weak self] in self?.isClosed == false }
        actions.onReport = { [weak self] message, isError in
            guard let self, !isClosed else { return }
            if isExpanded {
                itemList.showReport(message, isError: isError)
            } else {
                shelfView.showNotice(message)
            }
        }
    }

    /// The pile's Actions submenu: for every item. Quick Look, Rename and Remove belong to the open list.
    private func actionsMenu() -> NSMenuItem? {
        let targets = items.map { ActionRunner.Target(url: $0.url, item: $0) }
        let choices = actions.choices(for: targets).filter {
            ![.quickLook, .rename, .moveToNewShelf, .removeFromShelf].contains($0.action)
        }
        guard !choices.isEmpty else { return nil }
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        for choice in choices {
            let item = ActionMenuItem(choice.title, enabled: choice.isEnabled) { [weak self] in
                guard let self else { return }
                actions.run(choice.action, on: items.map { ActionRunner.Target(url: $0.url, item: $0) })
            }
            item.toolTip = choice.refusal
            submenu.addItem(item)
        }
        let parent = NSMenuItem(title: "Actions for All Items", action: nil, keyEquivalent: "")
        parent.submenu = submenu
        return parent
    }

    /// ⌘K on the pile: the list opens with the palette, for every item.
    func showActions() {
        guard !isClosed, !items.isEmpty else { return }
        if !isExpanded { expand() }
        itemList.showActions()
    }

    #if DEBUG
        var debugActions: ActionRunner { actions }
    #endif

    /// Puts a link on the clipboard as a link, and as text for apps that only paste text.
    private static func copy(_ link: URL) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.declareTypes([.URL, .string], owner: nil)
        (link as NSURL).write(to: pasteboard)
        pasteboard.setString(link.absoluteString, forType: .string)
    }

    private func beginRenaming() {
        let began = shelfView.beginRenaming { [weak self] name in
            guard let self else { return }
            label = label.renamed(name)
        }
        if !began {
            NSSound.beep()
        }
    }

    private func setColor(_ color: ShelfColor?) {
        var label = self.label
        label.color = color
        self.label = label
    }

    /// A dot of the color, for menus.
    static func swatch(for color: ShelfColor) -> NSImage {
        let image = NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
            ShelfView.color(for: color).setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
            return true
        }
        image.accessibilityDescription = color.title
        return image
    }
}

extension ShelfController: ItemListViewDelegate {
    func itemListView(_ view: ItemListView, removeItemsWithIDs ids: Set<UUID>) {
        remove(ids, recordUndo: true)
    }

    func itemListView(_ view: ItemListView, moveItemsToNewShelf ids: Set<UUID>) {
        moveToNewShelf(ids)
    }

    func itemListView(_ view: ItemListView, renameItemWithID id: UUID, to name: String) throws {
        guard let item = items.first(where: { $0.id == id }) else { return }
        guard item.origin == .materialized else { throw FileRename.Failure.notOwned }
        let renamed = try storage.rename(item.url, to: name)
        replaceItems([(id, renamed, item.origin)])
    }

    func itemListView(_ view: ItemListView, didDragOutItemsWithIDs ids: Set<UUID>, operation: NSDragOperation) {
        remove(ids)
        Log.shelf.notice(
            "Dragged \(ids.count, privacy: .public) item(s) out of the list (moved or trashed); \(self.items.count, privacy: .public) left"
        )
        // As with the pile: once everything has been moved away, the shelf has done its job, unless it is pinned.
        if items.isEmpty, !isPinned {
            close()
        }
    }

    func itemListView(_ view: ItemListView, didSwitchTo mode: ItemListMode) {
        preferences.itemListMode = mode
    }

    func itemListView(_ view: ItemListView, didSwitchSortTo sort: ItemSort) {
        preferences.itemListSort = sort
    }

    func itemListViewDidRequestCollapse(_ view: ItemListView) {
        collapse()
    }

    func itemListView(_ view: ItemListView, actionChoicesFor entries: [ItemListEntry]) -> [ActionRunner.Choice] {
        actions.choices(for: entries.map { ActionRunner.Target(url: $0.url, item: $0.item) })
    }

    func itemListView(_ view: ItemListView, run action: ShelfAction, on entries: [ItemListEntry]) {
        actions.run(action, on: entries.map { ActionRunner.Target(url: $0.url, item: $0.item) })
    }

    func itemListViewStopAction(_ view: ItemListView) -> Bool {
        actions.cancel()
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
        ingest(content)
        return true
    }

    /// Adds content read already (from the clipboard, `ShelfCoordinator.openShelfFromClipboard`).
    func ingest(_ content: DroppedContent) {
        if case .webLinks(let urls) = content {
            ingestLinks(urls)
            return
        }
        // Held strongly until it settles (promises and link previews have deadlines): a shelf closed meanwhile then
        // passes what arrives on through `onLateItems`, rather than drop it.
        // Mixed file drops and copies are already in hand. Wait for them to be identified or written before saving,
        // but don't wait for promises from another app. Quit skips previews through the shared ingestor.
        let isFileDrop: Bool
        var copyCount = 0
        switch content {
        case .files: isFileDrop = true
        case .copies(let files): (isFileDrop, copyCount) = (true, files.count)
        default: isFileDrop = false
        }
        let ingestion = ingestor.ingest(content) { [self, copyCount] delivered, settles in
            if settles { pendingDeliveries -= 1 }
            add(delivered)
            if delivered.count < copyCount { reportUnkept(copyCount - delivered.count) }
            if isFileDrop, settles {
                identifyingDrops -= 1
                if !isPreparingSave { onSavePrepared?(self) }
            }
        }
        if isFileDrop { identifyingDrops += ingestion.pendingCount }
        pendingDeliveries += ingestion.pendingCount
        add(ingestion.immediate)
    }

    /// Links already on the shelf, or still being fetched for it, are pointed out rather than fetched again.
    private func ingestLinks(_ urls: [URL]) {
        let sorted = LinkIdentity.sort(urls, onShelf: contents.links, loading: pendingLinkKeys)
        if sorted.hasRepeats {
            pointOut(sorted.alreadyOnShelf)
        }

        for (url, key) in sorted.fresh {
            pendingLinkKeys.insert(key)
            // Held strongly until it settles, as in `ingest`.
            let ingestion = ingestor.ingest(.webLinks([url])) { [self] delivered, settles in
                pendingLinkKeys.remove(key)
                if settles { pendingDeliveries -= 1 }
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
    var kind: String {
        switch self {
        case .files(let urls): "\(urls.count) file(s)"
        case .copies(let files): "\(files.count) copied file(s)"
        case .promises(let receivers, let fallback): "\(receivers.count) promise(s), fallback: \(fallback != nil)"
        case .image(let image): "inline \(image.type.identifier)"
        case .webLinks(let urls): "\(urls.count) web link(s)"
        case .text: "text"
        }
    }
}

extension ShelfColor {
    var title: String { rawValue.capitalized }
}

/// A menu item that runs a closure, for menus built by types that aren't Objective-C objects.
@MainActor
final class ActionMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, enabled: Bool = true, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: enabled ? #selector(runHandler) : nil, keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    @objc private func runHandler() {
        handler()
    }
}
