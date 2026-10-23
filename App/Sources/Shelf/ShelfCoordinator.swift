import AppKit
import ShelfCore

/// Creates, tracks, archives, and restores shelves.
@MainActor
final class ShelfCoordinator {
    private let ingestor: DropIngestor
    private let storage: ItemStorage
    private let preferences: Preferences
    private let thumbnails = ThumbnailProvider()
    /// `nil` when the archive could not be loaded; shelves then simply are not remembered.
    private let archive: RecentShelfArchive?
    private var shelves: [ShelfController] = []
    private var cleanupTask: Task<Void, Never>?

    /// Holdall's own item files changed this recently are never cleaned up: a drop may still be arriving
    /// (file promises can take up to two minutes) before any shelf refers to it.
    nonisolated static let cleanupGracePeriod: TimeInterval = 10 * 60

    /// Applies to new shelves and, when changed, to every open shelf.
    var appearance: ShelfAppearance = .glass {
        didSet { shelves.forEach { $0.appearance = appearance } }
    }

    /// Whether dropped links fetch their page title and preview image.
    var fetchesLinkPreviews: Bool {
        get { ingestor.fetchesLinkPreviews }
        set { ingestor.fetchesLinkPreviews = newValue }
    }

    init(storage: ItemStorage, archive: RecentShelfArchive?, preferences: Preferences) {
        self.ingestor = DropIngestor(storage: storage)
        self.storage = storage
        self.archive = archive
        self.preferences = preferences
    }

    var hasOpenShelves: Bool { !shelves.isEmpty }
    var canRestore: Bool { archive?.shelves.isEmpty == false }

    /// Opens an empty shelf centered on `point`, or near the pointer when `point` is `nil`.
    @discardableResult
    func openShelf(at point: CGPoint? = nil) -> ShelfController {
        let shelf = ShelfController(
            appearance: appearance, ingestor: ingestor, storage: storage, preferences: preferences,
            thumbnails: thumbnails)
        present(shelf, at: point)
        return shelf
    }

    /// Reopens the most recently closed shelf. Returns `false` when nothing could be restored.
    @discardableResult
    func restoreMostRecent() -> Bool {
        guard let archive, let latest = archive.shelves.first else { return false }
        let restored = archive.restore(latest)
        do {
            try archive.remove(id: latest.id)
        } catch {
            Log.shelf.error("Could not update recent shelves: \(error.localizedDescription, privacy: .public)")
        }
        if restored.unavailableCount > 0 {
            Log.shelf.info("\(restored.unavailableCount) item(s) of the restored shelf are no longer available")
        }
        guard !restored.items.isEmpty else { return false }

        let shelf = ShelfController(
            id: latest.id, items: restored.items, accessTokens: restored.accessTokens, appearance: appearance,
            ingestor: ingestor, storage: storage, preferences: preferences, thumbnails: thumbnails
        )
        present(shelf, at: nil)
        return true
    }

    func closeAll() {
        // Closing mutates `shelves` through `onClose`, so iterate over a copy.
        for shelf in shelves {
            shelf.close()
        }
    }

    private func present(_ shelf: ShelfController, at point: CGPoint?) {
        shelf.onClose = { [weak self] closed in
            self?.shelfDidClose(closed)
        }
        shelves.append(shelf)
        shelf.show(centeredAt: point ?? NSEvent.mouseLocation)
    }

    private func shelfDidClose(_ shelf: ShelfController) {
        shelves.removeAll { $0 === shelf }
        defer { scheduleStorageCleanup() }
        guard !shelf.items.isEmpty, let archive else { return }
        do {
            try archive.archive(id: shelf.id, items: shelf.items)
        } catch {
            Log.shelf.error("Could not remember closed shelf: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: Storage cleanup

    /// Deletes Holdall's copies of dropped text, pictures and links that no open shelf and no restorable
    /// shelf holds any more (ADR 0004). The user's own files are never touched: they don't live in storage.
    /// Runs shortly after launch and after a shelf closes, off the main thread.
    func scheduleStorageCleanup(after delay: Duration = .seconds(2)) {
        cleanupTask?.cancel()
        cleanupTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, !Task.isCancelled else { return }
            await cleanUpStorage()
        }
    }

    private func cleanUpStorage() async {
        // Without the archive, what restorable shelves hold is unknown.
        guard let archive else {
            Log.shelf.notice("Storage cleanup skipped: recent shelves unavailable")
            return
        }
        // Another copy with this bundle ID (a second build of the same configuration) shares this storage, and its open
        // shelves are invisible here. Debug builds have an ID and so a container of their own (ADR 0008).
        let bundleID = Bundle.main.bundleIdentifier ?? ""
        guard
            !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).contains(where: { $0 != .current }
            )
        else {
            Log.shelf.notice("Storage cleanup skipped: another Holdall is running")
            return
        }
        let referenced = shelves.flatMap { $0.items.map(\.url) } + archive.referencedFiles
        let storage = self.storage
        let result = await Task.detached(priority: .utility) {
            Result { try storage.removeUnreferencedItems(keeping: referenced, unchangedFor: Self.cleanupGracePeriod) }
        }.value
        switch result {
        case .success(let removed):
            Log.shelf.notice("Storage cleanup removed \(removed.count, privacy: .public) item(s)")
        case .failure(let error):
            Log.shelf.error("Storage cleanup failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}
