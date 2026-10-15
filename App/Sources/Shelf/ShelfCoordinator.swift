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
        guard !shelf.items.isEmpty, let archive else { return }
        do {
            try archive.archive(id: shelf.id, items: shelf.items)
        } catch {
            Log.shelf.error("Could not remember closed shelf: \(error.localizedDescription, privacy: .public)")
        }
    }
}
