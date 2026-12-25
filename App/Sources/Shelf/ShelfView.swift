import AppKit
import ShelfCore

@MainActor
protocol ShelfViewDelegate: AnyObject {
    /// Returns whether the drop was accepted.
    func shelfView(_ view: ShelfView, acceptDropFrom pasteboard: NSPasteboard) -> Bool
    /// A drag of the pile's items ended; `ids` are the items it carried.
    func shelfView(_ view: ShelfView, didEndDraggingItemsWithIDs ids: Set<UUID>, operation: NSDragOperation)
    func shelfViewDidRequestClose(_ view: ShelfView)
    func shelfViewDidRequestExpand(_ view: ShelfView)
    /// The pin button on the collapsed shelf was clicked.
    func shelfViewDidTogglePin(_ view: ShelfView)
    /// ⌘V: paste the clipboard's content onto this shelf.
    func shelfViewDidRequestPaste(_ view: ShelfView)
    /// ⌘Z: restore items last removed from this shelf.
    func shelfViewDidRequestUndo(_ view: ShelfView)
    /// ⌘C on a collapsed shelf: copy every item on it.
    func shelfViewDidRequestCopyAll(_ view: ShelfView)
    /// Space on a collapsed shelf: expand and open Quick Look.
    func shelfViewDidRequestQuickLook(_ view: ShelfView)
    /// ⌘F on a collapsed shelf: expand and open the filter bar.
    func shelfViewDidRequestFilter(_ view: ShelfView)
    /// ⌘← / ⌘→ on a collapsed shelf: dock toward that edge, or undock from the opposite edge.
    func shelfView(_ view: ShelfView, didRequestDock edge: EdgeDock.Edge)
    /// The user started moving the shelf, with a press at `time` (event time).
    func shelfViewDidBeginMoving(_ view: ShelfView, time: TimeInterval)
    /// The pointer has traveled `translation` (screen points, y up) since the press. It keeps counting while the
    /// edge of the screen stops the pointer, so the shelf can be pushed past it.
    func shelfView(_ view: ShelfView, didMoveBy translation: CGVector, time: TimeInterval)
    /// The user let go. `freely`: the Command key was down, so the shelf stays exactly where it was left.
    func shelfView(_ view: ShelfView, didEndMovingAt time: TimeInterval, freely: Bool)
    /// `isInUse` changed.
    func shelfViewDidChangeInUse(_ view: ShelfView)
    /// The shelf's own menu, for a right-click on it.
    func shelfViewMenu(_ view: ShelfView) -> NSMenu?
    /// ⌘K: the command palette (ADR 0021).
    func shelfViewDidRequestActions(_ view: ShelfView)
}

/// Content of a shelf: the item pile and caption, a drop target, and a drag source.
///
/// Dragging from the pile drags the items out. Dragging anywhere else moves the window, through the delegate,
/// which decides where it goes on release (docking, ADR 0009). Expanded, the
/// shelf shows its ``ItemListView`` in place of the pile; drops still land anywhere on it.
final class ShelfView: NSView {
    weak var delegate: ShelfViewDelegate?

    private(set) var items: [ShelfItem] = []
    /// Pictures made for items the pile shows (`ShelfController.updatePilePreviews`), keyed by item. The rest show
    /// what `pictures` has without asking the disk.
    private var made: [UUID: ThumbnailProvider.Picture] = [:]
    private let pictures: ThumbnailProvider

    var appearanceStyle: ShelfAppearance {
        didSet { backdrop.style = appearanceStyle }
    }

    /// The shelf's name, captioning the pile and titling the list, and its tint.
    var label = ShelfLabel() {
        didSet {
            guard label != oldValue else { return }
            backdrop.tint = label.color.map(Self.tint(for:))
            dropHighlight.tintColor = label.color.map(Self.color(for:))
            itemList.shelfName = label.name
            renderPinButton()
            renderChrome()
        }
    }

    static func color(for color: ShelfColor) -> NSColor {
        switch color {
        case .red: .systemRed
        case .orange: .systemOrange
        case .yellow: .systemYellow
        case .green: .systemGreen
        case .blue: .systemBlue
        case .purple: .systemPurple
        case .gray: .systemGray
        }
    }

    /// How a shelf color tints the surface: enough to tell shelves apart, not so much that content is hard to read.
    static func tint(for color: ShelfColor) -> NSColor {
        Self.color(for: color).withAlphaComponent(0.3)
    }

    private var captionEditor: RenameEditor?
    /// The items a drag out of the pile carries, while it lasts.
    private var draggedIDs: Set<UUID> = []

