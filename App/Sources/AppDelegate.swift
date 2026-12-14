import Activation
import AppKit
import ShelfCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let preferences = Preferences()
    private let activationMonitor = DragActivationMonitor()
    private let hotKeys = HotKeyCenter()
    private let notchTarget = NotchDropTarget()
    private var coordinator: ShelfCoordinator?
    private var statusItemController: StatusItemController?
    private var linkReceiver: LinkReceiver?
    private var serviceProvider: ServiceProvider?
    /// Made at launch, once pinned shelves are back (ADR 0020).
    private var watchedFolders: WatchedFolders?
    /// Where actions copy and move items to (ADR 0021).
    private let savedFolders = SavedFolders(store: SavedFolders.load())
    /// Links that arrived while launching, before there was anything to carry them out.
    private var linksBeforeLaunch: [URL] = []
    private lazy var settingsModel = SettingsModel(preferences: preferences)
    /// Made when first opened, then kept: there is one settings, welcome, and about window.
    private var settingsWindow: SettingsWindowController?
    private var welcomeWindow: WelcomeWindowController?
    private var aboutWindow: AboutWindowController?

    /// Shortcuts launches an app with the `prohibited` policy to run an action, which "may not create windows or be
    /// activated": so it asks for what any other launch gets from `LSUIElement` (ADR 0018).
    func applicationWillFinishLaunching(_ notification: Notification) {
        if NSApp.activationPolicy() != .accessory { NSApp.setActivationPolicy(.accessory) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Shortcuts also launches it hidden. Nothing of a hidden app reaches the screen, the menu bar icon included, and it
        // would stay that way (ADR 0018).
        let launchedHidden = NSApp.isHidden
        if launchedHidden { NSApp.unhideWithoutActivation() }
        let coordinator = ShelfCoordinator(
            storage: makeItemStorage(), archive: loadArchive(), pinned: loadPinnedShelves(), preferences: preferences)
        self.coordinator = coordinator
        // Before any shelf is made: each shelf's actions offer them.
        coordinator.savedFolders = savedFolders
        statusItemController = StatusItemController(
            coordinator: coordinator, preferences: preferences, hotKeys: hotKeys,
            openSettings: { [weak self] in self?.showSettings() },
            openAbout: { [weak self] in self?.showAbout() })
        hotKeys.onPress = { [weak self] action in self?.perform(action) }
        notchTarget.onDrop = { [weak coordinator] content, center in
            coordinator?.openShelf(holding: content, at: center)
        }
        // The notch's drop zone opens as a drag nears it, before the drag reaches the menu bar (ADR 0015).
        activationMonitor.onContentDragMove = { [weak self] point in self?.notchTarget.dragMoved(to: point) }
        activationMonitor.onContentDragEnd = { [weak self] in self?.notchTarget.dragEnded() }
        // Settings first: pinned shelves show as they say (docked or not, their background).
        preferences.onChange = { [weak self] in self?.applyPreferences() }
        applyPreferences()

        coordinator.reopenPinnedShelves()
        // After pinned shelves are back: a watched folder's shelf is one of them (ADR 0020).
        let watchedFolders = WatchedFolders(store: WatchedFolders.load(), coordinator: coordinator)
        self.watchedFolders = watchedFolders
        watchedFolders.start()
        // Leftovers from earlier sessions: shelves that fell out of the archive, items removed from shelves.
        coordinator.scheduleStorageCleanup(after: .seconds(10))

        activationMonitor.onTrigger = { [weak self] trigger in
            self?.openShelf(for: trigger.reason, at: trigger.location)
        }
        activationMonitor.start()

        let linkReceiver = LinkReceiver(coordinator: coordinator, preferences: preferences)
        self.linkReceiver = linkReceiver
        let openedByLink = !linksBeforeLaunch.isEmpty
        linksBeforeLaunch.forEach { linkReceiver.receive($0) }
        linksBeforeLaunch = []
        // "Add to Holdall Shelf" in the Services menu (ADR 0017). A request that launched Holdall waits for this.
        let serviceProvider = ServiceProvider(coordinator: coordinator)
        self.serviceProvider = serviceProvider
        NSApp.servicesProvider = serviceProvider
        // Shortcuts actions (ADR 0018). One that launched Holdall has been waiting for this.
        ShelfIntentHost.launchingFinished(coordinator)
        SigningCheck.logIfThereIsNoTeam()

        #if DEBUG
            let isDebugCheck = Self.isRunningDebugCheck
            DebugDrop.performIfRequested(coordinator: coordinator)
            DebugSnapshot.performIfRequested(coordinator: coordinator, settings: self.settings)
            DebugDragTest.performIfRequested(coordinator: coordinator)
            DebugDock.performIfRequested(coordinator: coordinator)
            DebugPin.performIfRequested(coordinator: coordinator)
            DebugNotch.performIfRequested(target: notchTarget)
            DebugPlacement.performIfRequested(coordinator: coordinator, preferences: preferences) {
                [weak self] reason, location in
                self?.openShelf(for: reason, at: location)
            }
            DebugSettings.performIfRequested(
                settings: settings, coordinator: coordinator, preferences: preferences, hotKeys: hotKeys)
            DebugRestore.performIfRequested(coordinator: coordinator)
            DebugQuit.performIfRequested()
            DebugLate.performIfRequested(coordinator: coordinator)
            DebugPromise.performIfRequested(coordinator: coordinator)
            DebugLinks.performIfRequested(
                receiver: linkReceiver, coordinator: coordinator, preferences: preferences)
            DebugServices.performIfRequested(provider: serviceProvider, coordinator: coordinator)
            DebugShare.performIfRequested(provider: serviceProvider, coordinator: coordinator)
            DebugMemory.performIfRequested(coordinator: coordinator)
            DebugStalls.performIfRequested(coordinator: coordinator)
            DebugHung.performIfRequested(coordinator: coordinator)
            DebugWatch.performIfRequested(folders: watchedFolders, coordinator: coordinator)
            DebugActions.performIfRequested(savedFolders: savedFolders, coordinator: coordinator)
            if let statusItemController {
                DebugShelfUX.performIfRequested(coordinator: coordinator, statusItem: statusItemController)
            }
            DebugIntents.performIfRequested(coordinator: coordinator)
        #else
            let isDebugCheck = false
        #endif

        if !isDebugCheck, !launchedHidden, !openedByLink, !preferences.hasSeenWelcome {
            preferences.hasSeenWelcome = true
            showWelcome()
        }
    }

    #if DEBUG
        /// Whether any scripted QA hook launch argument was passed.
        private static var isRunningDebugCheck: Bool {
            CommandLine.arguments.contains { $0.hasPrefix("-HoldallDebug") }
        }
    #endif

    /// Opens a shelf under the pointer for a drag, unless the drag comes from an ignored app (ADR 0013): the app in
    /// front, since pressing in an app to start a drag brings it there.
    private func openShelf(for reason: DragActivationMonitor.Reason, at location: CGPoint) {
        let source = NSWorkspace.shared.frontmostApplication
        let why = String(describing: reason)
        if preferences.ignoredApps.contains(bundleID: source?.bundleIdentifier) {
            let app = source?.bundleIdentifier ?? "?"
            Log.activation.notice(
                "Not opening a shelf (\(why, privacy: .public)): dragging from ignored \(app, privacy: .public)")
            return
        }
        Log.activation.notice("Opening shelf (\(why, privacy: .public))")
        Haptics.align()
        coordinator?.openShelf(at: location, forDrag: true)
    }

    private var settings: SettingsWindowController {
        if let settingsWindow { return settingsWindow }
        // Settings opens from the menu bar, made after launch, so there are folders to show; empty ones otherwise.
        let folders = watchedFolders ?? WatchedFolders(store: nil, coordinator: coordinator)
        let settings = SettingsWindowController(model: settingsModel, folders: folders, savedFolders: savedFolders)
        // Opening Settings tries again for shortcuts another app held, so it shows how things are now.
        settings.willShow = { [weak self] in self?.applyKeyboardShortcuts() }
        settingsWindow = settings
        return settings
    }

    private func showSettings() {
        settings.show()
    }

    private func showWelcome() {
        if welcomeWindow == nil {
            welcomeWindow = WelcomeWindowController(
                openShelf: { [weak self] in self?.coordinator?.openShelf() },
                openSettings: { [weak self] in self?.showSettings() })
        }
        welcomeWindow?.show()
    }

    private func showAbout() {
        if aboutWindow == nil {
            aboutWindow = AboutWindowController(openWelcome: { [weak self] in
                self?.aboutWindow?.close()
                self?.showWelcome()
            })
        }
        aboutWindow?.show()
    }

    /// Launching the app again (from Finder or Spotlight) while it runs opens a new shelf.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        let event = NSAppleEventManager.shared().currentAppleEvent
        let pid = event?.attributeDescriptor(forKeyword: keySenderPIDAttr)?.int32Value
        func senderName() -> String? {
            pid.flatMap { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier }
        }
        if let opens = ReopenEvent.opensShelf(sentBy: senderName()) {
            if opens { coordinator?.openShelf() }
            return false
        }
        let received = ContinuousClock.now
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: ReopenEvent.waitForAnUnnamedSender)
            let opens = ReopenEvent.opensShelf(
                sentBy: senderName(), actionFollowed: ShelfIntentHost.actionStarted(since: received))
            if opens { self?.coordinator?.openShelf() }
        }
        return false
    }

    /// `holdall://` links (ADR 0016). A link that launched Holdall can arrive before launching has finished.
    func application(_ application: NSApplication, open urls: [URL]) {
        guard let linkReceiver else {
            linksBeforeLaunch += urls
            return
        }
        urls.forEach { linkReceiver.receive($0) }
    }

    /// Open shelves are archived on quit so they can be restored next time; pinned ones show again at launch.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        coordinator?.requestQuit { sender.reply(toApplicationShouldTerminate: $0) } ?? .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        activationMonitor.stop()
        watchedFolders?.saveRules()
    }

    private func applyPreferences() {
        applyKeyboardShortcuts()
        activationMonitor.shakeSensitivity = preferences.shakeSensitivity
        activationMonitor.triggerModifiers = preferences.triggerModifier.flags
        coordinator?.appearance = preferences.shelfAppearance
        coordinator?.docksShelves = preferences.docksShelves
        notchTarget.isEnabled = preferences.dropsOntoNotch
        coordinator?.fetchesLinkPreviews = preferences.fetchesLinkPreviews
    }

    /// Registers the global shortcuts, or lets them go (ADR 0011, 0012). One another app holds already is left out,
    /// and the menu and Settings say so.
    private func applyKeyboardShortcuts() {
        defer { settingsModel.takenShortcuts = hotKeys.refused }
        guard preferences.usesKeyboardShortcuts else {
            hotKeys.unregisterAll()
            return
        }
        let shortcuts = preferences.shortcutBindings.active
        // Keeps the ones held already and retries those another app held (`HotKeyCenter.register`).
        let before = (hotKeys.registered, hotKeys.refused)
        let refused = hotKeys.register(shortcuts)
        guard hotKeys.registered != before.0 || refused != before.1 else { return }
        let held = hotKeys.registered.sorted { $0.key.rawValue < $1.key.rawValue }
            .map { "\($0.key.rawValue)=\($0.value.displayString)" }.joined(separator: " ")
        Log.activation.notice(
            "Keyboard shortcuts registered: \(self.hotKeys.registered.count, privacy: .public) of \(shortcuts.count, privacy: .public) \(held, privacy: .public)"
        )
        if !refused.isEmpty {
            let names = refused.map(\.rawValue).sorted().joined(separator: ", ")
            Log.activation.notice("Keyboard shortcuts taken by another app: \(names, privacy: .public)")
        }
    }

    private func perform(_ action: ShortcutAction) {
        // While a shortcut is being recorded, one of Holdall's own is the keys pressed, not a command.
        if let recorder = ShortcutRecorderButton.recording, let shortcut = hotKeys.registered[action] {
            recorder.finishRecording(shortcut)
            return
        }
        guard let coordinator else { return }
        Log.activation.notice("Keyboard shortcut: \(action.rawValue, privacy: .public)")
        switch action {
        case .newShelf:
            coordinator.openShelf()
        case .newShelfFromClipboard:
            if !coordinator.openShelfFromClipboard() { NSSound.beep() }
        case .reopenLastShelf:
            if !coordinator.restoreMostRecent() { NSSound.beep() }
        case .closeAllShelves:
            coordinator.closeAll()
        }
    }

    private func makeItemStorage() -> ItemStorage {
        do {
            return try ItemStorage.applicationDefault()
        } catch {
            // Application Support should always exist; fall back to the temporary directory.
            Log.app.fault("Application Support unavailable: \(error.logCode, privacy: .public)")
            return ItemStorage(rootDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("Items"))
        }
    }

    private func loadPinnedShelves() -> PinnedShelfStore? {
        do {
            let store = try PinnedShelfStore.applicationDefault()
            try store.load()
            return store
        } catch {
            // Never overwrite a file we failed to read; run without pinned shelves instead.
            Log.app.error("Pinned shelves unavailable: \(error.logCode, privacy: .public)")
            return nil
        }
    }

    private func loadArchive() -> RecentShelfArchive? {
        do {
            let archive = try RecentShelfArchive.applicationDefault()
            try archive.load()
            return archive
        } catch {
            // Never overwrite a file we failed to read; run without recent shelves instead.
            Log.app.error("Recent shelves unavailable: \(error.logCode, privacy: .public)")
            return nil
        }
    }
}
