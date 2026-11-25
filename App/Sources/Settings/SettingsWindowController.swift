import AppKit
import SwiftUI

/// The settings window (ADR 0012): one instance, opened from the menu bar, with a pane per toolbar tab.
@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    enum Pane: Int, CaseIterable {
        case general
        case shelves
        case shortcuts
        case folders
    }

    static let paneWidth: CGFloat = 480

    let model: SettingsModel
    /// Called before the window shows, so what it shows is current (shortcuts another app held may be free now).
    var willShow: (() -> Void)?
    private let tabs = NSTabViewController()

    let folders: WatchedFolders
    let savedFolders: SavedFolders

    init(model: SettingsModel, folders: WatchedFolders, savedFolders: SavedFolders) {
        self.folders = folders
        self.savedFolders = savedFolders
        self.model = model
        let preferences = model.preferences
        tabs.tabStyle = .toolbar
        tabs.transitionOptions = [.allowUserInteraction]
        Self.add(GeneralSettingsView(model: model, preferences: preferences), "General", "gearshape", to: tabs)
        Self.add(ShelvesSettingsView(preferences: preferences), "Shelves", "tray.2", to: tabs)
        Self.add(ShortcutsSettingsView(model: model, preferences: preferences), "Shortcuts", "keyboard", to: tabs)
        Self.add(
            FoldersSettingsView(folders: folders, savedFolders: savedFolders), "Folders", "folder.badge.gearshape",
            to: tabs)

        let window = SettingsWindow(contentViewController: tabs)
        window.styleMask = [.titled, .closable]
        window.toolbarStyle = .preference
        // A menu-bar app's window opens where the user is: on the current Space, over a full-screen app.
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        window.center()
        window.setFrameAutosaveName("Settings")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private static func add(_ view: some View, _ title: String, _ symbol: String, to tabs: NSTabViewController) {
        let hosting = NSHostingController(rootView: view)
        hosting.sizingOptions = [.preferredContentSize]
        // The tab view controller titles the window after the selected pane.
        hosting.title = title
        let item = NSTabViewItem(viewController: hosting)
        item.label = title
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        tabs.addTabViewItem(item)
    }

    var pane: Pane {
        get { Pane(rawValue: tabs.selectedTabViewItemIndex) ?? .general }
        set { tabs.selectedTabViewItemIndex = newValue.rawValue }
    }

    /// Brings the window to the front, and Holdall with it: as a menu-bar app it isn't active otherwise, and a
    /// window of an inactive app can't take key presses (shortcut recording).
    func show(_ pane: Pane? = nil) {
        willShow?()
        model.refresh()
        if let pane { self.pane = pane }
        NSApp.activate()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        model.refresh()
    }

    // A recording ends when the user turns to another app or closes the window, or Holdall's own shortcuts would go
    // on being taken as keys for a recorder no one sees (`AppDelegate.perform`).
    func windowDidResignKey(_ notification: Notification) {
        ShortcutRecorderButton.recording?.stopRecording()
    }

    func windowWillClose(_ notification: Notification) {
        ShortcutRecorderButton.recording?.stopRecording()
    }
}

/// Closes with ⌘W. Holdall has no main menu to give it the usual Close item, and adding one would bring ⌘Q and ⌘W
/// to shelves too.
private final class SettingsWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if super.performKeyEquivalent(with: event) { return true }
        guard event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
            event.charactersIgnoringModifiers == "w"
        else { return false }
        performClose(nil)
        return true
    }
}