    /// Whether the shelf is pinned: shows a quiet pin indicator on the collapsed shelf and lets one click toggle it.
    var isPinned = false {
        didSet {
            guard isPinned != oldValue else { return }
            renderPinButton()
            renderChrome()
        }
    }

    /// Whether the shelf can be pinned right now.
    var canPin = true {
        didSet {
            guard canPin != oldValue else { return }
            updateCloseButtonVisibility()
        }
    }

    /// Whether dropped content is still arriving (file promises, link previews); shows a spinner.
    var isReceiving = false {
        didSet {
            guard isReceiving != oldValue else { return }
            itemList.isReceiving = isReceiving
            renderChrome()
        }
    }

    /// Whether the item list is showing instead of the pile.
    private(set) var isExpanded = false

    let itemList: ItemListView

    private let backdrop: ShelfBackdrop
    private let content = NSView()
    /// The collapsed state's views (pile, caption, badge, empty state, spinner), hidden as one.
    private let pileContainer = NSView()
    private let pileView = ItemPileView()
    private let emptyStateView = NSImageView()
    private let captionField = NSTextField(labelWithString: "")
    private var notice: String?
    private var noticeResetTask: Task<Void, Never>?
    private let badge = CountBadge()
    private let closeButton = NSButton()
    private let pinButton = NSButton()
    private let expandButton = NSButton()
    private let spinner = NSProgressIndicator()
    private let dropHighlight: DropHighlightView

    private var mouseDownEvent: NSEvent?
    private var dragHasStarted = false
    /// Whether the press being dragged is moving the window, rather than dragging items out.
    private var isMovingWindow = false
    /// How far the pointer has traveled since the press, added up event by event, and where the last event had it.
    private var travel = CGVector.zero
    private var lastPosition: CGPoint?
    private var isHovered = false {
        didSet {
            guard isHovered != oldValue else { return }
            updateCloseButtonVisibility()
            delegate?.shelfViewDidChangeInUse(self)
        }
    }
    private var isDropTargeted = false {
        didSet {
            guard isDropTargeted != oldValue else { return }
            dropHighlight.setActive(isDropTargeted)
            backdrop.isHighlighted = isDropTargeted
            pileView.isLifted = isDropTargeted
            renderChrome()
            delegate?.shelfViewDidChangeInUse(self)
        }
    }
    private var isDraggingItemsOut = false {
        didSet { if isDraggingItemsOut != oldValue { delegate?.shelfViewDidChangeInUse(self) } }
    }

    /// Whether the user is working with the shelf: pointing at it, dragging something over it, or dragging its
    /// items out. A docked shelf stays slid out meanwhile.
    var isInUse: Bool { isHovered || isDropTargeted || isDraggingItemsOut }

    /// Pointer travel, in points, before a press becomes a drag.
    private static let dragThreshold: CGFloat = 4
    static let cornerRadius: CGFloat = 24
    private static let pileSide: CGFloat = 96

    /// Side length, in points, of the preview area; thumbnails are requested at this size.
    static var previewSide: CGFloat { pileSide }

