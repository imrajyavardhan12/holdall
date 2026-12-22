import Activation
import AppKit
import ShelfCore

/// The menu-bar icon and its menu. The menu is rebuilt each time it opens, so it always reflects
/// current state without observers.
@MainActor
final class StatusItemController: NSObject {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let coordinator: ShelfCoordinator
    private let preferences: Preferences
    private let hotKeys: HotKeyCenter
    private let openSettings: () -> Void
    private let openAbout: () -> Void

    init(
        coordinator: ShelfCoordinator, preferences: Preferences, hotKeys: HotKeyCenter,
        openSettings: @escaping () -> Void, openAbout: @escaping () -> Void
    ) {
        self.coordinator = coordinator
        self.preferences = preferences
        self.hotKeys = hotKeys
        self.openSettings = openSettings
        self.openAbout = openAbout
        super.init()

        updateIcon()
        coordinator.onOpenShelvesChange = { [weak self] in self?.updateIcon() }
        if let button = statusItem.button {
            let dropView = StatusDropView(frame: button.bounds)
            dropView.autoresizingMask = [.width, .height]
            dropView.onHighlightChange = { [weak button] highlighted in
                button?.highlight(highlighted)
            }
            dropView.onDrop = { [weak coordinator] content in
                coordinator?.openShelf(holding: content, at: nil)
            }
            button.addSubview(dropView)
        }
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
    }

    /// The glyph fills in while any shelf is open (ADR 0014).
    private func updateIcon() {
        let open = coordinator.hasOpenShelves
        statusItem.button?.image = MenuBarIcon.image(shelvesOpen: open)
        Log.app.info("Menu bar icon: \(open ? "filled, shelves open" : "outlined", privacy: .public)")
    }

