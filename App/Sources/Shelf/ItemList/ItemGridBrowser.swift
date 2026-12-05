import AppKit

/// The item list as a grid of tiles: a preview or icon above a one-line name and a line of facts.
final class ItemGridBrowser: NSScrollView, ItemBrowser {
    weak var host: ItemBrowserHost?

    private let collectionView = GridCollectionView()
    static let tileSize = NSSize(width: 100, height: 116)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        drawsBackground = false
        hasVerticalScroller = true
        autohidesScrollers = true
        scrollerStyle = .overlay
        automaticallyAdjustsContentInsets = false
        contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: 8, right: 0)

        let layout = NSCollectionViewFlowLayout()
        layout.itemSize = Self.tileSize
        layout.minimumInteritemSpacing = 4
        layout.minimumLineSpacing = 6
        // Three columns fit beside a legacy (always visible) scroll bar too.
        layout.sectionInset = NSEdgeInsets(top: 4, left: 6, bottom: 4, right: 6)
        collectionView.collectionViewLayout = layout
        collectionView.backgroundColors = [.clear]
        collectionView.isSelectable = true
        collectionView.allowsMultipleSelection = true
        collectionView.allowsEmptySelection = true
        collectionView.register(GridTile.self, forItemWithIdentifier: GridTile.identifier)
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.setDraggingSourceOperationMask(
            ItemDragOperations.mask(for: .outsideApplication), forLocal: false)
        collectionView.setDraggingSourceOperationMask(ItemDragOperations.mask(for: .withinApplication), forLocal: true)
        collectionView.browser = self
        documentView = collectionView
        observeVisibleRect(self, calling: #selector(visibleRectDidChange))
    }

    @objc private func visibleRectDidChange(_ notification: Notification) {
        host?.browserVisibleEntriesDidChange()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    var selectedIndexes: IndexSet {
        get { IndexSet(collectionView.selectionIndexPaths.map(\.item)) }
        set {
            let paths = Set(newValue.map { IndexPath(item: $0, section: 0) })
            guard paths != collectionView.selectionIndexPaths else { return }
            // Unlike a table's, a collection view's selection set in code doesn't reach its delegate.
            collectionView.selectionIndexPaths = paths
            host?.browserSelectionDidChange()
        }
    }

    var keyView: NSView { collectionView }

    func reload() {
        collectionView.reloadData()
        // Until laid out again, the layout describes the old entries: the host asks once it is.
        collectionView.needsVisibilityReport = true
    }

    func apply(removed: IndexSet, inserted: IndexSet, reloaded: IndexSet, expectedOldCount: Int) {
        guard collectionView.numberOfItems(inSection: 0) == expectedOldCount else {
            reload()
            return
        }
        if !removed.isEmpty || !inserted.isEmpty {
            let removedPaths = Set(removed.map { IndexPath(item: $0, section: 0) })
            let insertedPaths = Set(inserted.map { IndexPath(item: $0, section: 0) })
            let updates = {
                if !removedPaths.isEmpty {
                    self.collectionView.deleteItems(at: removedPaths)
                }
                if !insertedPaths.isEmpty {
                    self.collectionView.insertItems(at: insertedPaths)
                }
            }
            if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                collectionView.performBatchUpdates(updates, completionHandler: nil)
            } else {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.18
                    collectionView.animator().performBatchUpdates(updates, completionHandler: nil)
                }
            }
            collectionView.needsVisibilityReport = true
            collectionView.needsLayout = true
        }
        for index in reloaded {
            if let tile = collectionView.item(at: IndexPath(item: index, section: 0)) as? GridTile {
                configure(tile, at: index, updatingName: true)
            }
        }
    }

    func refresh(at indexes: IndexSet) {
        for index in indexes {
            guard let tile = collectionView.item(at: IndexPath(item: index, section: 0)) as? GridTile else { continue }
            configure(tile, at: index, updatingName: false)
        }
    }

    var knowsVisibleEntries: Bool { !collectionView.needsVisibilityReport }

    var visibleIndexes: IndexSet {
        // From the layout, not the tiles shown: those catch up only when the grid is next laid out, after a scroll.
        let shown = collectionView.collectionViewLayout?.layoutAttributesForElements(in: collectionView.visibleRect)
        return IndexSet((shown ?? []).compactMap { $0.representedElementCategory == .item ? $0.indexPath?.item : nil })
    }

    func scrollToEntry(at index: Int) {
        guard index < collectionView.numberOfItems(inSection: 0) else { return }
        // The grid scrolls up and down: to the nearer of the top and bottom edges, which AppKit calls horizontal.
        collectionView.scrollToItems(at: [IndexPath(item: index, section: 0)], scrollPosition: .nearestHorizontalEdge)
    }

    func nameField(at index: Int) -> NSTextField? {
        guard index < collectionView.numberOfItems(inSection: 0) else { return nil }
        let indexPath = IndexPath(item: index, section: 0)
        scrollToEntry(at: index)
        collectionView.layoutSubtreeIfNeeded()
        return (collectionView.item(at: indexPath) as? GridTile)?.nameField
    }

    func imageFrameOnScreen(at index: Int) -> NSRect? {
        guard let tile = collectionView.item(at: IndexPath(item: index, section: 0)) as? GridTile,
            let window = tile.view.window
        else { return nil }
        let well = tile.wellFrame
        return window.convertToScreen(tile.view.convert(well, to: nil))
    }

    fileprivate func configure(_ tile: GridTile, at index: Int, updatingName: Bool) {
        guard let host, index < host.entries.count else { return }
        let entry = host.entries[index]
        let (image, isPreview) = host.image(for: entry)
        tile.show(image: image, isPreview: isPreview, summary: host.summary(for: entry))
        if updatingName {
            tile.setName(entry.displayName)
        }
        let detail = host.detail(for: entry)
        tile.view.toolTip = "\(entry.displayName)\n\(detail)"
        tile.view.setAccessibilityElement(true)
        tile.view.setAccessibilityRole(.cell)
        tile.view.setAccessibilityLabel(entry.displayName)
        tile.view.setAccessibilityHelp(detail)
    }
}

