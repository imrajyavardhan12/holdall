import AppKit
import ShelfCore

/// The command palette (ADR 0021): a search field over the actions for some items. Typing filters them, ↑↓ choose,
/// Return or a click runs one, Esc closes it. Dimmed actions say why on a second line.
@MainActor
final class CommandPaletteView: NSView {
    /// Runs the action chosen; the palette has closed by then.
    var onRun: ((ShelfAction) -> Void)?
    var onClose: (() -> Void)?

    private let backdrop = NSVisualEffectView()
    private let searchField = NSSearchField()
    private let scrollView = NSScrollView()
    private let table = PaletteTable()
    private let emptyLabel = NSTextField(labelWithString: "No matching actions")
    private var choices: [ActionRunner.Choice] = []
    private var shown: [ActionRunner.Choice] = []

    private static let rowHeight: CGFloat = 28
    private static let rowWithReasonHeight: CGFloat = 42

    override init(frame: NSRect) {
        super.init(frame: frame)
        configure()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows `choices` for `subject` ("3 items"), nothing typed, the first enabled one selected.
    func show(_ choices: [ActionRunner.Choice], for subject: String) {
        self.choices = choices
        searchField.stringValue = ""
        searchField.placeholderString = "Actions for \(subject)"
        filter()
    }

    func focus() {
        window?.makeFirstResponder(searchField)
    }

    /// Subtle entrance animation when the palette opens, respecting Reduce Motion.
    func animateIn() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        alphaValue = 0
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().alphaValue = 1
        }
    }

    #if DEBUG
        /// What is listed, for the QA hook and snapshots.
        var debugTitles: [String] { shown.map(\.title) }
        func debugType(_ text: String) {
            searchField.stringValue = text
            filter()
        }
        func debugRunSelected() { runSelected() }
    #endif

    private func configure() {
        backdrop.material = .popover
        backdrop.blendingMode = .withinWindow
        backdrop.state = .active
        backdrop.wantsLayer = true
        backdrop.layer?.cornerRadius = 14
        backdrop.layer?.cornerCurve = .continuous
        backdrop.layer?.masksToBounds = true
        backdrop.layer?.borderWidth = 0.5
        backdrop.layer?.borderColor = NSColor.separatorColor.cgColor

        searchField.focusRingType = .none
        searchField.font = .systemFont(ofSize: 13.5)
        searchField.delegate = self
        searchField.sendsSearchStringImmediately = true
        searchField.setAccessibilityLabel("Search actions")

        let column = NSTableColumn(identifier: .init("action"))
        table.addTableColumn(column)
        table.headerView = nil
        table.backgroundColor = .clear
        table.style = .plain
        table.intercellSpacing = NSSize(width: 0, height: 2)
        table.selectionHighlightStyle = .regular
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)
        table.refusesFirstResponder = true
        table.onHoverRow = { [weak self] row in self?.select(row) }
        table.setAccessibilityLabel("Actions")
        scrollView.documentView = table
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true

        emptyLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.alignment = .center
        emptyLabel.isHidden = true

        addSubview(backdrop)
        for view in [searchField, scrollView, emptyLabel] {
            backdrop.addSubview(view)
        }
        for view in [backdrop, searchField, scrollView, emptyLabel] {
            view.translatesAutoresizingMaskIntoConstraints = false
        }
        NSLayoutConstraint.activate([
            backdrop.topAnchor.constraint(equalTo: topAnchor),
            backdrop.bottomAnchor.constraint(equalTo: bottomAnchor),
            backdrop.leadingAnchor.constraint(equalTo: leadingAnchor),
            backdrop.trailingAnchor.constraint(equalTo: trailingAnchor),
            searchField.topAnchor.constraint(equalTo: backdrop.topAnchor, constant: 10),
            searchField.leadingAnchor.constraint(equalTo: backdrop.leadingAnchor, constant: 10),
            searchField.trailingAnchor.constraint(equalTo: backdrop.trailingAnchor, constant: -10),
            scrollView.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 8),
            scrollView.leadingAnchor.constraint(equalTo: backdrop.leadingAnchor, constant: 6),
            scrollView.trailingAnchor.constraint(equalTo: backdrop.trailingAnchor, constant: -6),
            scrollView.bottomAnchor.constraint(equalTo: backdrop.bottomAnchor, constant: -6),
            emptyLabel.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),
        ])
    }

    private func filter() {
        let candidates = choices.map {
            ActionSearch.Candidate(id: $0.action, title: $0.title, keywords: $0.action.keywords)
        }
        let order = ActionSearch.rank(searchField.stringValue, candidates, recent: ActionRunner.recent)
        let byAction = Dictionary(choices.map { ($0.action, $0) }, uniquingKeysWith: { first, _ in first })
        shown = order.compactMap { byAction[$0] }
        emptyLabel.isHidden = !shown.isEmpty
        table.reloadData()
        let first = shown.firstIndex(where: \.isEnabled) ?? (shown.isEmpty ? nil : 0)
        select(first)
    }

    private func select(_ row: Int?) {
        guard let row, shown.indices.contains(row) else {
            table.deselectAll(nil)
            return
        }
        table.selectRowIndexes([row], byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    private func moveSelection(by step: Int) {
        guard !shown.isEmpty else { return }
        let current = table.selectedRow
        let next = current < 0 ? (step > 0 ? 0 : shown.count - 1) : (current + step + shown.count) % shown.count
        select(next)
    }

    private func runSelected() {
        let row = table.selectedRow
        guard shown.indices.contains(row) else {
            NSSound.beep()
            return
        }
        let choice = shown[row]
        guard choice.isEnabled else {
            NSSound.beep()
            return
        }
        onRun?(choice.action)
    }

    @objc private func clicked() {
        guard table.clickedRow >= 0 else { return }
        select(table.clickedRow)
        runSelected()
    }
}

extension CommandPaletteView: NSSearchFieldDelegate {
    func controlTextDidChange(_ notification: Notification) {
        filter()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(moveDown(_:)):
            moveSelection(by: 1)
        case #selector(moveUp(_:)):
            moveSelection(by: -1)
        case #selector(insertNewline(_:)):
            runSelected()
        case #selector(cancelOperation(_:)):
            onClose?()
        default:
            return false
        }
        return true
    }
}

