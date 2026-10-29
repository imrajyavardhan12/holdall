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

    init(
        coordinator: ShelfCoordinator, preferences: Preferences, hotKeys: HotKeyCenter,
        openSettings: @escaping () -> Void
    ) {
        self.coordinator = coordinator
        self.preferences = preferences
        self.hotKeys = hotKeys
        self.openSettings = openSettings
        super.init()

        updateIcon()
        coordinator.onOpenShelvesChange = { [weak self] in self?.updateIcon() }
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

    /// The most recently closed shelves; choosing one reopens it.
    private func recentItems() -> [NSMenuItem] {
        let recent = coordinator.recentShelves.prefix(Self.recentLimit)
        guard !recent.isEmpty else {
            return [item("No Recent Shelves", action: #selector(restoreRecentShelf(_:)), enabled: false)]
        }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return recent.map { shelf in
            let label = shelf.label ?? ShelfLabel()
            let entry = item(
                label.title(forItemsNamed: shelf.items.map(\.displayName)), action: #selector(restoreRecentShelf(_:)))
            entry.representedObject = shelf.id
            entry.toolTip = "Closed \(formatter.localizedString(for: shelf.closedAt, relativeTo: Date()))"
            entry.image = label.color.map(ShelfController.swatch(for:))
            return entry
        }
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

    @objc private func closeAllShelves() {
        coordinator.closeAll()
    }

    @objc private func showAbout() {
        NSApp.activate()
        NSApp.orderFrontStandardAboutPanel(nil)
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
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