extension ItemGridBrowser: NSCollectionViewDataSource, NSCollectionViewDelegate {
    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        host?.entries.count ?? 0
    }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath)
        -> NSCollectionViewItem
    {
        let tile = collectionView.makeItem(withIdentifier: GridTile.identifier, for: indexPath)
        if let tile = tile as? GridTile {
            configure(tile, at: indexPath.item, updatingName: true)
        }
        return tile
    }

    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
        host?.browserSelectionDidChange()
    }

    func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) {
        host?.browserSelectionDidChange()
    }

    // MARK: Dragging out

    func collectionView(
        _ collectionView: NSCollectionView, canDragItemsAt indexPaths: Set<IndexPath>, with event: NSEvent
    ) -> Bool {
        true
    }

    func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath)
        -> NSPasteboardWriting?
    {
        guard let host, indexPath.item < host.entries.count else { return nil }
        return host.entries[indexPath.item].url as NSURL
    }

    func collectionView(
        _ collectionView: NSCollectionView, draggingSession session: NSDraggingSession,
        willBeginAt screenPoint: NSPoint, forItemsAt indexPaths: Set<IndexPath>
    ) {
        host?.browserDraggingBegan(indexes: IndexSet(indexPaths.map(\.item)))
    }

    func collectionView(
        _ collectionView: NSCollectionView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint,
        dragOperation operation: NSDragOperation
    ) {
        host?.browserDraggingEnded(operation: operation)
    }
}

/// Adds double-click, context menu and key handling to the collection view.
private final class GridCollectionView: NSCollectionView {
    weak var browser: ItemGridBrowser?

    /// Set when the entries change; the next layout tells the host which are on screen.
    var needsVisibilityReport = false

    override var acceptsFirstResponder: Bool { true }

    override func layout() {
        super.layout()
        guard needsVisibilityReport else { return }
        needsVisibilityReport = false
        browser?.host?.browserVisibleEntriesDidChange()
    }

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        guard event.clickCount == 2,
            let indexPath = indexPathForItem(at: convert(event.locationInWindow, from: nil))
        else { return }
        browser?.host?.browserDidDoubleClick(at: indexPath.item)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let indexPath = indexPathForItem(at: convert(event.locationInWindow, from: nil)) else { return nil }
        // Like Finder: a right-click on an unselected item acts on that item alone.
        if !selectionIndexPaths.contains(indexPath) {
            selectionIndexPaths = [indexPath]
            browser?.host?.browserSelectionDidChange()
        }
        return browser?.host?.browserMenu(forSelection: IndexSet(selectionIndexPaths.map(\.item)))
    }

    override func keyDown(with event: NSEvent) {
        if browser?.host?.browserHandleKey(event) == true { return }
        super.keyDown(with: event)
    }
}