    init(frame frameRect: NSRect, appearance: ShelfAppearance, itemList: ItemListView, pictures: ThumbnailProvider) {
        appearanceStyle = appearance
        self.itemList = itemList
        self.pictures = pictures
        backdrop = ShelfBackdrop.make(cornerRadius: Self.cornerRadius)
        dropHighlight = DropHighlightView(cornerRadius: Self.cornerRadius)
        super.init(frame: frameRect)
        configureSubviews()
        backdrop.style = appearance
        updateBackdropForAppearance()
        registerForDraggedTypes(DroppedContent.acceptedTypes)
        // A named group, with the shelf's menu as an action (`accessibilityPerformShowMenu`).
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        renderItems(animated: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Whether the backdrop draws its own edge and shadow (Liquid Glass); the window then shouldn't.
    var backdropDrawsOwnShadow: Bool { backdrop.drawsOwnShadow }

    func setItems(_ items: [ShelfItem]) {
        self.items = items
        if !made.isEmpty {
            let ids = Set(items.map(\.id))
            made = made.filter { ids.contains($0.key) }
        }
        renderItems(animated: true)
        itemList.setShelfItems(items)
    }

    /// Switches between the pile and the item list. The window is resized separately, by the controller.
    func setExpanded(_ expanded: Bool, animated: Bool) {
        guard expanded != isExpanded else { return }
        isExpanded = expanded
        if expanded {
            itemList.isHidden = false
            itemList.willAppear()
        } else {
            // Hidden first: resetting returns to the shelf's items, which must not start loading unseen.
            itemList.didDisappear()
            itemList.reset()
            collapsedViews.forEach { $0.isHidden = false }
        }
        renderChrome()
        guard animated else {
            finishExpansionChange()
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            collapsedViews.forEach { $0.animator().alphaValue = expanded ? 0 : 1 }
            itemList.animator().alphaValue = expanded ? 1 : 0
        } completionHandler: {
            Task { @MainActor in self.finishExpansionChange() }
        }
    }

    /// Views shown only while collapsed.
    private var collapsedViews: [NSView] { [pileContainer, expandButton] }

    /// Settles the final state of an expand or collapse, hiding whichever side is out of view so it takes
    /// no clicks. Safe to call after the state flipped again mid-animation.
    private func finishExpansionChange() {
        collapsedViews.forEach {
            $0.alphaValue = isExpanded ? 0 : 1
            $0.isHidden = isExpanded
        }
        itemList.alphaValue = isExpanded ? 1 : 0
        itemList.isHidden = !isExpanded
        renderChrome()
    }

    /// The items whose content previews the view holds.
    var pictureIDs: Set<UUID> { Set(made.keys) }

    /// Lets go of previews the pile no longer keeps (`PileLayout.previewedItems`).
    func dropPictures(_ itemIDs: Set<UUID>) {
        for id in itemIDs {
            made[id] = nil
        }
    }

    /// The item's picture, asking nothing of the disk.
    private func picture(for item: ShelfItem) -> ThumbnailProvider.Picture {
        made[item.id]
            ?? pictures.image(for: item.url, side: Self.previewSide, scale: window?.backingScaleFactor ?? 2)
    }

    func setPicture(_ picture: ThumbnailProvider.Picture, for itemID: UUID) {
        guard items.contains(where: { $0.id == itemID }) else { return }
        made[itemID] = picture
        renderItems(animated: false)
    }

    #if DEBUG
        /// Layers to draw for a snapshot, with their origins in this view. The glass backdrop is
        /// composited by the window server and is skipped.
        var debugSnapshotLayers: [(layer: CALayer, origin: CGPoint)] {
            [content, dropHighlight].compactMap { view in
                view.layer.map { ($0, view.convert(view.bounds, to: self).origin) }
            }
        }

        /// Whether the shelf is cut to its rounded shape, and its outline and shadow follow it.
        var debugOutline: (isRounded: Bool, summary: String) {
            // Before Liquid Glass, the blurred backdrop cuts itself and the window draws the shadow.
            let cut = backdrop.drawsOwnShadow ? layer : backdrop.view.layer
            guard let cut, let surface = backdrop.view.layer else { return (false, "no layer") }
            let isRounded =
                cut.masksToBounds && cut.cornerRadius == Self.cornerRadius && surface.cornerRadius == cut.cornerRadius
                && surface.cornerCurve == cut.cornerCurve && window?.hasShadow == !backdrop.drawsOwnShadow
            return (
                isRounded,
                "cut=\(cut.masksToBounds) radius=\(cut.cornerRadius) outline=\(surface.cornerRadius) "
                    + "curve=\(cut.cornerCurve.rawValue)/\(surface.cornerCurve.rawValue) shadow=\(window?.hasShadow == true)"
            )
        }

        var debugPileSummary: String { pileView.debugLayerSummary }
        var debugCaption: String { captionField.stringValue }
        /// Content previews the pile holds.
        var debugThumbnailCount: Int { made.count }

        /// Which views a click and a drop would reach at the center of the shelf.
        var debugRoutingSummary: String {
            let center = NSPoint(x: frame.midX, y: frame.midY - 40)
            let hit = hitTest(center)
            var dropTarget: NSView? = hit
            while let candidate = dropTarget, candidate.registeredDraggedTypes.isEmpty {
                dropTarget = candidate.superview
            }
            return "click -> \(hit.map { String(describing: type(of: $0)) } ?? "nil"), "
                + "drop -> \(dropTarget.map { String(describing: type(of: $0)) } ?? "nil")"
        }

        func debugSetHovered(_ hovered: Bool) {
            isHovered = hovered
        }

        func debugSetDropHighlight(_ highlighted: Bool) {
            isDropTargeted = highlighted
            dropHighlight.layer?.removeAllAnimations()
            dropHighlight.layer?.opacity = highlighted ? 1 : 0
        }
    #endif

    /// Confirms a successful drop with a brief flash of the ring and a light haptic tap.
    func confirmDrop() {
        Haptics.confirm()
        dropHighlight.flashAndHide()
    }

    /// Subtle spring entrance when the shelf appears, respecting Reduce Motion.
    func animateAppear() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let layer = content.layer else { return }
        let size = content.bounds.isEmpty ? bounds.size : content.bounds.size
        guard size.width > 0, size.height > 0 else { return }
        let spring = CASpringAnimation(keyPath: "transform")
        spring.fromValue = Self.centeredScale(0.92, in: size)
        spring.toValue = CATransform3DIdentity
        spring.stiffness = 380
        spring.damping = 26
        spring.mass = 0.9
        spring.duration = spring.settlingDuration
        layer.add(spring, forKey: "appear")
    }

    /// A scale transform around the center of a layer whose anchor point is `(0, 0)`.
    fileprivate static func centeredScale(_ factor: CGFloat, in size: CGSize) -> CATransform3D {
        let cx = size.width / 2
        let cy = size.height / 2
        var transform = CATransform3DMakeTranslation(cx, cy, 0)
        transform = CATransform3DScale(transform, factor, factor, 1)
        return CATransform3DTranslate(transform, -cx, -cy, 0)
    }

    // MARK: Appearance

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBackdropForAppearance()
    }