extension CommandPaletteView: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int { shown.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        shown[row].refusal == nil ? Self.rowHeight : Self.rowWithReasonHeight
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        PaletteRowView()
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let choice = shown[row]
        let cell =
            (tableView.makeView(withIdentifier: PaletteCell.identifier, owner: nil) as? PaletteCell) ?? PaletteCell()
        cell.show(choice)
        return cell
    }
}

/// A table that never takes the keyboard from the search field, and highlights the row under the pointer.
private final class PaletteTable: NSTableView {
    var onHoverRow: ((Int) -> Void)?
    private var hoveredRow = -1

    override var acceptsFirstResponder: Bool { false }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self))
    }

    override func mouseMoved(with event: NSEvent) {
        let row = row(at: convert(event.locationInWindow, from: nil))
        guard row >= 0, row != hoveredRow else { return }
        hoveredRow = row
        onHoverRow?(row)
    }

    override func mouseExited(with event: NSEvent) {
        hoveredRow = -1
    }
}

/// The chosen row, in the accent color as a menu shows it, whether or not the table has the keyboard (it never does:
/// the search field keeps it).
private final class PaletteRowView: NSTableRowView {
    override var isEmphasized: Bool {
        get { true }
        set {}
    }

    override func drawSelection(in dirtyRect: NSRect) {
        NSColor.selectedContentBackgroundColor.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 0), xRadius: 7, yRadius: 7).fill()
    }
}

private final class PaletteCell: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("PaletteCell")
    private let iconView = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let reason = NSTextField(labelWithString: "")
    private let shortcut = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        iconView.imageScaling = .scaleProportionallyDown
        iconView.setContentHuggingPriority(.required, for: .horizontal)

        title.font = .systemFont(ofSize: 13)
        title.lineBreakMode = .byTruncatingTail
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        reason.font = .systemFont(ofSize: 11)
        reason.textColor = .secondaryLabelColor
        reason.lineBreakMode = .byTruncatingTail
        reason.maximumNumberOfLines = 1

        shortcut.font = .systemFont(ofSize: 11, weight: .medium)
        shortcut.alignment = .right
        shortcut.setContentHuggingPriority(.required, for: .horizontal)
        shortcut.setContentCompressionResistancePriority(.required, for: .horizontal)

        let textStack = NSStackView(views: [title, reason])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 1

        let row = NSStackView(views: [iconView, textStack, shortcut])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 16),
            iconView.heightAnchor.constraint(equalToConstant: 16),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        textField = title
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private var isEnabled = true

    /// On the chosen row, text and icons in the colors that read on the accent color.
    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { applyColors() }
    }

    private func applyColors() {
        let chosen = backgroundStyle == .emphasized
        title.textColor =
            chosen
            ? .alternateSelectedControlTextColor.withAlphaComponent(isEnabled ? 1 : 0.6)
            : isEnabled ? .labelColor : .tertiaryLabelColor
        iconView.contentTintColor =
            chosen
            ? .alternateSelectedControlTextColor.withAlphaComponent(isEnabled ? 0.9 : 0.5)
            : isEnabled ? .secondaryLabelColor : .tertiaryLabelColor
        shortcut.textColor =
            chosen
            ? .alternateSelectedControlTextColor.withAlphaComponent(0.8)
            : .tertiaryLabelColor
        reason.textColor = chosen ? .alternateSelectedControlTextColor.withAlphaComponent(0.8) : .secondaryLabelColor
    }

    func show(_ choice: ActionRunner.Choice) {
        iconView.image = NSImage(systemSymbolName: choice.action.symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .medium))
        title.stringValue = choice.title
        shortcut.stringValue = choice.action.shortcutHint ?? ""
        shortcut.isHidden = choice.action.shortcutHint == nil || choice.refusal != nil
        isEnabled = choice.isEnabled
        applyColors()
        reason.stringValue = choice.refusal ?? ""
        reason.toolTip = choice.refusal
        reason.isHidden = choice.refusal == nil
        setAccessibilityLabel(choice.refusal.map { "\(choice.title), unavailable: \($0)" } ?? choice.title)
    }
}
