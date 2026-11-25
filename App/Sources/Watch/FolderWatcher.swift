import Foundation
import ShelfCore

/// Watches one folder the user chose (ADR 0020) and hands on the files that arrive in it, once they have settled
/// (`FolderWatch`) and if they meet its rules (`WatchRules`).
///
/// The folder's own events say that an entry appeared or went, so each one is followed by a look at the folder, off
/// the main thread (`BlockingIO`). A file that grows doesn't change its folder: while one is arriving, the folder is
/// looked at again every `FolderWatch.settlingTime`.
@MainActor
final class FolderWatcher {
    enum State: Equatable {
        case starting
        case watching
        case paused
        /// The folder can't be found or opened: unplugged, deleted, or no longer allowed. Tried again every minute.
        case missing
    }

    let id: UUID
    private(set) var state: State {
        didSet { if state != oldValue { onStateChange?() } }
    }
    /// Where the folder is, once found.
    private(set) var location: URL?
    var rules: WatchRules
    /// Files that arrived and meet the rules.
    var onFiles: (([URL]) -> Void)?
    var onStateChange: (() -> Void)?
    /// A fresh bookmark, made because the folder moved or the old one was stale.
    var onBookmarkRefreshed: ((Data) -> Void)?

    private var bookmark: Data
    /// Every access started for this folder, kept for as long as Holdall runs: files already on a shelf from it are
    /// reachable through it until their own bookmarks are resolved at the next launch.
    private(set) var accesses: [SecurityScopedAccess] = []
    private var source: DispatchSourceFileSystemObject?
    private var watch: FolderWatch?
    /// Counts starts, so the answer to an earlier one, arriving late, is dropped.
    private var generation = 0
    private var nextLook: Task<Void, Never>?
    /// The generation of the look under way. A look of an earlier one, still running, leaves this one alone.
    private var lookingGeneration: Int?
    private var needsAnotherLook = false
    /// Files settled and being checked against the rules, not yet handed on.
    private var handingOn: Set<String> = []
    private var retry: Task<Void, Never>?

    /// How long finding and opening the folder, or looking at it, may take: a network share that doesn't answer
    /// leaves the folder `missing` rather than holding the line other file work waits in.
    private static let deadline: Duration = .seconds(20)
    /// Events come in bursts (a hundred files unzipped); one look follows them.
    private static let gatherDelay: Duration = .milliseconds(200)
    private static let retryDelay: Duration = .seconds(60)

    init(id: UUID, bookmark: Data, rules: WatchRules, paused: Bool) {
        self.id = id
        self.bookmark = bookmark
        self.rules = rules
        state = paused ? .paused : .starting
    }

    func start() {
        guard state != .paused else { return }
        begin()
    }

    /// Stops watching until `resume`. Files that arrive meanwhile are left alone, as if they had been there before.
    func pause() {
        halt()
        state = .paused
    }

    func resume() {
        guard state == .paused else { return }
        begin()
    }

    /// Watches the folder `bookmark` now refers to (chosen again).
    func replaceBookmark(_ bookmark: Data) {
        self.bookmark = bookmark
        guard state != .paused else { return }
        begin()
    }

    /// Stops for good. The accesses are kept by the caller, for the files already on a shelf.
    func stop() {
        halt()
        state = .paused
    }

    private func halt() {
        generation += 1
        source?.cancel()
        source = nil
        watch = nil
        nextLook?.cancel()
        nextLook = nil
        needsAnotherLook = false
        handingOn = []
        retry?.cancel()
        retry = nil
    }

    // MARK: Starting

    /// What is found off the main thread when watching starts.
    private struct Opened: Sendable {
        let url: URL
        let access: SecurityScopedAccess
        let freshBookmark: Data?
        let descriptor: Int32
        let listing: [FolderWatch.Entry]
    }

    /// - Parameter carried: Files arriving or being handed on when the folder moved, still taken where it went.
    private func begin(carrying carried: Set<String> = []) {
        halt()
        state = .starting
        let generation = generation
        let bookmark = bookmark
        Task { [weak self] in
            // A drive that never answers leaves the work running past the deadline; what it opens then is closed by
            // nobody until Holdall quits, which only a hung network share can cause.
            let opened = try? await BlockingIO.fileSystem.run(until: .now + Self.deadline) {
                Self.open(bookmark)
            }
            let found = opened ?? nil
            guard let self else {
                // Removed while starting: nothing else will close it.
                if let found { close(found.descriptor) }
                return
            }
            self.opened(found, generation: generation, carrying: carried)
        }
    }

