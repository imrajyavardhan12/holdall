import Foundation

/// Remembers recent removals from a shelf so ⌘Z can put accidentally removed items back where they were.
///
/// Only user-initiated removals ("Remove from Shelf", Delete) belong here: items moved away or trashed are gone from
/// their old paths and are not recorded.
public struct RemovalHistory: Sendable {
    public struct Entry: Equatable, Sendable {
        public let index: Int
        public let item: ShelfItem

        /// May be the only way to save an item if its drive goes away before undo.
        let bookmark: ItemBookmark?
        /// Links that coexisted with this item, not new drops that would supersede it.
        fileprivate var originalLinks: Set<UUID> = []

        public init(index: Int, item: ShelfItem, bookmark: ItemBookmark? = nil) {
            self.index = index
            self.item = item
            self.bookmark = bookmark
        }
    }

    public static let defaultCapacity = 20

    public let capacity: Int
    private var batches: [[Entry]] = []

    public init(capacity: Int = defaultCapacity) {
        precondition(capacity > 0)
        self.capacity = capacity
    }

    public var isEmpty: Bool { batches.isEmpty }
    public var count: Int { batches.count }
    /// All file URLs currently held in undo batches, so storage cleanup keeps materialized files while undoable.
    public var referencedURLs: [URL] { batches.flatMap { $0.map(\.item.url) } }

    /// Records the items removed from `current` whose ids are in `ids`, keeping their original positions.
    /// Returns any older entries evicted past `capacity` so callers can release resources kept only for them.
    @discardableResult
    public mutating func record(
        removing ids: Set<UUID>, from current: [ShelfItem], bookmarks: [UUID: ItemBookmark] = [:]
    ) -> [Entry] {
        let links = Set(current.lazy.filter { $0.linkKey != nil }.map(\.id))
        let removed = current.enumerated().compactMap { index, item -> Entry? in
            guard ids.contains(item.id) else { return nil }
            var entry = Entry(index: index, item: item, bookmark: bookmarks[item.id])
            if item.linkKey != nil { entry.originalLinks = links }
            return entry
        }
        guard !removed.isEmpty else { return [] }
        batches.append(removed)
        guard batches.count > capacity else { return [] }
        let overflow = batches.count - capacity
        let evicted = batches.prefix(overflow).flatMap { $0 }
        batches.removeFirst(overflow)
        return evicted
    }

    /// Removes and returns the most recent removal batch, if any.
    public mutating func pop() -> [Entry]? {
        batches.popLast()
    }

    public mutating func removeAll() {
        batches.removeAll()
    }

    /// Re-inserts `batch` into `current` at each item's original index (clamped to bounds), skipping items already
    /// present by identity, path or link address. Returns the updated shelf and the items actually restored.
    public static func restore(
        _ batch: [Entry], into current: [ShelfItem]
    ) -> (items: [ShelfItem], restored: [ShelfItem], bookmarks: [UUID: ItemBookmark]) {
        var result = current
        var presentIDs = Set(current.map(\.id))
        var presentPaths = Set(current.map { Duplicates.comparablePath(of: $0.url) })
        let originalLinks = batch.first { $0.item.linkKey != nil }?.originalLinks ?? []
        let newLinks = Set(current.lazy.filter { !originalLinks.contains($0.id) }.compactMap(\.linkKey))
        var restored: [ShelfItem] = []
        var bookmarks: [UUID: ItemBookmark] = [:]

        for entry in batch.sorted(by: { $0.index < $1.index }) {
            let path = Duplicates.comparablePath(of: entry.item.url)
            guard !presentIDs.contains(entry.item.id), !presentPaths.contains(path) else { continue }
            if let key = entry.item.linkKey, newLinks.contains(key) { continue }
            let targetIndex = min(max(entry.index, 0), result.count)
            result.insert(entry.item, at: targetIndex)
            presentIDs.insert(entry.item.id)
            presentPaths.insert(path)
            restored.append(entry.item)
            bookmarks[entry.item.id] = entry.bookmark
        }
        return (result, restored, bookmarks)
    }
}
