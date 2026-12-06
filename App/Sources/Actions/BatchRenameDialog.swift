import AppKit
import ShelfCore

/// Native macOS modal dialog for Batch Rename with live preview (ADR 0006, ADR 0021).
///
/// Works strictly on in-memory filenames with zero main-thread disk I/O.
@MainActor
enum BatchRenameDialog {
    static func prompt(for inputs: [BatchRename.Input], skippedCount: Int) -> BatchRename.Plan? {
        guard !inputs.isEmpty else { return nil }

        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = inputs.count == 1 ? "Batch Rename 1 Item" : "Batch Rename \(inputs.count) Items"
        if skippedCount > 0 {
            let noun = skippedCount == 1 ? "user file" : "user files"
            alert.informativeText =
                "\(skippedCount) \(noun) won’t be renamed. Only items Holdall created can be renamed."
        } else {
            alert.informativeText = "Preview changes below. Original file extensions are always preserved."
        }

        let renameButton = alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")

        let accessory = AccessoryView(inputs: inputs) { canApply in
            renameButton.isEnabled = canApply
        }
        alert.accessoryView = accessory
        alert.window.initialFirstResponder = accessory.initialFirstResponder
        renameButton.isEnabled = accessory.currentPlan.canApply

        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let plan = accessory.currentPlan
        return plan.canApply ? plan : nil
    }
}

