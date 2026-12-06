import AppKit

/// The item list as rows: a small preview or icon, the name, and its kind and size.
final class ItemTableBrowser: NSScrollView, ItemBrowser {
    weak var host: ItemBrowserHost?

    private let tableView = ListTableView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        drawsBackground = false
        hasVerticalScroller = true
        autohidesScrollers = true
        scrollerStyle = .overlay
        automaticallyAdjustsContentInsets = false
        contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: 8, right: 0)

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("Item"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.style = .inset
        tableView.backgroundColor = .clear
        tableView.rowHeight = 40
        tableView.intercellSpacing = NSSize(width: 0, height: 2)
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tableView.allowsMultipleSelection = true
        tableView.allowsEmptySelection = true
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.doubleAction = #selector(doubleClicked)
        tableView.setDraggingSourceOperationMask(ItemDragOperations.mask(for: .outsideApplication), forLocal: false)
        tableView.setDraggingSourceOperationMask(ItemDragOperations.mask(for: .withinApplication), forLocal: true)
        tableView.browser = self
        documentView = tableView
        observeVisibleRect(self, calling: #selector(visibleRectDidChange))
    }

    @objc private func visibleRectDidChange(_ notification: Notification) {
        host?.browserVisibleEntriesDidChange()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    var keyView: NSView { tableView }

    var selectedIndexes: IndexSet {
        get { tableView.selectedRowIndexes }
        set { tableView.selectRowIndexes(newValue, byExtendingSelection: false) }
    }

    func reload() {
        tableView.reloadData()
    }

    func apply(removed: IndexSet, inserted: IndexSet, reloaded: IndexSet, expectedOldCount: Int) {
        guard tableView.numberOfRows == expectedOldCount else {
            reload()
            return
        }
        let animation: NSTableView.AnimationOptions =
            NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? [] : .effectFade
        if !removed.isEmpty || !inserted.isEmpty {
            tableView.beginUpdates()
            if !removed.isEmpty {
                tableView.removeRows(at: removed, withAnimation: animation)
            }
            if !inserted.isEmpty {
                tableView.insertRows(at: inserted, withAnimation: animation)
            }
            tableView.endUpdates()
        }
        for row in reloaded where row < tableView.numberOfRows {
            if let cell = tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? ListCell {
                configure(cell, row: row, updatingName: true)
            }
        }
    }

    func refresh(at indexes: IndexSet) {
        for row in indexes where row < tableView.numberOfRows {
            guard let cell = tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? ListCell else {
                continue
            }
            configure(cell, row: row, updatingName: false)
        }
    }

    /// Rows have a fixed height, so the table knows its rows as soon as it reloads.
    var knowsVisibleEntries: Bool { true }

    var visibleIndexes: IndexSet {
        IndexSet(integersIn: Range(tableView.rows(in: tableView.visibleRect)) ?? 0..<0)
    }

    func scrollToEntry(at index: Int) {
        guard index < tableView.numberOfRows else { return }
        tableView.scrollRowToVisible(index)
    }

    func nameField(at index: Int) -> NSTextField? {
        guard index < tableView.numberOfRows else { return nil }
        tableView.scrollRowToVisible(index)
        return (tableView.view(atColumn: 0, row: index, makeIfNecessary: true) as? ListCell)?.nameField
    }

    func imageFrameOnScreen(at index: Int) -> NSRect? {
        guard index < tableView.numberOfRows,
            let cell = tableView.view(atColumn: 0, row: index, makeIfNecessary: false) as? ListCell,
            let window = cell.window
        else { return nil }
        return window.convertToScreen(cell.convert(cell.wellFrame, to: nil))
    }

    @objc private func doubleClicked() {
        guard tableView.clickedRow >= 0 else { return }
        host?.browserDidDoubleClick(at: tableView.clickedRow)
    }

    private func configure(_ cell: ListCell, row: Int, updatingName: Bool) {
        guard let host, row < host.entries.count else { return }
        let entry = host.entries[row]
        let (image, isPreview) = host.image(for: entry)
        let detail = host.detail(for: entry)
        cell.show(image: image, isPreview: isPreview, detail: detail)
        let displayName: String
        if updatingName {
            displayName = entry.displayName
            cell.setName(displayName)
        } else {
            displayName = cell.cachedDisplayName
        }
        cell.toolTip = "\(displayName)\n\(detail)"
        cell.setAccessibilityElement(true)
        cell.setAccessibilityRole(.cell)
        cell.setAccessibilityLabel(displayName)
        cell.setAccessibilityHelp(detail)
    }
}

extension ItemTableBrowser: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int {
        host?.entries.count ?? 0
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell =
            tableView.makeView(withIdentifier: ListCell.identifier, owner: nil) as? ListCell ?? ListCell()
        configure(cell, row: row, updatingName: true)
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        host?.browserSelectionDidChange()
    }

    // MARK: Dragging out

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard let host, row < host.entries.count else { return nil }
        return host.entries[row].url as NSURL
    }

    func tableView(
        _ tableView: NSTableView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint,
        forRowIndexes rowIndexes: IndexSet
    ) {
        host?.browserDraggingBegan(indexes: rowIndexes)
    }

    func tableView(
        _ tableView: NSTableView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint,
        operation: NSDragOperation
    ) {
        host?.browserDraggingEnded(operation: operation)
    }
}