    nonisolated private static func open(_ bookmark: Data) -> Opened? {
        let policy = BookmarkPolicy.securityScoped
        var stale = false
        guard
            let url = try? URL(
                resolvingBookmarkData: bookmark, options: policy.resolutionOptions, relativeTo: nil,
                bookmarkDataIsStale: &stale),
            // In the Trash (`.Trashes` on other volumes) is as good as gone.
            url.pathComponents.allSatisfy({ $0 != ".Trash" && $0 != ".Trashes" })
        else { return nil }
        let access = SecurityScopedAccess(url: url)
        let fresh = stale ? policy.bookmark(for: url) : nil
        let descriptor = Darwin.open(url.path, O_EVTONLY)
        guard descriptor >= 0 else { return nil }
        guard let listing = try? FolderWatch.listing(of: url) else {
            close(descriptor)
            return nil
        }
        return Opened(url: url, access: access, freshBookmark: fresh, descriptor: descriptor, listing: listing)
    }

    private func opened(_ opened: Opened?, generation: Int, carrying carried: Set<String>) {
        guard generation == self.generation, state == .starting else {
            if let opened { close(opened.descriptor) }
            return
        }
        guard let opened else {
            Log.watch.error("Watched folder \(self.id, privacy: .public) can't be found or opened")
            state = .missing
            retry = Task { [weak self] in
                try? await Task.sleep(for: Self.retryDelay)
                guard !Task.isCancelled, let self, state == .missing else { return }
                begin()
            }
            return
        }
        accesses.append(opened.access)
        if let fresh = opened.freshBookmark {
            bookmark = fresh
            onBookmarkRefreshed?(fresh)
        }
        location = opened.url
        var watch = FolderWatch(existing: opened.listing)
        watch.expect(carried)
        self.watch = watch
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: opened.descriptor, eventMask: [.write, .rename, .delete, .revoke], queue: .main)
        let descriptor = opened.descriptor
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.folderChanged() }
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        self.source = source
        state = .watching
        // A file made between the listing and the source starting sent no event the source could see.
        scheduleLook(after: .zero)
        Log.watch.notice(
            "Watching \(opened.url.lastPathComponent, privacy: .public): \(opened.listing.count, privacy: .public) entries already there, left alone"
        )
    }

    // MARK: Looking

    private func folderChanged() {
        guard let source else { return }
        let event = source.data
        if !event.isDisjoint(with: [.rename, .delete, .revoke]) {
            // Moved, deleted or unmounted: found again through its bookmark, or missing.
            Log.watch.notice("Watched folder \(self.id, privacy: .public) moved or went; finding it again")
            begin(carrying: (watch?.arrivingNames ?? []).union(handingOn))
            return
        }
        scheduleLook(after: Self.gatherDelay)
    }

    private func scheduleLook(after delay: Duration) {
        guard nextLook == nil else { return }
        nextLook = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.look()
        }
    }

    private func look() async {
        nextLook = nil
        guard state == .watching, let location else { return }
        let generation = generation
        guard lookingGeneration != generation else {
            needsAnotherLook = true
            return
        }
        lookingGeneration = generation
        let listing = try? await BlockingIO.fileSystem.run(until: .now + Self.deadline) {
            try FolderWatch.listing(of: location)
        }
        // Started again meanwhile (turned off and on, moved): the new watch looks for itself.
        guard generation == self.generation, var watch else { return }
        guard let listing else {
            // Unreadable for now: its events will say if it went.
            lookingGeneration = nil
            scheduleLook(after: .seconds(FolderWatch.settlingTime * 5))
            return
        }
        let settled = watch.look(at: listing, time: ProcessInfo.processInfo.systemUptime)
        self.watch = watch
        if !settled.isEmpty {
            let urls = settled.map { location.appendingPathComponent($0) }
            handingOn = Set(settled)
            let rules = rules
            let taken =
                (try? await BlockingIO.fileSystem.run(until: .now + Self.deadline) {
                    urls.filter { url in WatchedFile.read(url).map(rules.matches) ?? false }
                }) ?? []
            Log.watch.notice(
                "Watched folder \(location.lastPathComponent, privacy: .public): \(settled.count, privacy: .public) new, \(taken.count, privacy: .public) meet its rules"
            )
            // Paused or stopped meanwhile: left alone. Moved: carried over, and taken where the folder went.
            guard generation == self.generation else { return }
            handingOn = []
            if !taken.isEmpty { onFiles?(taken) }
        }
        lookingGeneration = nil
        if needsAnotherLook {
            needsAnotherLook = false
            scheduleLook(after: Self.gatherDelay)
        } else if self.watch?.isWaiting == true {
            scheduleLook(after: .seconds(FolderWatch.settlingTime))
        }
    }
}
