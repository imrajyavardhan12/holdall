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
    /// Called when something a pinned shelf saves changed: its items, label or place on screen.
    var onChange: ((ShelfController) -> Void)?
    /// Called when the user pins (`true`) or unpins the shelf from its menu.
    var onPinChange: ((ShelfController, Bool) -> Void)?
    /// Called with items that arrived after the shelf closed (a file promise, a link preview), for whichever shelf now
    /// holds them: open again, pinned and hidden, or in Recent.
    var onLateItems: ((ShelfController, [ShelfItem]) -> Void)?
    /// Called when the bookmarks being made ahead are all made, or given up on.
    var onBookmarksMadeAhead: ((ShelfController) -> Void)?
    /// Asked before the shelf closes; `false` keeps it open (it couldn't be saved: as hidden, pinned, or to Recent).
    var shouldClose: ((ShelfController) -> Bool)?
    /// Called when the user forgets the pinned items that were out of reach (`unavailableItemCount`).
    var onForgetUnavailable: ((ShelfController) -> Void)?
    /// Called when the user has moved the shelf and left it somewhere, undocked.
    var onMoved: ((ShelfController) -> Void)?
    /// Docked frames of other open shelves on `edge`, so docking along the same edge stacks instead of overlapping.
    var otherDockedFrames: ((ShelfController, EdgeDock.Edge) -> [CGRect])?
    /// Splits the given items (with their security-scoped tokens, warm bookmarks, and known link keys) onto a new shelf.
    var onMoveToNewShelf:
        ((ShelfController, [ShelfItem], [SecurityScopedAccess], [UUID: ItemBookmark], [String: UUID]) -> Void)?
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
    /// How the shelf's items are bookmarked when it is saved, or `nil` when nothing saves shelves.
    private let bookmarkPolicy: BookmarkPolicy?
    /// Bookmarks made ahead for the shelf's items, off the main thread, so that pinning or closing it doesn't have to
    /// make them all at once, nor read every item's name again each time a pinned shelf is saved: a thousand took most
    /// of a second, during which nothing answered. Whatever isn't here yet when the shelf is saved is bookmarked
    /// then, as before.
    private(set) var bookmarksMadeAhead: [UUID: ItemBookmark] = [:]
    /// Bookmark batches still being made (`bookmarkAhead`). A pinned shelf's save waits for them.
    private var bookmarkingAhead = 0
    var isBookmarkingAhead: Bool { bookmarkingAhead > 0 }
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
    private var accessTokens: [SecurityScopedAccess]
    /// Access tokens held for items removed by the user while they stay undoable (⌘Z); released on close.
    private var undoAccessTokens: [SecurityScopedAccess] = []
    private var removedLinkKeys: [UUID: String] = [:]
    private var removalHistory = RemovalHistory()
    /// The address (`LinkIdentity` key) of each link item, and of links still being fetched, so a shelf
    /// holds each link once.
    private var itemForLink: [String: UUID] = [:]
    private var pendingLinkKeys: Set<String> = []
    private(set) var isClosed = false
    private var pendingDeliveries = 0 {
        didSet { shelfView.isReceiving = pendingDeliveries > 0 }
    }
    /// Runs actions on the items (ADR 0021).
    private let actions: ActionRunner
    /// Closing waits for an action that changes files to stop, so the shelf is saved with where its items went.
    private var closesWhenActionEnds = false

    init(
        id: UUID = UUID(),
        items: [ShelfItem] = [],
        accessTokens: [SecurityScopedAccess] = [],
        bookmarks: [UUID: ItemBookmark] = [:],
        knownLinks: [String: UUID] = [:],
        preDeduplicated: Bool = false,
        label: ShelfLabel = ShelfLabel(),
        bookmarkPolicy: BookmarkPolicy?,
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
        self.accessTokens = accessTokens
        bookmarksMadeAhead = bookmarks
        self.bookmarkPolicy = bookmarkPolicy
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
        if preDeduplicated {
            self.items = items
            self.itemForLink = knownLinks
            shelfView.setItems(self.items)
            updatePilePreviews()
            bookmarkAhead(self.items)
        } else {
            add(items)
        }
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

    /// Closes the shelf. An action running is stopped first: compressing at once; copies, moves and the Trash after
    /// the item they're on, the shelf closing once they have, so it's saved with where its items went. Quitting
    /// can't wait, so a move then may leave an item saved where it was.
    func close(waitingForActions: Bool = true) {
        guard !isClosed else { return }
        if actions.isRunning {
            actions.cancel()
            if waitingForActions {
                closesWhenActionEnds = true
                return
            }
        }
        // A name being typed is kept, and saved with the rest.
        shelfView.finishRenaming()
        guard shouldClose?(self) ?? true else { return }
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
        accessTokens.removeAll()
        undoAccessTokens.removeAll()
        removedLinkKeys.removeAll()
        removalHistory.removeAll()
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
        accessTokens += delivery.accessTokens
        add(delivery.items)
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
        let newPlaces = Dictionary(moved.map { ($0.id, ($0.url, $0.origin)) }, uniquingKeysWith: { first, _ in first })
        var oldPaths: Set<String> = []
        var replaced: [ShelfItem] = []
        for index in items.indices {
            let item = items[index]
            guard let (url, origin) = newPlaces[item.id] else { continue }
            oldPaths.insert(item.url.path)
            items[index] = ShelfItem(id: item.id, url: url, origin: origin, linkKey: item.linkKey)
            replaced.append(items[index])
            // A picture shown already is of the same file, so it stays. One still loading reads where the file was,
            // and would find nothing: it starts again.
            pileLoads.removeValue(forKey: item.id)?.cancel()
        }
        guard !replaced.isEmpty else { return }
        // Access held for where they were is no use now: where they are is reached through the destination's. Paths
        // compared as spelled (standardizing asks the disk); a token spelled otherwise is let go when the shelf closes.
        if !accessTokens.isEmpty {
            accessTokens.removeAll { oldPaths.contains($0.fileURL.path) }
        }
        // Their bookmarks follow the files, made through the destination folder's access.
        bookmarkAhead(replaced)
        shelfView.setItems(items)
        updatePilePreviews()
        noteChange()
    }

    /// File URLs still held in undo history (⌘Z), so storage cleanup keeps materialized items while undoable.
    var undoableURLs: [URL] { removalHistory.referencedURLs }

    /// Removes items from the shelf. Their files stay where they are.
    /// - Parameter recordUndo: `true` for user-initiated removals ("Remove from Shelf", Delete), so ⌘Z can put them
    ///   back along with their security-scoped access; `false` when items were moved away or trashed.
    private func remove(_ ids: Set<UUID>, recordUndo: Bool = false) {
        guard !ids.isEmpty else { return }
        let removedCount = items.count { ids.contains($0.id) }
        guard removedCount > 0 else { return }
        if recordUndo {
            let evicted = removalHistory.record(removing: ids, from: items)
            for (key, id) in itemForLink where ids.contains(id) {
                removedLinkKeys[id] = key
            }
            if !evicted.isEmpty {
                for entry in evicted {
                    removedLinkKeys[entry.item.id] = nil
                }
                pruneUnusedUndoTokens()
            }
        }
        items.removeAll { ids.contains($0.id) }
        for id in ids {
            bookmarksMadeAhead[id] = nil
        }
        itemForLink = itemForLink.filter { !ids.contains($0.value) }
        // Lexical path comparison: standardizing touches the disk and hangs on unresponsive volumes (ADR 0022).
        if !accessTokens.isEmpty {
            let remaining = Set(items.map { Duplicates.comparablePath(of: $0.url) })
            if recordUndo {
                let removedTokens = accessTokens.filter {
                    !remaining.contains(Duplicates.comparablePath(of: $0.fileURL))
                }
                undoAccessTokens.append(contentsOf: removedTokens)
            }
            accessTokens.removeAll { !remaining.contains(Duplicates.comparablePath(of: $0.fileURL)) }
        }
        shelfView.setItems(items)
        // Items from under those removed come to the front.
        updatePilePreviews()
        if items.isEmpty {
            collapse()
        }
        noteChange()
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
        let movedItems = items.filter { ids.contains($0.id) }
        guard !movedItems.isEmpty else { return }
        let movedPaths = Set(movedItems.map { Duplicates.comparablePath(of: $0.url) })
        let movedTokens = accessTokens.filter { movedPaths.contains(Duplicates.comparablePath(of: $0.fileURL)) }
        var movedBookmarks: [UUID: ItemBookmark] = [:]
        for item in movedItems {
            if let bookmark = bookmarksMadeAhead[item.id] {
                movedBookmarks[item.id] = bookmark
            }
        }
        let movedLinks = itemForLink.filter { ids.contains($0.value) }
        remove(ids, recordUndo: false)
        onMoveToNewShelf?(self, movedItems, movedTokens, movedBookmarks, movedLinks)
        Haptics.confirm()
        if items.isEmpty, !isPinned {
            close()
        }
    }

    /// Drops undo access tokens no longer referenced by any item remaining in `removalHistory`.
    private func pruneUnusedUndoTokens() {
        guard !undoAccessTokens.isEmpty else { return }
        let keptPaths = Set(removalHistory.referencedURLs.map { Duplicates.comparablePath(of: $0) })
        undoAccessTokens.removeAll { !keptPaths.contains(Duplicates.comparablePath(of: $0.fileURL)) }
    }

    /// Restores the most recent user removal from this shelf (⌘Z).
    func undoLastRemoval() {
        guard !isClosed else { return }
        while let batch = removalHistory.pop() {
            // Skip any link whose address is already back on the shelf under another file/identity.
            let eligible = batch.filter { entry in
                guard let key = removedLinkKeys[entry.item.id] else { return true }
                return itemForLink[key] == nil
            }
            let outcome = RemovalHistory.restore(eligible, into: items)
            let restoredIDs = Set(outcome.restored.map(\.id))
            for entry in batch where !restoredIDs.contains(entry.item.id) {
                removedLinkKeys.removeValue(forKey: entry.item.id)
            }
            guard !outcome.restored.isEmpty else {
                pruneUnusedUndoTokens()
                continue
            }
            items = outcome.items
            let restoredPaths = Set(outcome.restored.map { Duplicates.comparablePath(of: $0.url) })
            if !undoAccessTokens.isEmpty {
                let returning = undoAccessTokens.filter {
                    restoredPaths.contains(Duplicates.comparablePath(of: $0.fileURL))
                }
                accessTokens.append(contentsOf: returning)
                undoAccessTokens.removeAll { restoredPaths.contains(Duplicates.comparablePath(of: $0.fileURL)) }
            }
            pruneUnusedUndoTokens()
            for restored in outcome.restored {
                if let key = removedLinkKeys.removeValue(forKey: restored.id) {
                    itemForLink[key] = restored.id
                }
            }
            shelfView.setItems(items)
            updatePilePreviews()
            bookmarkAhead(outcome.restored)
            noteChange()
            let count = outcome.restored.count
            let message = count == 1 ? "Restored 1 item" : "Restored \(count) items"
            if isExpanded {
                itemList.showReport(message, isError: false)
            } else {
                shelfView.showNotice(message)
            }
            return
        }
        NSSound.beep()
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
    private func add(_ newItems: [ShelfItem]) {
        if isClosed {
            onLateItems?(self, newItems)
            return
        }
        let sorted = Duplicates.sort(newItems, onShelf: items, links: itemForLink)
        if !sorted.repeated.isEmpty {
            pointOut(sorted.repeated)
        }
        guard !sorted.fresh.isEmpty else { return }
        itemForLink.merge(sorted.links) { existing, _ in existing }
        items.append(contentsOf: sorted.fresh)
        shelfView.setItems(items)
        updatePilePreviews()
        bookmarkAhead(sorted.fresh)
        noteChange()
    }

    /// Items bookmarked at a time, so that a shelf saved while a large drop is still being bookmarked finds most of
    /// it done, and each turn in `BlockingIO`'s line is short.
    private static let bookmarkBatch = 100
    /// How long a batch may take; on the startup disk one takes about a tenth of a second.
    private static let bookmarkDeadline: Duration = .seconds(20)

    /// Makes `newItems`' bookmarks off the main thread (`bookmarksMadeAhead`), while their files are within reach
    /// through this shelf's access. One that can't be made is left for the save to try.
    private func bookmarkAhead(_ newItems: [ShelfItem]) {
        // One made where the item no longer is (renamed) would have its name read again at every save.
        let missing = newItems.filter { bookmarksMadeAhead[$0.id]?.url != $0.url }
        guard let policy = bookmarkPolicy, !missing.isEmpty else { return }
        bookmarkingAhead += 1
        Task { [weak self] in
            defer { self?.finishedBookmarkingAhead() }
            for start in stride(from: 0, to: missing.count, by: Self.bookmarkBatch) {
                let batch = Array(missing[start..<min(start + Self.bookmarkBatch, missing.count)])
                // A drive that doesn't answer: the rest is left for the save, rather than taking turn after turn.
                guard
                    let made = try? await BlockingIO.fileSystem.run(
                        until: .now + Self.bookmarkDeadline,
                        { ArchivedShelf.Item.bookmarks(for: batch, policy: policy) })
                else { return }
                // Closed: it was saved with what it had, and its access is gone.
                guard let self, !isClosed else { return }
                bookmarksMadeAhead.merge(ItemBookmark.current(made, for: items)) { _, new in new }
            }
        }
    }

    private func finishedBookmarkingAhead() {
        bookmarkingAhead -= 1
        if bookmarkingAhead == 0 { onBookmarksMadeAhead?(self) }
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
            if message == nil, closesWhenActionEnds {
                closesWhenActionEnds = false
                close()
            }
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
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        let item = items[index]
        guard item.origin == .materialized else { throw FileRename.Failure.notOwned }
        let renamed = try storage.rename(item.url, to: name)
        items[index] = ShelfItem(id: item.id, url: renamed, origin: item.origin, linkKey: item.linkKey)
        // Its bookmark follows the file; its name is read again, off the main thread.
        bookmarkAhead([items[index]])
        shelfView.setItems(items)
        noteChange()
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
        let ingestion = ingestor.ingest(content) { [self] delivered, settles in
            if settles { pendingDeliveries -= 1 }
            add(delivered)
        }
        pendingDeliveries += ingestion.pendingCount
        add(ingestion.immediate)
    }

    /// Links already on the shelf, or still being fetched for it, are pointed out rather than fetched again.
    private func ingestLinks(_ urls: [URL]) {
        let sorted = LinkIdentity.sort(urls, onShelf: itemForLink, loading: pendingLinkKeys)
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
