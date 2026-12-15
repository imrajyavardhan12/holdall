import Foundation

/// The files on one shelf and the access they need, independent of its window. No mutation reads the filesystem.
public struct ShelfContents: Sendable {
    public private(set) var items: [ShelfItem] = []
    public private(set) var bookmarks: [UUID: ItemBookmark] = [:]
    public private(set) var links: [String: UUID] = [:]
    private var access: [SecurityScopedAccess] = []
    private var history = RemovalHistory()

    /// Materialized files must survive storage cleanup while a removal can still be undone.
    public var undoableURLs: [URL] { history.referencedURLs }

    public init(_ items: [ShelfItem] = [], accessTokens: [SecurityScopedAccess] = []) {
        _ = add(items, accessTokens: accessTokens)
    }

    public init(restoring shelf: RestoredShelf) {
        // Restoring isn't another drop. Two files accepted by path can turn out to point to the same page.
        var paths: Set<String> = []
        items = shelf.items.filter { paths.insert(Duplicates.comparablePath(of: $0.url)).inserted }
        access = shelf.accessTokens
        let ids = Set(items.map(\.id))
        bookmarks = shelf.bookmarks.filter { ids.contains($0.key) }
        indexLinks()
    }

    private mutating func indexLinks() {
        links = [:]
        for item in items {
            if let key = item.linkKey { links[key] = item.id }
        }
    }

    public mutating func add(_ incoming: [ShelfItem], accessTokens: [SecurityScopedAccess] = []) -> Duplicates.Sorted {
        let sorted = Duplicates.sort(incoming, onShelf: items, links: links)
        items += sorted.fresh
        links.merge(sorted.links) { existing, _ in existing }
        access += accessTokens
        if !accessTokens.isEmpty, incoming.count != sorted.fresh.count { releaseUnusedAccess() }
        return sorted
    }

    public mutating func receiveBookmarks(_ made: [UUID: ItemBookmark]) {
        bookmarks.merge(ItemBookmark.current(made, for: items)) { _, new in new }
    }

    /// One move or rename action. Keep the identity and address, not access to the old location. The old bookmark
    /// stays until the new one arrives: if none can be made, it is all a save has (`ArchivedShelf.Item.saving`).
    public mutating func replace(_ moved: [(id: UUID, url: URL, origin: ShelfItem.Origin)]) -> [ShelfItem] {
        let places = Dictionary(moved.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var replaced: [ShelfItem] = []
        for index in items.indices {
            let item = items[index]
            guard let place = places[item.id] else { continue }
            items[index] = ShelfItem(id: item.id, url: place.url, origin: place.origin, linkKey: item.linkKey)
            items[index].locationRevision = item.locationRevision + 1
            replaced.append(items[index])
        }
        releaseUnusedAccess()
        return replaced
    }

    /// Only explicit removals are undoable. Files moved away or trashed must not come back.
    @discardableResult
    public mutating func remove(_ ids: Set<UUID>, recordUndo: Bool = false) -> Int {
        let before = items.count
        if recordUndo { history.record(removing: ids, from: items, bookmarks: bookmarks) }
        items.removeAll { ids.contains($0.id) }
        for id in ids { bookmarks[id] = nil }
        if !links.isEmpty { indexLinks() }
        releaseUnusedAccess()
        return before - items.count
    }

    /// Transfer in shelf order, without re-reading files or re-bookmarking them.
    public mutating func split(_ ids: Set<UUID>) -> Self {
        var moved = ShelfContents()
        moved.items = items.filter { ids.contains($0.id) }
        moved.bookmarks = bookmarks.filter { ids.contains($0.key) }
        moved.indexLinks()
        moved.access = access
        moved.releaseUnusedAccess()
        remove(ids)
        return moved
    }

    public mutating func undoRemoval() -> [ShelfItem] {
        defer { releaseUnusedAccess() }
        while let batch = history.pop() {
            let outcome = RemovalHistory.restore(batch, into: items)
            guard !outcome.restored.isEmpty else { continue }
            items = outcome.items
            bookmarks.merge(outcome.bookmarks) { _, restored in restored }
            for item in outcome.restored {
                if let key = item.linkKey { links[key] = item.id }
            }
            return outcome.restored
        }
        return []
    }

    /// A closed shelf may live on while a promise settles, but no longer needs access to its files.
    public mutating func close() {
        access.removeAll()
        history.removeAll()
    }

    /// One pool covers both visible and undoable items, including a file removed and then dropped again.
    private mutating func releaseUnusedAccess() {
        guard !access.isEmpty else { return }
        var kept = Set(items.map { Duplicates.comparablePath(of: $0.url) })
        for url in undoableURLs { kept.insert(Duplicates.comparablePath(of: url)) }
        access.removeAll { !kept.contains(Duplicates.comparablePath(of: $0.fileURL)) }
    }
}
