import Activation
import AppKit
import ShelfCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let preferences = Preferences()
    private let activationMonitor = DragActivationMonitor()
    private var coordinator: ShelfCoordinator?
    private var statusItemController: StatusItemController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let coordinator = ShelfCoordinator(
            storage: makeItemStorage(), archive: loadArchive(), pinned: loadPinnedShelves(), preferences: preferences)
        self.coordinator = coordinator
        statusItemController = StatusItemController(coordinator: coordinator, preferences: preferences)
        coordinator.reopenPinnedShelves()
        // Leftovers from earlier sessions: shelves that fell out of the archive, items removed from shelves.
        coordinator.scheduleStorageCleanup(after: .seconds(10))

        preferences.onChange = { [weak self] in self?.applyPreferences() }
        applyPreferences()

        activationMonitor.onTrigger = { [weak coordinator] trigger in
            Log.activation.notice("Opening shelf (\(String(describing: trigger.reason), privacy: .public))")
            coordinator?.openShelf(at: trigger.location)
        }
        activationMonitor.start()

        #if DEBUG
            DebugDrop.performIfRequested(coordinator: coordinator)
            DebugSnapshot.performIfRequested(coordinator: coordinator)
            DebugDragTest.performIfRequested(coordinator: coordinator)
            DebugDock.performIfRequested(coordinator: coordinator)
            DebugPin.performIfRequested(coordinator: coordinator)
        #endif
    }

    /// Launching the app again (from Finder or Spotlight) while it runs opens a new shelf.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        coordinator?.openShelf()
        return false
    }

    /// Open shelves are archived on quit so they can be restored next time; pinned ones show again at launch.
    func applicationWillTerminate(_ notification: Notification) {
        activationMonitor.stop()
        coordinator?.closeAll(quitting: true)
    }

    private func applyPreferences() {
        activationMonitor.shakeSensitivity = preferences.shakeSensitivity
        activationMonitor.triggerModifiers = preferences.triggerModifier.flags
        coordinator?.appearance = preferences.shelfAppearance
        coordinator?.fetchesLinkPreviews = preferences.fetchesLinkPreviews
    }

    private func makeItemStorage() -> ItemStorage {
        do {
            return try ItemStorage.applicationDefault()
        } catch {
            // Application Support should always exist; fall back to the temporary directory.
            Log.app.fault("Application Support unavailable: \(error.localizedDescription, privacy: .public)")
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
            Log.app.error("Pinned shelves unavailable: \(error.localizedDescription, privacy: .public)")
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
            Log.app.error("Recent shelves unavailable: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }
}