/// One tile: the image in a rounded well, the name below it.
private final class GridTile: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("GridTile")

    let nameField = NSTextField(labelWithString: "")
    private let summaryField = NSTextField(labelWithString: "")
    private let well = ThumbnailWell()
    private let selectionBackground = NSView()
    private static let wellSide: CGFloat = 64

    var wellFrame: NSRect { well.frame }

    override func loadView() {
        view = NSView(frame: NSRect(origin: .zero, size: ItemGridBrowser.tileSize))
        view.wantsLayer = true

        selectionBackground.wantsLayer = true
        selectionBackground.layer?.cornerRadius = 10
        selectionBackground.layer?.cornerCurve = .continuous

        nameField.alignment = .center
        nameField.lineBreakMode = .byTruncatingMiddle
        nameField.maximumNumberOfLines = 1
        nameField.cell?.usesSingleLineMode = true
        nameField.font = .systemFont(ofSize: 11, weight: .medium)
        nameField.textColor = .labelColor
        nameField.wantsLayer = true
        nameField.layer?.cornerRadius = 4
        nameField.layer?.cornerCurve = .continuous

        summaryField.alignment = .center
        summaryField.lineBreakMode = .byTruncatingTail
        summaryField.maximumNumberOfLines = 1
        summaryField.cell?.usesSingleLineMode = true
        summaryField.font = .systemFont(ofSize: 10)
        summaryField.textColor = .secondaryLabelColor

        for subview in [selectionBackground, well, nameField, summaryField] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(subview)
        }
        NSLayoutConstraint.activate([
            well.topAnchor.constraint(equalTo: view.topAnchor, constant: 8),
            well.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            well.widthAnchor.constraint(equalToConstant: Self.wellSide),
            well.heightAnchor.constraint(equalToConstant: Self.wellSide),

            selectionBackground.centerXAnchor.constraint(equalTo: well.centerXAnchor),
            selectionBackground.centerYAnchor.constraint(equalTo: well.centerYAnchor),
            selectionBackground.widthAnchor.constraint(equalToConstant: Self.wellSide + 12),
            selectionBackground.heightAnchor.constraint(equalToConstant: Self.wellSide + 12),

            nameField.topAnchor.constraint(equalTo: well.bottomAnchor, constant: 9),
            nameField.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            nameField.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -6),

            summaryField.topAnchor.constraint(equalTo: nameField.bottomAnchor, constant: 1),
            summaryField.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            summaryField.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -6),
        ])
        renderSelection()
    }

    override var isSelected: Bool {
        didSet { renderSelection() }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        // Scrolled away mid-rename: end that rename, keeping what was typed, before the field shows another item.
        (nameField.delegate as? RenameEditor)?.commit()
        nameField.abortEditing()
        nameField.isEditable = false
    }

    func show(image: NSImage, isPreview: Bool, summary: String) {
        well.show(image: image, isPreview: isPreview)
        summaryField.stringValue = summary
    }

    func setName(_ name: String) {
        guard nameField.currentEditor() == nil else { return }
        nameField.stringValue = name
        nameField.lineBreakMode = .forName(name)
    }

    private func renderSelection() {
        // Like Finder's icon view: a soft well behind the image, the name on an accent capsule.
        selectionBackground.layer?.backgroundColor =
            isSelected ? NSColor.labelColor.withAlphaComponent(0.12).cgColor : nil
        nameField.layer?.backgroundColor = isSelected ? NSColor.controlAccentColor.cgColor : nil
        nameField.textColor = isSelected ? .white : .labelColor
    }
}

/// Shows a content preview as a small photo card, or a file icon as-is (the pile's look, at tile size).
final class ThumbnailWell: NSView {
    private let card = CALayer()
    private let imageLayer = CALayer()
    private var imageSize = CGSize(width: 1, height: 1)
    private var isPreview = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false
        imageLayer.contentsGravity = .resizeAspect
        card.addSublayer(imageLayer)
        layer?.addSublayer(card)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(image: NSImage, isPreview: Bool) {
        self.isPreview = isPreview
        imageSize = image.size
        let scale = window?.backingScaleFactor ?? 2
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.contents = image.layerContents(forContentsScale: scale)
        imageLayer.contentsScale = scale
        card.shadowColor = NSColor.black.cgColor
        card.shadowOffset = CGSize(width: 0, height: -1)
        card.backgroundColor = isPreview ? NSColor.white.cgColor : nil
        card.cornerRadius = isPreview ? 4 : 0
        imageLayer.cornerRadius = isPreview ? 2 : 0
        imageLayer.masksToBounds = isPreview
        card.shadowOpacity = isPreview ? 0.3 : 0.15
        card.shadowRadius = isPreview ? 3 : 2
        CATransaction.commit()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let side = min(bounds.width, bounds.height)
        var size = CGSize(width: side, height: side)
        if isPreview {
            let box = side * 0.94
            let scale = min(box / max(imageSize.width, 1), box / max(imageSize.height, 1))
            size = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        }
        card.frame = CGRect(
            x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2, width: size.width,
            height: size.height)
        let mat: CGFloat = isPreview ? 2 : 0
        imageLayer.frame = card.bounds.insetBy(dx: mat, dy: mat)
        card.shadowPath =
            isPreview
            ? CGPath(
                roundedRect: card.bounds, cornerWidth: card.cornerRadius, cornerHeight: card.cornerRadius,
                transform: nil) : nil
        CATransaction.commit()
    }
}