    /// Re-renders the surface when system Increase Contrast or Reduce Transparency settings change.
    func refreshAccessibilityDisplay() {
        backdrop.render()
    }

    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        guard !isExpanded else { return super.accessibilityCustomActions() }
        var actions: [NSAccessibilityCustomAction] = []
        if !items.isEmpty {
            actions.append(
                NSAccessibilityCustomAction(name: "Show All Items") { [weak self] in
                    guard let self else { return false }
                    delegate?.shelfViewDidRequestExpand(self)
                    return true
                })
            actions.append(
                NSAccessibilityCustomAction(name: "Copy All Items") { [weak self] in
                    guard let self else { return false }
                    delegate?.shelfViewDidRequestCopyAll(self)
                    return true
                })
        }
        if isPinned || canPin {
            actions.append(
                NSAccessibilityCustomAction(name: isPinned ? "Unpin Shelf" : "Pin Shelf") { [weak self] in
                    guard let self else { return false }
                    delegate?.shelfViewDidTogglePin(self)
                    return true
                })
        }
        actions.append(
            NSAccessibilityCustomAction(name: isPinned ? "Hide Shelf" : "Close Shelf") { [weak self] in
                guard let self else { return false }
                delegate?.shelfViewDidRequestClose(self)
                return true
            })
        return actions
    }

    private func updateBackdropForAppearance() {
        backdrop.isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    // MARK: Layout and rendering

    private func configureSubviews() {
        wantsLayer = true
        if backdrop.drawsOwnShadow {
            // The glass draws a shadow while its window is key. The window is exactly the shelf's size, so only bits of
            // it would show, as a square behind the round corners. The glass's corners are circular, not continuous.
            clipsToBounds = true
            layer?.cornerRadius = Self.cornerRadius
            layer?.cornerCurve = .circular
        }
        content.wantsLayer = true

        emptyStateView.image = NSImage(systemSymbolName: "tray.and.arrow.down", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 38, weight: .light))
        emptyStateView.contentTintColor = .secondaryLabelColor
        emptyStateView.unregisterDraggedTypes()  // The shelf view handles all drops itself.

        captionField.alignment = .center
        captionField.lineBreakMode = .byTruncatingMiddle
        captionField.maximumNumberOfLines = 1
        captionField.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
        captionField.textColor = .labelColor

        closeButton.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Close Shelf")?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .regular))
        closeButton.isBordered = false
        closeButton.imagePosition = .imageOnly
        closeButton.contentTintColor = .secondaryLabelColor
        closeButton.target = self
        closeButton.action = #selector(closeClicked)
        closeButton.toolTip = "Close Shelf"
        closeButton.alphaValue = 0

        pinButton.isBordered = false
        pinButton.imagePosition = .imageOnly
        pinButton.target = self
        pinButton.action = #selector(pinClicked)
        pinButton.alphaValue = 0
        renderPinButton()

        expandButton.image = NSImage(
            systemSymbolName: "chevron.down.circle.fill", accessibilityDescription: "Show All Items"
        )?.withSymbolConfiguration(.init(pointSize: 15, weight: .regular))
        expandButton.isBordered = false
        expandButton.imagePosition = .imageOnly
        expandButton.contentTintColor = .secondaryLabelColor
        expandButton.target = self
        expandButton.action = #selector(expandClicked)
        expandButton.toolTip = "Show All Items"
        expandButton.alphaValue = 0

        itemList.isHidden = true
        itemList.alphaValue = 0

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false

        for subview in [pileView, emptyStateView, badge, captionField, spinner, pinButton] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            pileContainer.addSubview(subview)
        }
        // The item list goes first, so the close button stays on top of it when expanded.
        for subview in [itemList, pileContainer, closeButton, expandButton] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(subview)
        }
        for subview in [backdrop.view, dropHighlight] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            addSubview(subview)
        }
        backdrop.setContent(content)

        NSLayoutConstraint.activate([
            backdrop.view.leadingAnchor.constraint(equalTo: leadingAnchor),
            backdrop.view.trailingAnchor.constraint(equalTo: trailingAnchor),
            backdrop.view.topAnchor.constraint(equalTo: topAnchor),
            backdrop.view.bottomAnchor.constraint(equalTo: bottomAnchor),

            dropHighlight.leadingAnchor.constraint(equalTo: leadingAnchor),
            dropHighlight.trailingAnchor.constraint(equalTo: trailingAnchor),
            dropHighlight.topAnchor.constraint(equalTo: topAnchor),
            dropHighlight.bottomAnchor.constraint(equalTo: bottomAnchor),

            pileView.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            pileView.centerYAnchor.constraint(equalTo: content.centerYAnchor, constant: -10),
            pileView.widthAnchor.constraint(equalToConstant: Self.pileSide),
            pileView.heightAnchor.constraint(equalToConstant: Self.pileSide),

            emptyStateView.centerXAnchor.constraint(equalTo: pileView.centerXAnchor),
            emptyStateView.centerYAnchor.constraint(equalTo: pileView.centerYAnchor),

            spinner.centerXAnchor.constraint(equalTo: pileView.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: pileView.centerYAnchor),

            badge.centerXAnchor.constraint(equalTo: pileView.trailingAnchor, constant: -6),
            badge.centerYAnchor.constraint(equalTo: pileView.topAnchor, constant: 8),

            captionField.topAnchor.constraint(equalTo: pileView.bottomAnchor, constant: 6),
            captionField.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            captionField.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),

            closeButton.topAnchor.constraint(equalTo: content.topAnchor, constant: 10),
            closeButton.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 10),

            pinButton.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),
            pinButton.leadingAnchor.constraint(equalTo: closeButton.trailingAnchor, constant: 4),

            expandButton.topAnchor.constraint(equalTo: content.topAnchor, constant: 10),
            expandButton.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -10),

            pileContainer.topAnchor.constraint(equalTo: content.topAnchor),
            pileContainer.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            pileContainer.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            pileContainer.trailingAnchor.constraint(equalTo: content.trailingAnchor),

            itemList.topAnchor.constraint(equalTo: content.topAnchor),
            itemList.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            itemList.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            itemList.trailingAnchor.constraint(equalTo: content.trailingAnchor),
        ])
    }

    private func renderItems(animated: Bool) {
        // Newest item in front, and only those the pile shows: an icon each for a thousand items is work for nothing.
        let entries = PileLayout.shownItems(of: items).map { item in
            let picture = picture(for: item)
            return ItemPileView.Entry(id: item.id, image: picture.image, isPreview: picture.isPreview)
        }
        pileView.setEntries(entries, animated: animated)
        renderChrome()
    }

    /// Shows `text` in place of the caption for a moment, such as "Already on Shelf".
    func showNotice(_ text: String, for duration: Duration = .seconds(2)) {
        notice = text
        renderChrome()
        noticeResetTask?.cancel()
        noticeResetTask = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard let self, !Task.isCancelled else { return }
            notice = nil
            renderChrome()
        }
    }

    /// Caption, badge, empty state, and spinner, which depend on items, hover, and drop state.
    private func renderChrome() {
        let isEmpty = items.isEmpty
        emptyStateView.isHidden = !isEmpty || isReceiving
        badge.count = items.count > 1 ? items.count : nil

        if captionEditor != nil {
            // Being renamed: the editor owns the text and its color; a drop or a notice mustn't become the name.
        } else if isDropTargeted {
            captionField.stringValue = "Drop to Add"
        } else if let notice {
            captionField.stringValue = notice
        } else if isReceiving, isEmpty {
            captionField.stringValue = "Receiving…"
        } else if let name = label.name {
            captionField.stringValue = name
        } else if isEmpty {
            captionField.stringValue = "Drop Here"
        } else {
            captionField.stringValue =
                items.count == 1 ? pictures.displayName(for: items[0].url) : "\(items.count) Items"
        }
        if captionEditor == nil {
            captionField.textColor = isDropTargeted ? .controlAccentColor : .labelColor
        }

        if isReceiving {
            spinner.startAnimation(nil)
        } else {
            spinner.stopAnimation(nil)
        }
        updateCloseButtonVisibility()
        let name = label.name.map { "shelf \($0)" } ?? "shelf"
        let prefix = isPinned ? "Pinned " : ""
        let described =
            isEmpty
            ? "\(prefix)\(prefix.isEmpty ? "Empty" : "empty") \(name)"
            : "\(prefix)\(prefix.isEmpty ? "\(name.prefix(1).uppercased())\(name.dropFirst())" : name) with \(items.count) \(items.count == 1 ? "item" : "items")"
        setAccessibilityLabel(described)
        // The window's name too: without one VoiceOver announces a shelf as an unnamed dialog.
        window?.title = described
    }

    private func renderPinButton() {
        let symbol = isPinned ? "pin.fill" : "pin"
        let description = isPinned ? "Unpin Shelf" : "Pin Shelf"
        pinButton.image = NSImage(systemSymbolName: symbol, accessibilityDescription: description)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .semibold))
        pinButton.contentTintColor =
            isPinned ? (label.color.map(Self.color(for:)) ?? .controlAccentColor) : .secondaryLabelColor
        pinButton.toolTip = description
        closeButton.toolTip = isPinned ? "Hide Shelf" : "Close Shelf"
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        renderChrome()
    }

    /// The shelf's menu (pin, name, color, close), for VoiceOver and other assistive apps: they can't right-click.
    override func accessibilityPerformShowMenu() -> Bool {
        guard let menu = delegate?.shelfViewMenu(self) else { return false }
        return menu.popUp(positioning: nil, at: NSPoint(x: bounds.midX, y: bounds.midY), in: self)
    }

    private func updateCloseButtonVisibility() {
        // Hidden until the pointer is over the shelf, keeping the resting state clean. An empty shelf
        // always shows the close button, since closing is the only thing to do there; the item list
        // always shows it too, beside its own header controls.
        let closeVisible = isHovered || items.isEmpty || isExpanded
        let expandVisible = isHovered && !items.isEmpty && !isExpanded && !isDropTargeted
        let pinAlpha: CGFloat =
            if isExpanded || isDropTargeted {
                0
            } else if isPinned {
                isHovered ? 1 : 0.72
            } else if isHovered && canPin {
                0.78
            } else {
                0
            }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            closeButton.animator().alphaValue = closeVisible ? 1 : 0
            pinButton.animator().alphaValue = pinAlpha
            expandButton.animator().alphaValue = expandVisible ? 1 : 0
        }
    }

    // MARK: Hover

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    // MARK: Mouse handling

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override var acceptsFirstResponder: Bool { !isExpanded }

    /// Whether a text field editor (rename, command palette search) currently owns keyboard focus.
    private var isEditingText: Bool {
        window?.firstResponder is NSTextView
    }

    /// Keyboard shortcuts that work on the shelf: ⌘K (palette), ⌘V (paste), ⌘Z (undo remove), plus ⌘C and ⌘←/⌘→
    /// while collapsed. Never intercepts text editing in a rename field or the palette search box.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown else { return super.performKeyEquivalent(with: event) }
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if modifiers == .command, key == "k" {
            delegate?.shelfViewDidRequestActions(self)
            return true
        }
        if modifiers == .command, key == "f" {
            if isExpanded {
                itemList.openFilter()
                return true
            }
            if !items.isEmpty, !isEditingText {
                delegate?.shelfViewDidRequestFilter(self)
                return true
            }
        }
        guard !isEditingText else { return super.performKeyEquivalent(with: event) }
        if modifiers == .command {
            switch key {
            case "v":
                delegate?.shelfViewDidRequestPaste(self)
                return true
            case "z":
                delegate?.shelfViewDidRequestUndo(self)
                return true
            case "c" where !isExpanded:
                delegate?.shelfViewDidRequestCopyAll(self)
                return true
            default:
                break
            }
            if !isExpanded {
                switch Int(event.keyCode) {
                case 123:  // Command-Left
                    delegate?.shelfView(self, didRequestDock: .left)
                    return true
                case 124:  // Command-Right
                    delegate?.shelfView(self, didRequestDock: .right)
                    return true
                default:
                    break
                }
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        guard !isExpanded, captionEditor == nil, !isEditingText else {
            super.keyDown(with: event)
            return
        }
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard modifiers.isEmpty else {
            super.keyDown(with: event)
            return
        }
        switch Int(event.keyCode) {
        case 49:  // Space
            delegate?.shelfViewDidRequestQuickLook(self)
        case 36, 76:  // Return, Enter
            delegate?.shelfViewDidRequestExpand(self)
        case 53:  // Escape
            delegate?.shelfViewDidRequestClose(self)
        default:
            super.keyDown(with: event)
        }
    }

    /// Collapsed, routes every click to this view except clicks on the close and expand buttons, so
    /// subviews never swallow the press that starts a drag. Expanded, the item list handles its own clicks;
    /// presses that reach this view (the header, the margins) move the window.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard frame.contains(point) else { return nil }
        if isExpanded {
            return super.hitTest(point) ?? self
        }
        let local = convert(point, from: superview)
        if captionEditor != nil, captionField.convert(captionField.bounds, to: self).contains(local) {
            return captionField.hitTest(convert(local, to: captionField.superview))
        }
        for button in [closeButton, pinButton, expandButton]
        where button.alphaValue > 0 && button.convert(button.bounds, to: self).contains(local) {
            return button
        }
        return self
    }

    override func mouseDown(with event: NSEvent) {
        cancelMoving(at: event.timestamp)
        if !isExpanded, captionEditor == nil {
            window?.makeKey()
            window?.makeFirstResponder(self)
        }
        mouseDownEvent = event
        dragHasStarted = false
        travel = .zero
        lastPosition = Self.screenPosition(of: event)
    }

    override func mouseDragged(with event: NSEvent) {
        // Each axis moves as far as the pointer did, or as its own movement (the event's delta) if that is more:
        // at an edge of the screen the pointer stops but the movement keeps counting, so a shelf can be pushed past
        // it. Some sources (Screen Sharing, scripted input) move the pointer without a delta.
        var moved = CGVector.zero
        if let position = Self.screenPosition(of: event) {
            if let lastPosition {
                moved = CGVector(dx: position.x - lastPosition.x, dy: position.y - lastPosition.y)
            }
            lastPosition = position
        }
        travel.dx += abs(event.deltaX) > abs(moved.dx) ? event.deltaX : moved.dx
        travel.dy += abs(event.deltaY) > abs(moved.dy) ? -event.deltaY : moved.dy
        if isMovingWindow {
            delegate?.shelfView(self, didMoveBy: travel, time: event.timestamp)
            return
        }
        guard let mouseDownEvent, !dragHasStarted else { return }
        let start = mouseDownEvent.locationInWindow
        guard hypot(travel.dx, travel.dy) >= Self.dragThreshold else { return }
        dragHasStarted = true

        let pressPoint = convert(start, from: nil)
        if !isExpanded, !items.isEmpty, pileFrame.insetBy(dx: -8, dy: -8).contains(pressPoint) {
            beginDraggingItems(with: mouseDownEvent)
        } else {
            isMovingWindow = true
            delegate?.shelfViewDidBeginMoving(self, time: mouseDownEvent.timestamp)
            delegate?.shelfView(self, didMoveBy: travel, time: event.timestamp)
        }
    }

    override func mouseUp(with event: NSEvent) {
        let shouldExpand = !isExpanded && !dragHasStarted && !isMovingWindow && event.clickCount == 2 && !items.isEmpty
        mouseDownEvent = nil
        dragHasStarted = false
        endMoving(at: event.timestamp, freely: event.modifierFlags.contains(.command))
        if shouldExpand {
            delegate?.shelfViewDidRequestExpand(self)
        }
    }

    /// Where the pointer was when `event` happened, in screen coordinates (origin at the bottom left of the main
    /// display), whatever the window has done since.
    private static func screenPosition(of event: NSEvent) -> CGPoint? {
        guard let location = event.cgEvent?.location else { return nil }
        // Event locations count down from the top of the main display.
        return CGPoint(x: location.x, y: CGDisplayBounds(CGMainDisplayID()).height - location.y)
    }

    /// Ends a move whose release never arrived (the system took over the mouse), leaving the shelf where it is
    /// unless that leaves it lost off screen.
    func cancelMoving(at time: TimeInterval) {
        guard isMovingWindow else { return }
        mouseDownEvent = nil
        dragHasStarted = false
        endMoving(at: time, freely: true)
    }

    private func endMoving(at time: TimeInterval, freely: Bool) {
        guard isMovingWindow else { return }
        isMovingWindow = false
        delegate?.shelfView(self, didEndMovingAt: time, freely: freely)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        delegate?.shelfViewMenu(self)
    }

    /// Edits the shelf's name where it shows: the caption under the pile, or the list's title.
    /// - Returns: Whether editing began.
    @discardableResult
    func beginRenaming(onCommit: @escaping (String) -> Void) -> Bool {
        if isExpanded {
            return itemList.beginRenamingShelf(onCommit: onCommit)
        }
        guard captionEditor == nil else { return false }
        notice = nil
        let editor = RenameEditor(
            field: captionField, text: label.name ?? "", displayName: captionField.stringValue, onCommit: onCommit,
            onFinish: { [weak self] in
                self?.captionEditor = nil
                self?.renderChrome()
            })
        captionEditor = editor
        window?.makeKey()
        editor.begin()
        return captionEditor != nil
    }

    /// Ends a rename of the shelf, keeping what was typed.
    func finishRenaming() {
        captionEditor?.commit()
        itemList.finishRename()
    }

    @objc private func closeClicked() {
        delegate?.shelfViewDidRequestClose(self)
    }

    @objc private func expandClicked() {
        delegate?.shelfViewDidRequestExpand(self)
    }

    @objc private func pinClicked() {
        delegate?.shelfViewDidTogglePin(self)
    }

    private var pileFrame: NSRect {
        pileView.convert(pileView.bounds, to: self)
    }

    private func beginDraggingItems(with event: NSEvent) {
        let frontFrame = pileView.convert(pileView.frontItemFrame, to: self)
        draggedIDs = Set(items.map(\.id))
        let draggingItems = items.reversed().enumerated().map { index, item in
            let draggingItem = NSDraggingItem(pasteboardWriter: item.url as NSURL)
            // Past the few under the front, items drag with their icons: the pile keeps only the previews it shows.
            let image = picture(for: item).image
            let offset = CGFloat(min(index, 4)) * 3
            draggingItem.setDraggingFrame(frontFrame.offsetBy(dx: offset, dy: -offset), contents: image)
            return draggingItem
        }
        let session = beginDraggingSession(with: draggingItems, event: event, source: self)
        session.draggingFormation = .pile
        session.animatesToStartingPositionsOnCancelOrFail = true
        pileView.isDimmed = true
        isDraggingItemsOut = true
    }
}

