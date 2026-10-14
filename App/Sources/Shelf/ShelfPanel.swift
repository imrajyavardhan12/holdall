import AppKit

/// The borderless floating window that hosts a shelf.
///
/// It is a non-activating panel: showing it, or dropping onto it, never pulls focus away from the
/// app the user is dragging from. It floats above normal windows and follows the user across
/// Spaces and into full-screen apps.
final class ShelfPanel: NSPanel {
    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        animationBehavior = .utilityWindow
    }

    // Needed so the shelf can receive key events (Escape, Quick Look) once the user clicks it.
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}
