import Foundation
import ShelfCore

/// Watches one folder the user chose (ADR 0020) and hands on the files that arrive in it, once they have settled
/// (`FolderWatch`) and if they meet its rules (`WatchRules`).
///
/// The folder's own events say that an entry appeared or went, so each one is followed by a look at the folder, off
/// the main thread. A file that grows doesn't change its folder: while one is arriving, the folder is looked at again
/// every `FolderWatch.settlingTime`.
///
/// Listing the folder and reading each file that settled take their turn on their drive (`VolumeReads`) for as long as
/// they need. Every answer counts by itself, so a slow drive's files arrive as they are read, and one that stops
/// answering picks up where it was.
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
    /// `false` while files must wait: Holdall may be about to quit.
    var mayHandOn: (() -> Bool)?
    var onStateChange: (() -> Void)?
    /// A fresh bookmark, made because the folder moved or the old one was stale.
    var onBookmarkRefreshed: ((Data) -> Void)?

    private var bookmark: Data
    /// Every access started for this folder, kept for as long as Holdall runs: files already on a shelf from it are
    /// reachable through it until their own bookmarks are resolved at the next launch.
    private(set) var accesses: [SecurityScopedAccess] = []
    // Shared across folders so a single drive can hold at most two reads.
    #if DEBUG
        private static let reads = VolumeReads(
            lane: .fileSystem, volume: { DebugHangingVolume.volume(of: $0) ?? VolumeKey.of($0) },
            pause: { DebugHangingVolume.pause(reading: $0) })
    #else
        private static let reads = VolumeReads(lane: .fileSystem)
    #endif
    private var source: DispatchSourceFileSystemObject?
    private var watch: FolderWatch?
    /// Counts starts, so the answer to an earlier one, arriving late, is dropped.
    private var generation = 0
    private var nextLook: (at: ContinuousClock.Instant, task: Task<Void, Never>)?
    private var listing: Task<Void, Never>?
    private var needsAnotherLook = false
    /// A completed read stays pending until a fresh listing confirms the file didn't change meanwhile.
    private var checks: [String: Task<Void, Never>] = [:]
    private var answers: [String: WatchedFile?] = [:]
    private var retry: Task<Void, Never>?

    /// How long finding and opening the folder may take: a network share that doesn't answer leaves it `missing`.
    private static let deadline: Duration = .seconds(20)
    /// Events come in bursts (a hundred files unzipped); one look follows them.
    private static let gatherDelay: Duration = .milliseconds(200)
    private static let retryDelay: Duration = .seconds(60)
    /// Don't wait for a whole slow batch before delivering what is ready.
    private static let batchDelay: Duration = .seconds(5)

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
        nextLook?.task.cancel()
        nextLook = nil
        listing?.cancel()
        listing = nil
        needsAnotherLook = false
        for check in checks.values { check.cancel() }
        checks = [:]
        answers = [:]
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
                begin(carrying: carried)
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
            "Watching folder \(self.id, privacy: .public): \(opened.listing.count, privacy: .public) entries already there, left alone"
        )
    }

    // MARK: Looking

    private func folderChanged() {
        guard let source else { return }
        let event = source.data
        if !event.isDisjoint(with: [.rename, .delete, .revoke]) {
            // Moved, deleted or unmounted: found again through its bookmark, or missing.
            Log.watch.notice("Watched folder \(self.id, privacy: .public) moved or went; finding it again")
            begin(carrying: watch?.arrivingNames ?? [])
            return
        }
        scheduleLook(after: Self.gatherDelay)
    }

    private func scheduleLook(after delay: Duration) {
        // A new arrival needn't wait behind a slow retry. A burst still gets just one look.
        let at = ContinuousClock.now + delay
        if let nextLook {
            guard at < nextLook.at else { return }
            nextLook.task.cancel()
        }
        let task = Task { [weak self] in
            try? await Task.sleep(until: at, clock: .continuous)
            guard !Task.isCancelled else { return }
            self?.look()
        }
        nextLook = (at, task)
    }

    private func look() {
        nextLook = nil
        guard state == .watching, let location else { return }
        guard listing == nil else {
            needsAnotherLook = true
            return
        }
        let ready = Array(answers.keys)
        listing = Task { [weak self] in
            let found = try? await Self.reads.read(location) { try FolderWatch.listing(of: $0) }
            guard !Task.isCancelled else { return }
            self?.listed(found, in: location, ready: ready)
        }
    }

    private func listed(_ found: [FolderWatch.Entry]?, in location: URL, ready: [String]) {
        listing = nil
        if needsAnotherLook {
            needsAnotherLook = false
            scheduleLook(after: Self.gatherDelay)
        }
        guard let found else { return scheduleLook(after: Self.batchDelay) }
        guard mayHandOn?() ?? true else { return scheduleLook(after: .seconds(1)) }

        let time = ProcessInfo.processInfo.systemUptime
        for name in watch?.look(at: found, time: time) ?? [] {
            // A new version of the file invalidates an older read, finished or not.
            checks[name]?.cancel()
            answers[name] = nil
            checks[name] = Task { [weak self] in
                let file = try? await Self.reads.read(location.appending(path: name), urgency: .ahead, WatchedFile.read)
                guard !Task.isCancelled, let self else { return }
                checks[name] = nil
                answers.updateValue(file, forKey: name)
                scheduleLook(after: checks.isEmpty ? .zero : Self.batchDelay)
            }
        }

        // Only answers from before this listing were rechecked. A file that resumed growing settles again.
        var files: [URL] = []
        for name in ready.sorted() {
            guard let file = answers.removeValue(forKey: name) else { continue }
            if watch?.checked(name, meetsRules: file.map(rules.matches), time: time) == true {
                files.append(location.appending(path: name))
            }
        }
        if let delay = watch?.nextLookDelay(at: time) { scheduleLook(after: delay) }
        if !files.isEmpty { onFiles?(files) }
    }
}