// MARK: - Drag source

extension ShelfView: NSDraggingSource {
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext)
        -> NSDragOperation
    {
        // Let the destination decide: Finder moves within a volume and copies across volumes.
        ItemDragOperations.mask(for: context)
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        mouseDownEvent = nil
        dragHasStarted = false
        pileView.isDimmed = false
        isDraggingItemsOut = false
        let dragged = draggedIDs
        draggedIDs = []
        delegate?.shelfView(self, didEndDraggingItemsWithIDs: dragged, operation: operation)
    }
}

// MARK: - Drop target

extension ShelfView {
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let operation = dropOperation(for: sender)
        isDropTargeted = operation != []
        if operation == [] {
            Log.shelf.notice(
                "Rejecting drag; source allows \(sender.draggingSourceOperationMask.rawValue, privacy: .public)")
        }
        return operation
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        dropOperation(for: sender)
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        isDropTargeted = false
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        isDropTargeted = false
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        // As in Finder: a drop ends a rename, so the list shows the new item right away.
        itemList.finishRename()
        let accepted = delegate?.shelfView(self, acceptDropFrom: sender.draggingPasteboard) ?? false
        if accepted {
            confirmDrop()
        }
        isDropTargeted = false
        return accepted
    }

    private func dropOperation(for sender: NSDraggingInfo) -> NSDragOperation {
        // Dropping a shelf's items back onto the same shelf (from the pile or its item list) is a no-op. So are
        // files dragged from a folder browsed in the list: a short or abandoned drag would add them by accident.
        if let source = sender.draggingSource as? NSView, source === self || source.isDescendant(of: self) {
            return []
        }
        return DroppedContent.dropOperation(allowedBySource: sender.draggingSourceOperationMask)
    }
}

/// Small capsule showing how many items a shelf holds.
private final class CountBadge: NSView {
    var count: Int? {
        didSet {
            label.stringValue = count.map(String.init) ?? ""
            isHidden = count == nil
            if let count, count != oldValue {
                pop()
            }
        }
    }

    private func pop() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let layer,
            bounds.width > 0, bounds.height > 0
        else { return }
        let spring = CASpringAnimation(keyPath: "transform")
        spring.fromValue = ShelfView.centeredScale(1.24, in: bounds.size)
        spring.toValue = CATransform3DIdentity
        spring.stiffness = 460
        spring.damping = 22
        spring.mass = 0.8
        spring.duration = spring.settlingDuration
        layer.add(spring, forKey: "pop")
    }

    private let label = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerCurve = .continuous
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.25
        layer?.shadowRadius = 2
        layer?.shadowOffset = CGSize(width: 0, height: -1)
        label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .bold)
        label.textColor = .white
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 20),
            widthAnchor.constraint(greaterThanOrEqualTo: heightAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
        ])
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height / 2
    }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.controlAccentColor.cgColor
    }

    override var wantsUpdateLayer: Bool { true }
}
