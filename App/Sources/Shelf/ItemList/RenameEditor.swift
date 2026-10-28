import AppKit
import ShelfCore

/// Edits a name label in place, the way Finder does: the name (or a file's base name) is selected, Return or
/// clicking elsewhere commits, Escape cancels. The label shows its own text again when editing ends.
@MainActor
final class RenameEditor: NSObject, NSTextFieldDelegate {
    private weak var field: NSTextField?
    private let editableName: String
    /// The part of `editableName` selected when editing begins.
    private let selection: NSRange
    private let displayName: String
    private let restoredTextColor: NSColor?
    private let onCommit: (String) -> Void
    private let onFinish: () -> Void
    private var isFinished = false

    /// - Parameters:
    ///   - text: What editing starts from, all of it selected.
    ///   - displayName: What the label shows again once editing ends.
    ///   - onCommit: Called with the typed text when it changed.
    ///   - onFinish: Called once editing has ended, committed or not.
    init(
        field: NSTextField, text: String, selection: NSRange? = nil, displayName: String,
        onCommit: @escaping (String) -> Void, onFinish: @escaping () -> Void
    ) {
        self.field = field
        editableName = text
        self.selection = selection ?? NSRange(location: 0, length: text.utf16.count)
        self.displayName = displayName
        self.restoredTextColor = field.textColor
        self.onCommit = onCommit
        self.onFinish = onFinish
    }

    /// Edits a file's name, its base name selected. A hidden extension (links) is not shown while editing, so the
    /// typed name passed to `onCommit` may lack it; `FileRename.resolvedName` adds it back.
    convenience init(
        field: NSTextField, fileName: String, displayName: String, onCommit: @escaping (String) -> Void,
        onFinish: @escaping () -> Void
    ) {
        let editable = FileRename.editableName(fileName: fileName, displayName: displayName)
        // With the extension hidden, all of the edited text is the base name.
        let selection =
            editable != fileName
            ? NSRange(location: 0, length: editable.utf16.count) : FileRename.baseNameRange(of: editable)
        self.init(
            field: field, text: editable, selection: selection, displayName: displayName, onCommit: onCommit,
            onFinish: onFinish)
    }

    func begin() {
        guard let field else { return }
        field.stringValue = editableName
        field.isEditable = true
        field.isSelectable = true
        field.drawsBackground = true
        field.backgroundColor = .textBackgroundColor
        field.textColor = .textColor
        field.focusRingType = .exterior
        field.delegate = self
        guard field.window?.makeFirstResponder(field) == true else {
            finish(commit: false)
            return
        }
        field.currentEditor()?.selectedRange = selection
    }

    /// Ends editing, keeping what was typed.
    func commit() { finish(commit: true) }

    func cancel() { finish(commit: false) }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            cancel()
            return true
        }
        return false
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        finish(commit: true)
    }

    private func finish(commit: Bool) {
        guard !isFinished else { return }
        isFinished = true
        guard let field else {
            onFinish()
            return
        }
        let proposed = field.stringValue
        field.delegate = nil
        if field.currentEditor() != nil {
            field.abortEditing()
        }
        field.isEditable = false
        field.isSelectable = false
        field.drawsBackground = false
        field.textColor = restoredTextColor
        field.stringValue = displayName
        if commit, proposed != editableName {
            onCommit(proposed)
        }
        onFinish()
    }
}
