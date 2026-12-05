import Foundation

/// Remembers recent removals from a shelf so ⌘Z can put accidentally removed items back where they were.
///
/// Only user-initiated removals ("Remove from Shelf", Delete) belong here: items moved away or trashed are gone from
/// their old paths and are not recorded.
public struct RemovalHistory: Sendable {
    public struct Entry: Equatable, Sendable {
        public let index: Int
        public let item: ShelfItem

        public init(index: Int, item: ShelfItem) {
            self.index = index
            self.item = item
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

    /// Records the items removed from `current` whose ids are in `ids`, keeping their original positions.
    public mutating func record(removing ids: Set<UUID>, from current: [ShelfItem]) {
        let removed = current.enumerated().compactMap { index, item in
            ids.contains(item.id) ? Entry(index: index, item: item) : nil
        }
        guard !removed.isEmpty else { return }
        batches.append(removed)
        if batches.count > capacity {
            batches.removeFirst(batches.count - capacity)
        }
    }

    /// Removes and returns the most recent removal batch, if any.
    public mutating func pop() -> [Entry]? {
        batches.popLast()
    }

    public mutating func removeAll() {
        batches.removeAll()
    }

    /// Re-inserts `batch` into `current` at each item's original index (clamped to bounds), skipping items already
    /// present by identity or path. Returns the updated shelf items and the subset of items actually restored.
    public static func restore(
        _ batch: [Entry], into current: [ShelfItem]
    ) -> (items: [ShelfItem], restored: [ShelfItem]) {
        var result = current
        var presentIDs = Set(current.map(\.id))
        var presentPaths = Set(current.map { Duplicates.comparablePath(of: $0.url) })
        var restored: [ShelfItem] = []

        for entry in batch.sorted(by: { $0.index < $1.index }) {
            let path = Duplicates.comparablePath(of: entry.item.url)
            guard !presentIDs.contains(entry.item.id), !presentPaths.contains(path) else { continue }
            let targetIndex = min(max(entry.index, 0), result.count)
            result.insert(entry.item, at: targetIndex)
            presentIDs.insert(entry.item.id)
            presentPaths.insert(path)
            restored.append(entry.item)
        }
        return (result, restored)
    }
}
