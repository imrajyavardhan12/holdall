import Activation
import AppKit

/// The menu-bar icon and its menu. The menu is rebuilt each time it opens, so it always reflects
/// current state without observers.
@MainActor
final class StatusItemController: NSObject {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let coordinator: ShelfCoordinator
    private let preferences: Preferences

    init(coordinator: ShelfCoordinator, preferences: Preferences) {
        self.coordinator = coordinator
        self.preferences = preferences
        super.init()

        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "tray.and.arrow.down", accessibilityDescription: "Holdall")
            button.image?.isTemplate = true
        }
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
    }

    private func rebuild(_ menu: NSMenu) {
        menu.removeAllItems()

        menu.addItem(item("New Shelf", action: #selector(newShelf)))
        menu.addItem(item("Restore Last Shelf", action: #selector(restoreShelf), enabled: coordinator.canRestore))
        menu.addItem(item("Close All Shelves", action: #selector(closeAllShelves), enabled: coordinator.hasOpenShelves))
        menu.addItem(.separator())

        menu.addItem(submenu("Shake to Open", items: shakeItems()))
        menu.addItem(submenu("Open While Holding", items: modifierItems()))
        menu.addItem(submenu("Shelf Background", items: appearanceItems()))
        let previews = item("Show Link Previews", action: #selector(toggleLinkPreviews))
        previews.state = preferences.fetchesLinkPreviews ? .on : .off
        previews.toolTip = "Fetch the title and preview image of dropped links"
        menu.addItem(previews)
        let outsideClick = item("Close Item List When Clicking Outside", action: #selector(toggleOutsideClickCollapse))
        outsideClick.state = preferences.collapsesItemListOnOutsideClick ? .on : .off
        menu.addItem(outsideClick)
        let login = item("Launch at Login", action: #selector(toggleLaunchAtLogin))
        login.state = LaunchAtLogin.isEnabled ? .on : .off
        menu.addItem(login)
        menu.addItem(.separator())

        menu.addItem(item("About Holdall", action: #selector(showAbout)))
        menu.addItem(item("Quit Holdall", action: #selector(quit), keyEquivalent: "q"))
    }

    private func shakeItems() -> [NSMenuItem] {
        let current = preferences.shakeSensitivity
        let off = item("Off", action: #selector(selectShakeSensitivity(_:)))
        off.state = current == nil ? .on : .off
        let levels = DragActivationMonitor.Sensitivity.allCases.map { sensitivity in
            let entry = item(sensitivity.title, action: #selector(selectShakeSensitivity(_:)))
            entry.representedObject = sensitivity.rawValue
            entry.state = current == sensitivity ? .on : .off
            return entry
        }
        return [off, .separator()] + levels
    }

    private func modifierItems() -> [NSMenuItem] {
        TriggerModifier.allCases.map { modifier in
            let entry = item(modifier.title, action: #selector(selectTriggerModifier(_:)))
            entry.representedObject = modifier.rawValue
            entry.state = preferences.triggerModifier == modifier ? .on : .off
            return entry
        }
    }

    private func appearanceItems() -> [NSMenuItem] {
        ShelfAppearance.allCases.map { appearance in
            let entry = item(appearance.title, action: #selector(selectAppearance(_:)))
            entry.representedObject = appearance.rawValue
            entry.state = preferences.shelfAppearance == appearance ? .on : .off
            return entry
        }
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

    @objc private func restoreShelf() {
        if !coordinator.restoreMostRecent() {
            NSSound.beep()
        }
    }

    @objc private func closeAllShelves() {
        coordinator.closeAll()
    }

    @objc private func selectShakeSensitivity(_ sender: NSMenuItem) {
        preferences.shakeSensitivity = (sender.representedObject as? String)
            .flatMap(DragActivationMonitor.Sensitivity.init(rawValue:))
    }

    @objc private func selectTriggerModifier(_ sender: NSMenuItem) {
        preferences.triggerModifier = (sender.representedObject as? String).flatMap(TriggerModifier.init) ?? .none
    }

    @objc private func selectAppearance(_ sender: NSMenuItem) {
        preferences.shelfAppearance = ShelfAppearance(storedValue: sender.representedObject as? String)
    }

    @objc private func toggleLinkPreviews() {
        preferences.fetchesLinkPreviews.toggle()
    }

    @objc private func toggleOutsideClickCollapse() {
        preferences.collapsesItemListOnOutsideClick.toggle()
    }

    @objc private func toggleLaunchAtLogin() {
        do {
            try LaunchAtLogin.setEnabled(!LaunchAtLogin.isEnabled)
            if LaunchAtLogin.requiresApproval {
                LaunchAtLogin.openSystemSettings()
            }
        } catch {
            Log.app.error("Launch at login change failed: \(error.localizedDescription, privacy: .public)")
            NSAlert(error: error).runModal()
        }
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

private extension DragActivationMonitor.Sensitivity {
    var title: String {
        switch self {
        case .standard: "Standard"
        case .high: "Sensitive"
        case .highest: "Most Sensitive"
        }
    }
}
