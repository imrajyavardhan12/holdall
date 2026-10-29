import Activation
import AppKit
import SwiftUI

/// A button that shows a global shortcut and records a new one: click it, then press the keys. Escape cancels;
/// Delete on its own clears the shortcut. Losing focus cancels too.
@MainActor
final class ShortcutRecorderButton: NSButton {
    /// The recorder waiting for keys, if one is. Holdall's own registered shortcuts reach the app as hot key events,
    /// not key presses, so the app delegate hands those to it (`finishRecording`) instead of acting on them.
    private(set) static weak var recording: ShortcutRecorderButton?

    var shortcut: Activation.KeyboardShortcut? {
        didSet { updateTitle() }
    }
    /// Called with the keys pressed, or `nil` when the user cleared the shortcut. Choosing whether to take it is up
    /// to the receiver.
    var onRecord: ((Activation.KeyboardShortcut?) -> Void)?

    private(set) var isRecording = false {
        didSet { updateTitle() }
    }
    /// Modifiers held while recording, shown before a key completes the shortcut.
    private var heldModifiers: Activation.KeyboardShortcut.Modifiers = [] {
        didSet { updateTitle() }
    }

    init() {
        super.init(frame: .zero)
        bezelStyle = .push
        setButtonType(.momentaryPushIn)
        target = self
        action = #selector(toggleRecording)
        updateTitle()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var acceptsFirstResponder: Bool { true }

    override func resignFirstResponder() -> Bool {
        stopRecording()
        return super.resignFirstResponder()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { stopRecording() }
    }

    @objc private func toggleRecording() {
        if isRecording {
            stopRecording()
        } else {
            startRecording()
        }
    }

    func startRecording() {
        guard isEnabled, let window, window.makeFirstResponder(self) else { return }
        Self.recording?.stopRecording()
        Self.recording = self
        heldModifiers = []
        isRecording = true
    }

    func stopRecording() {
        guard isRecording else { return }
        isRecording = false
        if Self.recording === self { Self.recording = nil }
    }

    /// Ends recording with these keys, as if pressed.
    func finishRecording(_ shortcut: Activation.KeyboardShortcut) {
        guard isRecording else { return }
        stopRecording()
        onRecord?(shortcut)
    }

    // Shortcuts with ⌘ or ⌃ arrive here first; the rest through `keyDown`.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard isRecording, event.type == .keyDown else { return super.performKeyEquivalent(with: event) }
        record(event)
        return true
    }

    override func keyDown(with event: NSEvent) {
        guard isRecording else {
            super.keyDown(with: event)
            return
        }
        record(event)
    }

    override func flagsChanged(with event: NSEvent) {
        if isRecording {
            heldModifiers = Activation.KeyboardShortcut.Modifiers(eventFlags: event.modifierFlags)
        }
        super.flagsChanged(with: event)
    }

    private func record(_ event: NSEvent) {
        let modifiers = Activation.KeyboardShortcut.Modifiers(eventFlags: event.modifierFlags)
        switch (event.keyCode, modifiers.isEmpty) {
        case (Self.escape, true):
            stopRecording()
        case (Self.delete, true), (Self.forwardDelete, true):
            stopRecording()
            onRecord?(nil)
        default:
            finishRecording(Activation.KeyboardShortcut(keyCode: event.keyCode, modifiers: modifiers))
        }
    }

    private static let escape: UInt16 = 0x35
    private static let delete: UInt16 = 0x33
    private static let forwardDelete: UInt16 = 0x75

    private func updateTitle() {
        if isRecording {
            title = heldModifiers.isEmpty ? "Type Shortcut" : heldModifiers.displayString + "…"
            bezelColor = .controlAccentColor
        } else {
            title = shortcut?.displayString ?? "Record Shortcut"
            bezelColor = nil
        }
        setAccessibilityValue(shortcut?.displayString ?? "None")
    }
}

/// `ShortcutRecorderButton` in SwiftUI.
struct ShortcutRecorder: NSViewRepresentable {
    let action: ShortcutAction
    let shortcut: Activation.KeyboardShortcut?
    let onRecord: (Activation.KeyboardShortcut?) -> Void

    func makeNSView(context: Context) -> ShortcutRecorderButton {
        let button = ShortcutRecorderButton()
        button.identifier = NSUserInterfaceItemIdentifier("shortcut.\(action.rawValue)")
        button.setAccessibilityLabel(action.settingsTitle)
        return button
    }

    func updateNSView(_ button: ShortcutRecorderButton, context: Context) {
        button.shortcut = shortcut
        button.onRecord = onRecord
        button.isEnabled = context.environment.isEnabled
        if !button.isEnabled { button.stopRecording() }
    }
}

extension Activation.KeyboardShortcut.Modifiers {
    init(eventFlags: NSEvent.ModifierFlags) {
        self = []
        if eventFlags.contains(.control) { insert(.control) }
        if eventFlags.contains(.option) { insert(.option) }
        if eventFlags.contains(.shift) { insert(.shift) }
        if eventFlags.contains(.command) { insert(.command) }
    }
}
