import Foundation
import os

/// Makes the bookmarks shelves are saved with, off the main thread, so that a file that doesn't answer is the only one
/// left without (ADR 0024).
///
/// Each volume's files are bookmarked in its own turn (``VolumeReads``), and Holdall's own files on a lane of their own.
/// Saving again asks again for what is missing, which must not cost a thread each time: a file whose last bookmark is
/// still being made isn't started a second time.
public final class BookmarkMaker: Sendable {
    private let policy: BookmarkPolicy
    private let storage: ItemStorage
    private let patience: Duration
    private let beforeReading: @Sendable (URL) -> Void
    private let others: VolumeReads
    private let own = VolumeReads(lane: .ownBookmarks, volume: { _ in "own" })
    /// Paths being bookmarked now.
    private let running = OSAllocatedUnfairLock(initialState: Set<String>())

    /// - Parameters:
    ///   - patience: How long to wait for the next bookmark, not for all of them: a slow share with many files gets the
    ///     time it needs. Long enough for a sleeping disk to spin up.
    ///   - volume: Which volume a file is on.
    ///   - beforeReading: Runs before each file is bookmarked, on its thread, for tests and debug checks that make a
    ///     volume stop answering.
    public init(
        policy: BookmarkPolicy, storage: ItemStorage, patience: Duration = .seconds(20),
        volume: @escaping @Sendable (URL) -> String = VolumeKey.of,
        beforeReading: @escaping @Sendable (URL) -> Void = { _ in }
    ) {
        self.policy = policy
        self.storage = storage
        self.patience = patience
        self.beforeReading = beforeReading
        others = VolumeReads(lane: .bookmarks, volume: volume)
    }

    /// Bookmarks for `items`, by item, leaving out those that can't be made or don't come in time.
    public func bookmarks(for items: [ShelfItem]) async -> [UUID: ItemBookmark] {
        guard !items.isEmpty else { return [:] }
        let lastAnswer = OSAllocatedUnfairLock(initialState: ContinuousClock.now)
        return await withTaskGroup(of: (id: UUID, made: ItemBookmark?)?.self) { group in
            for item in items {
                group.addTask {
                    let made = await self.bookmark(for: item)
                    lastAnswer.withLock { $0 = .now }
                    return (item.id, made)
                }
            }
            group.addTask { [patience] in
                var deadline = ContinuousClock.now + patience
                while .now < deadline, !Task.isCancelled {
                    try? await Task.sleep(until: deadline, clock: .continuous)
                    deadline = lastAnswer.withLock { $0 } + patience
                }
                return nil
            }
            var made: [UUID: ItemBookmark] = [:]
            var left = items.count
            while left > 0, let answer = await group.next() {
                guard let answer else { break }
                left -= 1
                made[answer.id] = answer.made
            }
            group.cancelAll()
            return made
        }
    }

    private func bookmark(for item: ShelfItem) async -> ItemBookmark? {
        let reads = storage.owns(item.url) ? own : others
        let made = try? await reads.read(item.url) { [policy, beforeReading, running] url -> ItemBookmark? in
            // A volume's files go one at a time unless one is stuck. Found running, this file is the one.
            guard running.withLock({ $0.insert(url.path).inserted }) else { return nil }
            defer { running.withLock { _ = $0.remove(url.path) } }
            beforeReading(url)
            return ArchivedShelf.Item.bookmarks(for: [item], policy: policy)[item.id]
        }
        return made ?? nil
    }
}