/// Adds context menu and key handling to the table view.
private final class ListTableView: NSTableView {
    weak var browser: ItemTableBrowser?

    override func menu(for event: NSEvent) -> NSMenu? {
        let row = row(at: convert(event.locationInWindow, from: nil))
        guard row >= 0 else { return nil }
        // Like Finder: a right-click on an unselected row acts on that row alone.
        if !selectedRowIndexes.contains(row) {
            selectRowIndexes([row], byExtendingSelection: false)
        }
        return browser?.host?.browserMenu(forSelection: selectedRowIndexes)
    }

    override func keyDown(with event: NSEvent) {
        if browser?.host?.browserHandleKey(event) == true { return }
        super.keyDown(with: event)
    }
}

/// One row: image, name, and kind and size underneath.
private final class ListCell: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("ListCell")

    let nameField = NSTextField(labelWithString: "")
    private let detailField = NSTextField(labelWithString: "")
    private let well = ThumbnailWell()

    var wellFrame: NSRect { well.frame }

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        textField = nameField

        nameField.lineBreakMode = .byTruncatingMiddle
        nameField.maximumNumberOfLines = 1
        nameField.cell?.usesSingleLineMode = true
        nameField.font = .systemFont(ofSize: 13)
        detailField.lineBreakMode = .byTruncatingTail
        detailField.font = .systemFont(ofSize: 11)
        detailField.textColor = .secondaryLabelColor

        for subview in [well, nameField, detailField] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            addSubview(subview)
        }
        NSLayoutConstraint.activate([
            well.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            well.centerYAnchor.constraint(equalTo: centerYAnchor),
            well.widthAnchor.constraint(equalToConstant: 30),
            well.heightAnchor.constraint(equalToConstant: 30),

            nameField.leadingAnchor.constraint(equalTo: well.trailingAnchor, constant: 9),
            nameField.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4),
            nameField.bottomAnchor.constraint(equalTo: centerYAnchor, constant: 1),

            detailField.leadingAnchor.constraint(equalTo: nameField.leadingAnchor),
            detailField.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4),
            detailField.topAnchor.constraint(equalTo: centerYAnchor, constant: 1),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet {
            // Secondary text stays readable on the accent-colored selection.
            detailField.textColor =
                backgroundStyle == .emphasized ? .alternateSelectedControlTextColor : .secondaryLabelColor
        }
    }

    func show(image: NSImage, isPreview: Bool, detail: String) {
        well.show(image: image, isPreview: isPreview)
        detailField.stringValue = detail
    }

    private(set) var cachedDisplayName = ""

    override func prepareForReuse() {
        super.prepareForReuse()
        cachedDisplayName = ""
        // Scrolled away mid-rename: end that rename, keeping what was typed, before the field shows another item.
        (nameField.delegate as? RenameEditor)?.commit()
    }

    func setName(_ name: String) {
        cachedDisplayName = name
        guard nameField.currentEditor() == nil else { return }
        nameField.stringValue = name
        nameField.lineBreakMode = .forName(name)
    }
}
