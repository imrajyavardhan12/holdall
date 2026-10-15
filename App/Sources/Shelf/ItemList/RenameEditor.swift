import AppKit
import ShelfCore

/// Edits a name label in place, the way Finder does: the base name is selected, Return or clicking
/// elsewhere commits, Escape cancels. The label shows the display name again when editing ends.
@MainActor
final class RenameEditor: NSObject, NSTextFieldDelegate {
    private weak var field: NSTextField?
    private let fileName: String
    private let displayName: String
    private let restoredTextColor: NSColor?
    private let onCommit: (String) -> Void
    private let onFinish: () -> Void
    private var isFinished = false

    /// - Parameters:
    ///   - onCommit: Called with the typed name when it differs from `fileName`.
    ///   - onFinish: Called once editing has ended, committed or not.
    init(
        field: NSTextField, fileName: String, displayName: String, onCommit: @escaping (String) -> Void,
        onFinish: @escaping () -> Void
    ) {
        self.field = field
        self.fileName = fileName
        self.displayName = displayName
        self.restoredTextColor = field.textColor
        self.onCommit = onCommit
        self.onFinish = onFinish
    }

    func begin() {
        guard let field else { return }
        field.stringValue = fileName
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
        field.currentEditor()?.selectedRange = FileRename.baseNameRange(of: fileName)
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
        if commit, proposed != fileName {
            onCommit(proposed)
        }
        onFinish()
    }
}
