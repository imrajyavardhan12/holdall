import Foundation
import os

/// Makes the bookmarks shelves are saved with, off the main thread, so that a file that doesn't answer is the only one
/// left without (ADR 0024).
///
/// Each volume's files are bookmarked in its own turn (``VolumeReads``), whichever shelf asks. A file is given up on
/// when its own read takes too long, or its volume gets nothing done: waiting behind another shelf's large drop is
/// neither. A file is read once at a time. Asking again for one whose read is stuck, as each save does, waits for that
/// read and takes no other thread.
public final class BookmarkMaker: Sendable {
    /// A file waiting to be read, or being read.
    private struct Claim {
        let id: UInt64
        var startedAt: ContinuousClock.Instant?
        /// Others who want the same file.
        var waiting: [Handoff<Void>] = []
    }

    private struct State {
        var lastID: UInt64 = 0
        /// By path.
        var claims: [String: Claim] = [:]
        /// When each volume last finished a read, for any shelf.
        var lastAnswer: [String: ContinuousClock.Instant] = [:]
    }

    private enum Event: Sendable {
        case finished(UUID, ItemBookmark?)
        case tick
    }

    /// The key Holdall's own files share, apart from the rest of the startup disk.
    private static let own = "own"

    private let policy: BookmarkPolicy
    private let storage: ItemStorage
    private let patience: Duration
    private let volume: @Sendable (URL) -> String
    private let beforeReading: @Sendable (URL) -> Void
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let startup: VolumeReads
    private let others: VolumeReads

    /// - Parameters:
    ///   - patience: How long one read may take, and how long a volume may go without finishing any. Long enough for a
    ///     sleeping disk to spin up.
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
        let key = { @Sendable (url: URL) in storage.owns(url) ? Self.own : volume(url) }
        self.volume = key
        startup = VolumeReads(lane: .startupBookmarks, volume: key)
        others = VolumeReads(lane: .bookmarks, volume: key)
    }

    /// Bookmarks for `items`, by item, leaving out those that can't be made or don't come in time. Cancelling stops
    /// the reads that haven't finished, and returns at once with those that have.
    /// - Parameter onMade: Handed the bookmarks as they are made, a few at a time, so that what is ready doesn't wait
    ///   for a file that is not.
    public func bookmarks(
        for items: [ShelfItem], onMade: (@MainActor @Sendable ([UUID: ItemBookmark]) -> Void)? = nil
    ) async -> [UUID: ItemBookmark] {
        let began = ContinuousClock.now
        let tick = min(patience / 4, .milliseconds(100))
        return await withTaskGroup(of: Event.self) { group in
            var left: [UUID: (path: String, volume: String)] = [:]
            for item in items {
                let volume = volume(item.url)
                left[item.id] = (item.url.path, volume)
                group.addTask { .finished(item.id, await self.bookmark(for: item, on: volume)) }
            }
            let sleep = { @Sendable () -> Event in
                try? await Task.sleep(for: tick)
                return .tick
            }
            group.addTask(operation: sleep)

            var made: [UUID: ItemBookmark] = [:]
            var ready: [UUID: ItemBookmark] = [:]
            while !left.isEmpty, let event = await group.next() {
                switch event {
                case .finished(let id, let bookmark):
                    left[id] = nil
                    made[id] = bookmark
                    ready[id] = bookmark
                case .tick:
                    if !ready.isEmpty {
                        await onMade?(ready)
                        ready = [:]
                    }
                    if hasGivenUp(on: left.values, since: began) { group.cancelAll() }
                    if !Task.isCancelled, !group.isCancelled { group.addTask(operation: sleep) }
                }
            }
            group.cancelAll()
            if !ready.isEmpty { await onMade?(ready) }
            return made
        }
    }

    /// Whether none of these files is worth waiting for any longer.
    private func hasGivenUp(
        on files: some Sequence<(path: String, volume: String)>, since began: ContinuousClock.Instant
    ) -> Bool {
        let limit = ContinuousClock.now - patience
        if began > limit { return false }
        let state = state.withLock { (claims: $0.claims, lastAnswer: $0.lastAnswer) }
        return files.allSatisfy { file in
            (state.claims[file.path]?.startedAt ?? state.lastAnswer[file.volume] ?? began) <= limit
        }
    }

    private func bookmark(for item: ShelfItem, on volume: String) async -> ItemBookmark? {
        let path = item.url.path
        while !Task.isCancelled {
            guard let claim = claim(path) else {
                await whenFree(path)
                continue
            }
            let reads = volume == Self.own || volume == VolumeKey.startup ? startup : others
            let made = try? await reads.read(item.url) { [weak self] url -> ItemBookmark? in
                guard let self, start(claim, of: path) else { return nil }
                defer { finish(claim, of: path, on: volume) }
                beforeReading(url)
                return ArchivedShelf.Item.bookmarks(for: [item], policy: policy)[item.id]
            }
            // Cancelled before its turn came: the file is free again. One that started is free once its read ends.
            finish(claim, of: path, ifWaiting: true)
            return made ?? nil
        }
        return nil
    }

    // MARK: One read of a file at a time

    /// `nil` when the file is claimed already.
    private func claim(_ path: String) -> UInt64? {
        state.withLock { state in
            guard state.claims[path] == nil else { return nil }
            state.lastID += 1
            state.claims[path] = Claim(id: state.lastID)
            return state.lastID
        }
    }

    /// `false` when the claim was given up before its turn came.
    private func start(_ claim: UInt64, of path: String) -> Bool {
        state.withLock { state in
            guard state.claims[path]?.id == claim else { return false }
            state.claims[path]?.startedAt = .now
            return true
        }
    }

    private func finish(_ claim: UInt64, of path: String, on volume: String? = nil, ifWaiting: Bool = false) {
        let waiting: [Handoff<Void>] = state.withLock { state in
            if let volume { state.lastAnswer[volume] = .now }
            guard let current = state.claims[path], current.id == claim, !ifWaiting || current.startedAt == nil else {
                return []
            }
            state.claims[path] = nil
            return current.waiting
        }
        for handoff in waiting { handoff.finish(with: .success(())) }
    }

    /// Returns once the file's claim is given up or its read ends, or on cancellation.
    private func whenFree(_ path: String) async {
        let handoff = Handoff<Void>()
        let isFree = state.withLock { state in
            guard state.claims[path] != nil else { return true }
            state.claims[path]?.waiting.append(handoff)
            return false
        }
        if isFree { return }
        await withTaskCancellationHandler {
            _ = try? await withCheckedThrowingContinuation { _ = handoff.wait(with: $0) }
        } onCancel: {
            handoff.finish(with: .failure(CancellationError()))
        }
    }
}