    private func rebuild(_ menu: NSMenu) {
        menu.removeAllItems()

        menu.addItem(shortcut(.newShelf, item("New Shelf", action: #selector(newShelf))))
        menu.addItem(
            shortcut(.newShelfFromClipboard, item("New Shelf from Clipboard", action: #selector(newShelfFromClipboard)))
        )
        menu.addItem(
            shortcut(
                .reopenLastShelf,
                item("Restore Last Shelf", action: #selector(restoreShelf), enabled: coordinator.canRestore)))
        menu.addItem(submenu("Pinned Shelves", items: pinnedItems()))
        menu.addItem(submenu("Recent Shelves", items: recentItems()))
        menu.addItem(
            shortcut(
                .closeAllShelves,
                item("Close All Shelves", action: #selector(closeAllShelves), enabled: coordinator.hasOpenShelves)))
        menu.addItem(.separator())

        menu.addItem(item("Settings…", action: #selector(showSettings), keyEquivalent: ","))
        menu.addItem(.separator())

        menu.addItem(item("About Holdall", action: #selector(showAbout)))
        menu.addItem(item("Check for Updates…", action: #selector(showReleases)))
        menu.addItem(item("Quit Holdall", action: #selector(quit), keyEquivalent: "q"))
    }

    /// Each pinned shelf, checked while it shows; choosing one shows it.
    private func pinnedItems() -> [NSMenuItem] {
        guard let pinned = coordinator.pinnedShelves else {
            return [item("Pinned Shelves Unavailable", action: #selector(showPinnedShelf(_:)), enabled: false)]
        }
        guard !pinned.isEmpty else {
            let none = item("No Pinned Shelves", action: #selector(showPinnedShelf(_:)), enabled: false)
            let hint = item("Right-click a shelf to pin it", action: #selector(showPinnedShelf(_:)), enabled: false)
            return [none, hint]
        }
        return pinned.map { shelf, isOpen in
            let entry = item(
                shelf.label.title(forItemsNamed: shelf.items.map(\.displayName)), action: #selector(showPinnedShelf(_:))
            )
            entry.representedObject = shelf.id
            entry.state = isOpen ? .on : .off
            entry.image = shelf.label.color.map(ShelfController.swatch(for:))
            return entry
        }
    }

    /// The most recently closed shelves; choosing one reopens it, Option-clicking forgets it.
    private func recentItems() -> [NSMenuItem] {
        guard coordinator.remembersShelves else {
            return [
                item("Recent Shelves Unavailable", action: #selector(startRecentOver), enabled: false),
                item("Closed shelves aren’t being kept", action: #selector(startRecentOver), enabled: false),
                .separator(),
                item("Start Over…", action: #selector(startRecentOver)),
            ]
        }
        let recent = coordinator.recentShelves.prefix(Self.recentLimit)
        guard !recent.isEmpty else {
            return [item("No Recent Shelves", action: #selector(restoreRecentShelf(_:)), enabled: false)]
        }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        var items: [NSMenuItem] = []
        for shelf in recent {
            let label = shelf.label ?? ShelfLabel()
            let baseTitle = label.title(forItemsNamed: shelf.items.map(\.displayName))
            let title =
                label.name != nil && shelf.items.count > 1 ? "\(baseTitle) (\(shelf.items.count))" : baseTitle
            let entry = item(title, action: #selector(restoreRecentShelf(_:)))
            entry.representedObject = shelf.id
            entry.toolTip =
                "Closed \(formatter.localizedString(for: shelf.closedAt, relativeTo: Date())) — hold ⌥ to remove"
            entry.image = label.color.map(ShelfController.swatch(for:))
            items.append(entry)

            let remove = item("Remove “\(baseTitle)”", action: #selector(removeRecentShelf(_:)))
            remove.representedObject = shelf.id
            remove.isAlternate = true
            remove.keyEquivalentModifierMask = .option
            items.append(remove)
        }
        items.append(.separator())
        items.append(item("Clear Recent Shelves…", action: #selector(clearRecentShelves)))
        return items
    }

    private static let recentLimit = 10

    /// Shows the action's global shortcut beside its menu item, or says another app holds it.
    private func shortcut(_ action: ShortcutAction, _ entry: NSMenuItem) -> NSMenuItem {
        if let shortcut = hotKeys.registered[action] {
            entry.keyEquivalent = shortcut.keyEquivalent
            entry.keyEquivalentModifierMask = shortcut.modifiers.eventFlags
        } else if hotKeys.refused.contains(action) {
            let taken = preferences.shortcutBindings[action]?.displayString ?? "Its shortcut"
            entry.toolTip = "\(taken) is used by another app"
        }
        return entry
    }

    private func item(_ title: String, action: Selector, enabled: Bool = true, keyEquivalent: String = "") -> NSMenuItem
    {
        let item = NSMenuItem(title: title, action: enabled ? action : nil, keyEquivalent: keyEquivalent)
        item.target = self
        return item
    }

    private func submenu(_ title: String, items: [NSMenuItem]) -> NSMenuItem {
        let parent = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let menu = NSMenu(title: title)
        items.forEach(menu.addItem)
        parent.submenu = menu
        return parent
    }

    // MARK: Actions

    @objc private func newShelf() {
        coordinator.openShelf()
    }

    @objc private func newShelfFromClipboard() {
        if !coordinator.openShelfFromClipboard() {
            NSSound.beep()
        }
    }

    @objc private func showSettings() {
        openSettings()
    }

    @objc private func restoreShelf() {
        if !coordinator.restoreMostRecent() {
            NSSound.beep()
        }
    }

    @objc private func showPinnedShelf(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        coordinator.showPinned(id: id)
    }

    @objc private func restoreRecentShelf(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID, coordinator.restoreRecent(id: id) else {
            NSSound.beep()
            return
        }
    }

    @objc private func removeRecentShelf(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        coordinator.removeRecent(id: id)
    }

    @objc private func startRecentOver() {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Start Recent Shelves over?"
        alert.informativeText =
            "Holdall can’t read its recent shelves, so closed shelves aren’t being kept. If a newer version of Holdall saved them, install that version instead.\n\nStarting over permanently removes text clips, pictures and links that only those shelves held. Your own files won’t be affected."
        alert.addButton(withTitle: "Start Over").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        NSApp.activate()
        if alert.runModal() == .alertFirstButtonReturn {
            coordinator.startRecentOver()
        }
    }

    @objc private func clearRecentShelves() {
        let count = coordinator.recentShelves.count
        guard count > 0 else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = count == 1 ? "Clear 1 recent shelf?" : "Clear \(count) recent shelves?"
        alert.informativeText =
            "Items Holdall saved for these shelves—such as text clips, pasted images, and links—will be permanently removed. Your own files won't be affected."
        let clear = alert.addButton(withTitle: "Clear")
        clear.hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        NSApp.activate()
        if alert.runModal() == .alertFirstButtonReturn {
            coordinator.clearRecent()
        }
    }

    @objc private func closeAllShelves() {
        coordinator.closeAll()
    }

    @objc private func showAbout() {
        openAbout()
    }

    /// The newest release, in the browser: nothing updates Holdall by itself yet (ADR 0025).
    @objc private func showReleases() {
        guard let url = URL(string: "https://github.com/imrajyavardhan12/holdall/releases/latest") else { return }
        NSWorkspace.shared.open(url)
    }

    @objc private func quit() {
        // AppKit waits in a nested event loop for a deferred quit. Return from the current action first
        // so a caller on the main queue can't block the bookmark tasks that must reply.
        NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0)
    }

    #if DEBUG
        func debugCheckMenuBar() -> (hasOverlay: Bool, coversButton: Bool, menuRebuilds: Bool) {
            guard let button = statusItem.button,
                let overlay = button.subviews.first(where: { $0 is StatusDropView }),
                let menu = statusItem.menu
            else { return (false, false, false) }
            menuNeedsUpdate(menu)
            let covers = overlay.frame == button.bounds
            let rebuilds = menu.items.contains { $0.title == "New Shelf" }
            return (true, covers, rebuilds)
        }

        func debugSimulateDrop(_ content: DroppedContent) {
            if let overlay = statusItem.button?.subviews.first(where: { $0 is StatusDropView }) as? StatusDropView {
                overlay.onDrop?(content)
            }
        }
    #endif
}

extension StatusItemController: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        rebuild(menu)
    }
}

extension KeyboardShortcut.Modifiers {
    var eventFlags: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if contains(.control) { flags.insert(.control) }
        if contains(.option) { flags.insert(.option) }
        if contains(.shift) { flags.insert(.shift) }
        if contains(.command) { flags.insert(.command) }
        return flags
    }
}

/// Overlay on the menu-bar button that accepts dragged content and opens a shelf with it, while passing clicks
/// straight through to the button so the menu opens normally.
@MainActor
private final class StatusDropView: NSView {
    var onHighlightChange: ((Bool) -> Void)?
    var onDrop: ((DroppedContent) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes(DroppedContent.acceptedTypes)
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func mouseDown(with event: NSEvent) {
        superview?.mouseDown(with: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        superview?.rightMouseDown(with: event)
    }

    override func otherMouseDown(with event: NSEvent) {
        superview?.otherMouseDown(with: event)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let operation = DroppedContent.dropOperation(allowedBySource: sender.draggingSourceOperationMask)
        if operation != [] {
            Haptics.align()
            onHighlightChange?(true)
        }
        return operation
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        DroppedContent.dropOperation(allowedBySource: sender.draggingSourceOperationMask)
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        onHighlightChange?(false)
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        onHighlightChange?(false)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        onHighlightChange?(false)
        guard let content = DroppedContent.read(from: sender.draggingPasteboard) else { return false }
        Log.shelf.notice("Menu-bar drop accepted as \(content.kind, privacy: .public)")
        Haptics.confirm()
        onDrop?(content)
        return true
    }
}