@MainActor
private final class AccessoryView: NSView, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private enum Mode: Int {
        case replace = 0
        case addText = 1
        case format = 2
    }

    private let inputs: [BatchRename.Input]
    private let onValidityChange: (Bool) -> Void
    private(set) var currentPlan: BatchRename.Plan

    private let modeControl = NSSegmentedControl(
        labels: ["Replace Text", "Add Text", "Format"], trackingMode: .selectOne, target: nil, action: nil)

    // Replace controls
    private let replaceGroup = NSView()
    private let findField = NSTextField()
    private let replaceField = NSTextField()
    private let caseSensitiveCheckbox = NSButton(checkboxWithTitle: "Case sensitive", target: nil, action: nil)

    // Add Text controls
    private let addGroup = NSView()
    private let addTextField = NSTextField()
    private let positionControl = NSSegmentedControl(
        labels: ["Before Name", "After Name"], trackingMode: .selectOne, target: nil, action: nil)

    // Format controls
    private let formatGroup = NSView()
    private let baseNameField = NSTextField()
    private let startNumberField = NSTextField()

    // Live preview table
    private let scrollView = NSScrollView()
    private let tableView = NSTableView()
    private let summaryLabel = NSTextField(labelWithString: "")

    var initialFirstResponder: NSView { findField }

    init(inputs: [BatchRename.Input], onValidityChange: @escaping (Bool) -> Void) {
        self.inputs = inputs
        self.onValidityChange = onValidityChange
        self.currentPlan = BatchRename.plan(for: inputs, rule: .replace(find: "", with: ""))
        super.init(frame: NSRect(x: 0, y: 0, width: 440, height: 292))
        configureSubviews()
        recomputePlan()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func configureSubviews() {
        modeControl.selectedSegment = Mode.replace.rawValue
        modeControl.target = self
        modeControl.action = #selector(modeChanged)
        modeControl.translatesAutoresizingMaskIntoConstraints = false
        modeControl.setAccessibilityLabel("Rename mode")
        addSubview(modeControl)

        configureReplaceGroup()
        configureAddGroup()
        configureFormatGroup()
        configurePreviewTable()

        summaryLabel.font = .systemFont(ofSize: 11)
        summaryLabel.textColor = .secondaryLabelColor
        summaryLabel.lineBreakMode = .byTruncatingTail
        summaryLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(summaryLabel)

        for group in [replaceGroup, addGroup, formatGroup] {
            group.translatesAutoresizingMaskIntoConstraints = false
            addSubview(group)
            NSLayoutConstraint.activate([
                group.topAnchor.constraint(equalTo: modeControl.bottomAnchor, constant: 12),
                group.leadingAnchor.constraint(equalTo: leadingAnchor),
                group.trailingAnchor.constraint(equalTo: trailingAnchor),
                group.heightAnchor.constraint(equalToConstant: 82),
            ])
        }

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scrollView)

        NSLayoutConstraint.activate([
            modeControl.topAnchor.constraint(equalTo: topAnchor),
            modeControl.centerXAnchor.constraint(equalTo: centerXAnchor),

            scrollView.topAnchor.constraint(equalTo: replaceGroup.bottomAnchor, constant: 10),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.heightAnchor.constraint(equalToConstant: 142),

            summaryLabel.topAnchor.constraint(equalTo: scrollView.bottomAnchor, constant: 6),
            summaryLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            summaryLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
        ])

        updateVisibleGroup()
    }

    private func configureReplaceGroup() {
        let findLabel = makeRowLabel("Find:")
        findField.placeholderString = "Text in file name"
        findField.delegate = self
        findField.setAccessibilityLabel("Find text")

        let replaceLabel = makeRowLabel("Replace with:")
        replaceField.placeholderString = "Replacement text"
        replaceField.delegate = self
        replaceField.setAccessibilityLabel("Replacement text")

        caseSensitiveCheckbox.target = self
        caseSensitiveCheckbox.action = #selector(ruleChanged)
        caseSensitiveCheckbox.font = .systemFont(ofSize: 12)

        for view: NSView in [findLabel, findField, replaceLabel, replaceField, caseSensitiveCheckbox] {
            view.translatesAutoresizingMaskIntoConstraints = false
            replaceGroup.addSubview(view)
        }

        NSLayoutConstraint.activate([
            findLabel.leadingAnchor.constraint(equalTo: replaceGroup.leadingAnchor),
            findLabel.widthAnchor.constraint(equalToConstant: 86),
            findLabel.centerYAnchor.constraint(equalTo: findField.centerYAnchor),
            findField.topAnchor.constraint(equalTo: replaceGroup.topAnchor),
            findField.leadingAnchor.constraint(equalTo: findLabel.trailingAnchor, constant: 8),
            findField.trailingAnchor.constraint(equalTo: replaceGroup.trailingAnchor),

            replaceLabel.leadingAnchor.constraint(equalTo: replaceGroup.leadingAnchor),
            replaceLabel.widthAnchor.constraint(equalToConstant: 86),
            replaceLabel.centerYAnchor.constraint(equalTo: replaceField.centerYAnchor),
            replaceField.topAnchor.constraint(equalTo: findField.bottomAnchor, constant: 8),
            replaceField.leadingAnchor.constraint(equalTo: replaceLabel.trailingAnchor, constant: 8),
            replaceField.trailingAnchor.constraint(equalTo: replaceGroup.trailingAnchor),

            caseSensitiveCheckbox.topAnchor.constraint(equalTo: replaceField.bottomAnchor, constant: 8),
            caseSensitiveCheckbox.leadingAnchor.constraint(equalTo: replaceField.leadingAnchor),
        ])
    }

    private func configureAddGroup() {
        let textLabel = makeRowLabel("Add text:")
        addTextField.placeholderString = "Prefix or suffix"
        addTextField.delegate = self
        addTextField.setAccessibilityLabel("Text to add")

        let whereLabel = makeRowLabel("Position:")
        positionControl.selectedSegment = 0
        positionControl.target = self
        positionControl.action = #selector(ruleChanged)
        positionControl.setAccessibilityLabel("Text position")

        for view: NSView in [textLabel, addTextField, whereLabel, positionControl] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addGroup.addSubview(view)
        }

        NSLayoutConstraint.activate([
            textLabel.leadingAnchor.constraint(equalTo: addGroup.leadingAnchor),
            textLabel.widthAnchor.constraint(equalToConstant: 86),
            textLabel.centerYAnchor.constraint(equalTo: addTextField.centerYAnchor),
            addTextField.topAnchor.constraint(equalTo: addGroup.topAnchor),
            addTextField.leadingAnchor.constraint(equalTo: textLabel.trailingAnchor, constant: 8),
            addTextField.trailingAnchor.constraint(equalTo: addGroup.trailingAnchor),

            whereLabel.leadingAnchor.constraint(equalTo: addGroup.leadingAnchor),
            whereLabel.widthAnchor.constraint(equalToConstant: 86),
            whereLabel.centerYAnchor.constraint(equalTo: positionControl.centerYAnchor),
            positionControl.topAnchor.constraint(equalTo: addTextField.bottomAnchor, constant: 10),
            positionControl.leadingAnchor.constraint(equalTo: whereLabel.trailingAnchor, constant: 8),
        ])
    }

    private func configureFormatGroup() {
        let nameLabel = makeRowLabel("Custom name:")
        baseNameField.placeholderString = "Photo"
        baseNameField.delegate = self
        baseNameField.setAccessibilityLabel("Custom base name")

        let startLabel = makeRowLabel("Start numbers:")
        let formatter = NumberFormatter()
        formatter.numberStyle = .none
        formatter.minimum = 0
        formatter.maximum = 999_999
        formatter.allowsFloats = false
        startNumberField.formatter = formatter
        startNumberField.stringValue = "1"
        startNumberField.delegate = self
        startNumberField.setAccessibilityLabel("Starting number")

        for view: NSView in [nameLabel, baseNameField, startLabel, startNumberField] {
            view.translatesAutoresizingMaskIntoConstraints = false
            formatGroup.addSubview(view)
        }

        NSLayoutConstraint.activate([
            nameLabel.leadingAnchor.constraint(equalTo: formatGroup.leadingAnchor),
            nameLabel.widthAnchor.constraint(equalToConstant: 86),
            nameLabel.centerYAnchor.constraint(equalTo: baseNameField.centerYAnchor),
            baseNameField.topAnchor.constraint(equalTo: formatGroup.topAnchor),
            baseNameField.leadingAnchor.constraint(equalTo: nameLabel.trailingAnchor, constant: 8),
            baseNameField.trailingAnchor.constraint(equalTo: formatGroup.trailingAnchor),

            startLabel.leadingAnchor.constraint(equalTo: formatGroup.leadingAnchor),
            startLabel.widthAnchor.constraint(equalToConstant: 86),
            startLabel.centerYAnchor.constraint(equalTo: startNumberField.centerYAnchor),
            startNumberField.topAnchor.constraint(equalTo: baseNameField.bottomAnchor, constant: 8),
            startNumberField.leadingAnchor.constraint(equalTo: startLabel.trailingAnchor, constant: 8),
            startNumberField.widthAnchor.constraint(equalToConstant: 84),
        ])
    }

    private func configurePreviewTable() {
        let currentColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("current"))
        currentColumn.title = "Current Name"
        currentColumn.width = 202
        currentColumn.resizingMask = .autoresizingMask

        let newColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("new"))
        newColumn.title = "New Name"
        newColumn.width = 216
        newColumn.resizingMask = .autoresizingMask

        tableView.addTableColumn(currentColumn)
        tableView.addTableColumn(newColumn)
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.rowHeight = 20
        tableView.allowsEmptySelection = true
        tableView.allowsMultipleSelection = false
        tableView.selectionHighlightStyle = .none
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tableView.dataSource = self
        tableView.delegate = self
        tableView.setAccessibilityLabel("Rename preview")

        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .bezelBorder
        scrollView.autohidesScrollers = true
    }

    private func makeRowLabel(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.alignment = .right
        label.font = .systemFont(ofSize: 12)
        label.textColor = .secondaryLabelColor
        return label
    }

    private var activeMode: Mode {
        Mode(rawValue: modeControl.selectedSegment) ?? .replace
    }

    private func currentRule() -> BatchRename.Rule {
        switch activeMode {
        case .replace:
            return .replace(
                find: findField.stringValue,
                with: replaceField.stringValue,
                caseSensitive: caseSensitiveCheckbox.state == .on)
        case .addText:
            let position: BatchRename.Position = positionControl.selectedSegment == 0 ? .beforeName : .afterName
            return .addText(addTextField.stringValue, position: position)
        case .format:
            let start = max(0, Int(startNumberField.stringValue.trimmingCharacters(in: .whitespaces)) ?? 1)
            return .format(baseName: baseNameField.stringValue, startNumber: start)
        }
    }

    private func updateVisibleGroup() {
        let mode = activeMode
        replaceGroup.isHidden = mode != .replace
        addGroup.isHidden = mode != .addText
        formatGroup.isHidden = mode != .format
    }

    private func recomputePlan() {
        currentPlan = BatchRename.plan(for: inputs, rule: currentRule())
        tableView.reloadData()
        if currentPlan.invalidCount > 0 {
            let noun = currentPlan.invalidCount == 1 ? "invalid name" : "invalid names"
            summaryLabel.stringValue = "\(currentPlan.invalidCount) \(noun) — fix before renaming"
            summaryLabel.textColor = .systemRed
        } else if currentPlan.changedCount == 0 {
            summaryLabel.stringValue = "No changes yet"
            summaryLabel.textColor = .secondaryLabelColor
        } else {
            let total = inputs.count
            let noun = total == 1 ? "item" : "items"
            summaryLabel.stringValue = "\(currentPlan.changedCount) of \(total) \(noun) will be renamed"
            summaryLabel.textColor = .secondaryLabelColor
        }
        onValidityChange(currentPlan.canApply)
    }

    @objc private func modeChanged() {
        updateVisibleGroup()
        recomputePlan()
        let nextFocus: NSView =
            switch activeMode {
            case .replace: findField
            case .addText: addTextField
            case .format: baseNameField
            }
        window?.makeFirstResponder(nextFocus)
    }

    @objc private func ruleChanged() {
        recomputePlan()
    }

    func controlTextDidChange(_ obj: Notification) {
        recomputePlan()
    }

    // MARK: NSTableViewDataSource & NSTableViewDelegate

    func numberOfRows(in tableView: NSTableView) -> Int {
        currentPlan.entries.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row < currentPlan.entries.count, let id = tableColumn?.identifier else { return nil }
        let entry = currentPlan.entries[row]
        let cell =
            (tableView.makeView(withIdentifier: id, owner: self) as? NSTextField)
            ?? {
                let field = NSTextField(labelWithString: "")
                field.identifier = id
                field.lineBreakMode = .byTruncatingMiddle
                field.font = .systemFont(ofSize: 12)
                return field
            }()

        if id.rawValue == "current" {
            cell.stringValue = entry.originalDisplayName
            cell.textColor = .secondaryLabelColor
            cell.font = .systemFont(ofSize: 12)
        } else {
            switch entry.status {
            case .unchanged:
                cell.stringValue = entry.originalDisplayName
                cell.textColor = .tertiaryLabelColor
                cell.font = .systemFont(ofSize: 12)
            case .rename(_, let displayName):
                cell.stringValue = displayName
                cell.textColor = .labelColor
                cell.font = .systemFont(ofSize: 12, weight: .medium)
            case .invalid(let failure):
                cell.stringValue = BatchRename.reason(for: failure)
                cell.textColor = .systemRed
                cell.font = .systemFont(ofSize: 12, weight: .medium)
            }
        }
        return cell
    }
}
