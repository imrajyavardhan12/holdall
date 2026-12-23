import AppKit
import ShelfCore

/// Creates, tracks, archives, pins and restores shelves.
@MainActor
final class ShelfCoordinator {
    /// Added to a pinned shelf that had to show first.
    private enum Addition {
        case content(DroppedContent)
        case delivery(ShortcutFiles.Delivery)

        /// Files already in hand. A link to a missing pin must never open another shelf (ADR 0016).
        var hasFiles: Bool {
            switch self {
            case .delivery, .content(.files), .content(.copies): true
            default: false
            }
        }
    }

    private let ingestor: DropIngestor
    private let storage: ItemStorage
    private let preferences: Preferences
    private let thumbnails = ThumbnailProvider()
    /// `nil` when the archive could not be loaded; shelves then are not remembered, and the menu says so.
    private var archive: RecentShelfArchive?
    /// `nil` when the pinned shelves could not be loaded; shelves then can't be pinned (ADR 0010).
    private let pinned: PinnedShelfStore?
    /// One for all shelves, so it knows every file still stuck.
    private let bookmarkMaker: BookmarkMaker
    private var shelves: [ShelfController] = [] {
        didSet {
            if shelves.isEmpty != oldValue.isEmpty { onOpenShelvesChange?() }
        }
    }
    /// Called when the first shelf opens, and when the last one closes.
    var onOpenShelvesChange: (() -> Void)?
    private var cleanupTask: Task<Void, Never>?

    typealias QuitProblem = QuitFlow.Problem
    typealias QuitChoice = QuitFlow.Choice

    var decideQuit: (QuitProblem) -> QuitChoice = { problem in
        let alert = NSAlert()
        alert.messageText = "Quit without saving all shelf changes?"
        switch problem {
        case .fileAction:
            alert.messageText = "Holdall is still changing files."
            alert.informativeText = "Wait for the action to finish before quitting, or cancel the quit to keep working."
            alert.addButton(withTitle: "Wait")
            alert.addButton(withTitle: "Cancel Quit")
            NSApp.activate()
            return alert.runModal() == .alertFirstButtonReturn ? .retry : .cancel
        case .missingItems:
            alert.informativeText =
                "Some files are unavailable. Reconnect their drive and retry, or quit without keeping those items."
        case .writeFailed:
            alert.informativeText =
                "Holdall couldn’t write its shelf data. Check available disk space and retry. If you quit now, unsaved changes will be lost."
        case .tooManyShelves(let excess):
            let kept = RecentShelfArchive.defaultCapacity
            alert.messageText =
                excess == 1 ? "Quit and lose 1 shelf?" : "Quit and lose \(excess) shelves?"
            alert.informativeText =
                "Holdall keeps the newest \(kept) unpinned shelves when it quits, so "
                + (excess == 1
                    ? "1 older one would be lost. To keep it, cancel and pin it."
                    : "\(excess) older ones would be lost. To keep them, cancel and pin the shelves you need.")
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Quit Anyway").hasDestructiveAction = true
            NSApp.activate()
            return alert.runModal() == .alertSecondButtonReturn ? .quit : .cancel
        }
        alert.addButton(withTitle: "Retry")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Quit Anyway").hasDestructiveAction = true
        NSApp.activate()
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .retry
        case .alertThirdButtonReturn: return .quit
        default: return .cancel
        }
    }

    /// Whether to close shelves without the items on them that can't be saved.
    var decideClose: (CloseQuestion) -> Bool = { question in
        let alert = NSAlert()
        alert.messageText = question.message
        alert.informativeText = question.explanation
        alert.addButton(withTitle: "Keep Open")
        alert.addButton(withTitle: "Close Anyway").hasDestructiveAction = true
        NSApp.activate()
        return alert.runModal() == .alertSecondButtonReturn
    }
    /// Whether that question is on screen, or about to be: never two at once.
    private var isAskingToClose = false

    /// Late items being bookmarked, on no shelf until then.
    private var lateItems: [UUID: Task<Void, Never>] = [:]
    private var quitReply: ((Bool) -> Void)?
    private var quitFlow = QuitFlow()
    private var quitTimer: Task<Void, Never>?
    /// How long quitting waits for files before it asks: a slow drive with many of them can take minutes, and a logout
    /// waits for Holdall. Changed only by debug checks.
    var quitPatience: Duration = .seconds(20)
    /// How long after Quit Anyway: bookmarks made while the alert was up arrive within a fraction of this.
    private static let handOverPatience: Duration = .seconds(1)
    /// Pinned shelves changed since they were last saved. Saved once the current burst of changes is over (the
    /// end of this turn of the main run loop), so a drop of many items or a display change writes each shelf once.
    private var unsavedShelves: Set<UUID> = []
    private var saveTask: Task<Void, Never>?
    private var partialSaves: Task<Void, Never>?
    /// Pinned shelves being shown, while their files are resolved, and whether quietly: only links asked (ADR 0016).
    private var showingPinned: [UUID: Bool] = [:]
    /// What was added to pinned shelves being shown, added once they have (ADR 0016, 0018).
    private var waitingContent: [UUID: [Addition]] = [:]
    /// Recent shelves the user is reopening (⌃⌥⌘R, the menu), while their files are resolved.
    private var reopeningForUser: Set<UUID> = []
    /// Recent shelves a link is reopening. Kept apart: a link's reopen is quieter and stricter than the user's (ADR
    /// 0016), so the user asking for the same shelf starts their own.
    private var reopeningForLink: Set<UUID> = []
    /// Most reopens of the user's resolving at once, so a burst of presses can't take every `BlockingIO.fileSystem` lane.
    /// It doesn't bound them over time: a resolve past its deadline still holds its lane until the system returns, as a
    /// pinned shelf's does. Bounding that is `BlockingIO`'s to do, for every caller.
    private static let maximumUserReopens = 3

    /// Holdall's own item files changed this recently are never cleaned up: a drop may still be arriving
    /// (file promises can take up to two minutes) before any shelf refers to it.
    nonisolated static let cleanupGracePeriod: TimeInterval = 10 * 60

    /// Applies to new shelves and, when changed, to every open shelf.
    var appearance: ShelfAppearance = .glass {
        didSet { shelves.forEach { $0.appearance = appearance } }
    }

    /// Whether shelves dock at the screen edges. Turned off, docked shelves slide out and stay out.
    var docksShelves = true {
        didSet { shelves.forEach { $0.docksAtEdges = docksShelves } }
    }

    /// Folders actions copy and move items to (ADR 0021), shared by every shelf. Set before shelves are made.
    var savedFolders: SavedFolders?

    /// Whether dropped links fetch their page title and preview image.
    var fetchesLinkPreviews: Bool {
        get { ingestor.fetchesLinkPreviews }
        set { ingestor.fetchesLinkPreviews = newValue }
    }

    init(storage: ItemStorage, archive: RecentShelfArchive?, pinned: PinnedShelfStore?, preferences: Preferences) {
        self.ingestor = DropIngestor(storage: storage)
        self.storage = storage
        self.archive = archive
        self.pinned = pinned
        self.preferences = preferences
        #if DEBUG
            bookmarkMaker = BookmarkMaker(
                policy: .securityScoped, storage: storage,
                volume: { DebugHangingVolume.volume(of: $0) ?? VolumeKey.of($0) },
                beforeReading: { DebugHangingVolume.pause(reading: $0) })
        #else
            bookmarkMaker = BookmarkMaker(policy: .securityScoped, storage: storage)
        #endif
        ingestor.previews.onDrained = { [weak self] in self?.finishQuitIfReady() }
    }

    var hasOpenShelves: Bool { !shelves.isEmpty }

    #if DEBUG
        var debugOpenShelves: [ShelfController] { shelves }
    #endif
    var canRestore: Bool { archive?.shelves.isEmpty == false }

    /// Whether closed shelves are kept in Recent: not when it could not be loaded.
    var remembersShelves: Bool { archive != nil }

    /// Begins a new Recent when the old one can't be read, at the user's word. The old file is kept beside it, but not
    /// what only its shelves held in Holdall's storage: nothing can say any more what that is.
    @discardableResult
    func startRecentOver(_ archive: @autoclosure () throws -> RecentShelfArchive = try .applicationDefault()) -> Bool {
        guard !remembersShelves else { return true }
        do {
            let archive = try archive()
            // It may only have been out of reach for a moment.
            do { try archive.load() } catch { try archive.startOver() }
            self.archive = archive
            Log.shelf.notice("Recent shelves started over")
            scheduleStorageCleanup()
            return true
        } catch {
            Log.shelf.error("Could not start recent shelves over: \(error.logCode, privacy: .public)")
            NSSound.beep()
            return false
        }
    }

    /// Recently closed shelves, newest first.
    var recentShelves: [ArchivedShelf] { archive?.shelves ?? [] }

    /// Removes one shelf from Recent Shelves and schedules storage cleanup for any files only it held.
    @discardableResult
    func removeRecent(id: UUID) -> Bool {
        guard let archive else { return false }
        do {
            try archive.remove(id: id)
            scheduleStorageCleanup()
            return true
        } catch {
            Log.shelf.error("Could not remove recent shelf: \(error.logCode, privacy: .public)")
            NSSound.beep()
            return false
        }
    }

    /// Clears all Recent Shelves and schedules storage cleanup for files no open or pinned shelf holds.
    @discardableResult
    func clearRecent() -> Bool {
        guard let archive else { return false }
        do {
            try archive.removeAll()
            scheduleStorageCleanup()
            return true
        } catch {
            Log.shelf.error("Could not clear recent shelves: \(error.logCode, privacy: .public)")
            NSSound.beep()
            return false
        }
    }

    /// Pinned shelves in the order they were pinned, and whether each is showing. `nil` when they are unavailable.
    var pinnedShelves: [(shelf: PinnedShelf, isOpen: Bool)]? {
        pinned.map { store in
            store.shelves.map { shelf in (shelf, shelves.contains { $0.id == shelf.id }) }
        }
    }

    /// Opens an empty shelf centered on `point`, or where Settings says new shelves open when `point` is `nil`.
    /// `forDrag`: a drag opened it at the pointer, which it must stay under, so the drop lands on it.
    @discardableResult
    func openShelf(at point: CGPoint? = nil, forDrag: Bool = false) -> ShelfController {
        let shelf = makeShelf()
        present(shelf, at: point, forDrag: forDrag)
        return shelf
    }

    /// Opens a shelf where Settings says new shelves open, holding what the clipboard holds. Returns `false`, opening
    /// nothing, when the clipboard holds nothing a shelf takes.
    @discardableResult
    func openShelfFromClipboard() -> Bool {
        // Read first: a shelf is made only when there is something to put on it.
        guard let content = DroppedContent.read(from: .general) else {
            Log.shelf.notice("Clipboard holds nothing a shelf takes")
            return false
        }
        openShelf(holding: content, at: nil)
        return true
    }

    /// Opens a shelf centered on `point` (or where Settings says, when `nil`) holding content read already.
    @discardableResult
    func openShelf(holding content: DroppedContent, at point: CGPoint?) -> ShelfController {
        let shelf = makeShelf()
        present(shelf, at: point)
        shelf.ingest(content)
        return shelf
    }

    /// Reads what a shortcut passed, off the main thread: its files may be on a drive that doesn't answer, and copying
    /// them takes as long as it takes. Throws `BlockingIO.TimedOut` past the deadline.
    func receive(_ files: [ShortcutFile]) async throws -> ShortcutFiles.Delivery {
        let storage = storage
        return try await BlockingIO.fileSystem.run(until: .now + Self.shortcutFilesDeadline) {
            ShortcutFiles.receive(files, storage: storage)
        }
    }

    /// Opens a shelf where Settings says, holding what a shortcut passed and the access that came with it.
    @discardableResult
    func openShelf(holding delivery: ShortcutFiles.Delivery) -> ShelfController {
        let shelf = makeShelf(contents: ShelfContents(delivery.items, accessTokens: delivery.accessTokens))
        present(shelf, at: nil)
        return shelf
    }

    /// Reopens the most recently closed shelf not being reopened already, so pressing ⌃⌥⌘R twice reopens two. Returns
    /// `false` when there is none. A shelf that can't open but stays in Recent (`RestoredShelf.isOutOfReach`) is passed
    /// over for the one under it: the newest, it would otherwise be all this ever tries.
    @discardableResult
    func restoreMostRecent() -> Bool { restoreMostRecent(passing: []) }

    private func restoreMostRecent(passing passed: Set<UUID>) -> Bool {
        guard let latest = archive?.newest(besides: passed.union(reopeningForUser)) else { return false }
        return restoreRecent(id: latest.id, passing: passed)
    }

    /// Reopens a recently closed shelf. Its files are resolved off the main thread, since mounting a drive for them can
    /// wait on the network; past the deadline the Mac beeps and the shelf stays in Recent. Returns `false` when there
    /// is no such shelf, or `maximumUserReopens` are on their way already; a reopen that fails later beeps.
    @discardableResult
    func restoreRecent(id: UUID) -> Bool { restoreRecent(id: id, passing: nil) }

    /// `passed`: the shelves passed over for this one so far, or `nil` when it was asked for by name.
    private func restoreRecent(id: UUID, passing passed: Set<UUID>?) -> Bool {
        guard let archive, let saved = archive.shelves.first(where: { $0.id == id }) else { return false }
        // On its way already: it will open, or beep.
        guard !reopeningForUser.contains(id) else { return true }
        guard reopeningForUser.count < Self.maximumUserReopens else {
            Log.shelf.notice(
                "Not reopening a recent shelf: \(Self.maximumUserReopens, privacy: .public) are on their way")
            return false
        }
        reopeningForUser.insert(id)
        let policy = archive.bookmarkPolicy
        let mounts = passed == nil || archive.mountsDrives(for: saved)
        Task { [weak self] in
            let restored = try? await BlockingIO.fileSystem.run(until: .now + Self.showDeadline) {
                RecentShelfArchive.resolve(saved, policy: policy, mounts: mounts)
            }
            self?.finishRestoring(saved, restored: restored, passing: passed)
        }
        return true
    }

    private func finishRestoring(_ saved: ArchivedShelf, restored: RestoredShelf?, passing passed: Set<UUID>?) {
        reopeningForUser.remove(saved.id)
        guard let restored else {
            Log.shelf.error("A recent shelf's files didn't answer in time; it stays in Recent")
            archive?.didNotAnswer(saved)
            NSSound.beep()
            return
        }
        guard let archive, let current = archive.shelves.first(where: { $0.id == saved.id }) else {
            // A link reopening it too got there first: it is open, as asked.
            if shelves.contains(where: { $0.id == saved.id }) { return }
            Log.shelf.notice("A recent shelf left Recent while it was being reopened")
            NSSound.beep()
            return
        }
        // Changed meanwhile (an item arrived for it after it closed): reopen it as it is now.
        guard current == saved else {
            _ = restoreRecent(id: saved.id, passing: passed)
            return
        }
        // Only the items that opened leave Recent.
        do {
            try archive.didRestore(saved, restored)
        } catch {
            Log.shelf.error("Not reopening a recent shelf: \(error.logCode, privacy: .public)")
            NSSound.beep()
            return
        }
        if restored.unavailableCount > 0 {
            Log.shelf.notice(
                "\(restored.unavailableCount, privacy: .public) unavailable item(s) of a recent shelf stay in Recent")
        }
        guard !restored.items.isEmpty else {
            if let passed, restoreMostRecent(passing: passed.union([saved.id])) { return }
            NSSound.beep()
            return
        }

        let shelf = makeShelf(
            id: saved.id, contents: ShelfContents(restoring: restored), label: saved.label ?? ShelfLabel()
        )
        present(shelf, at: nil)
        if restored.unavailableCount > 0 { shelf.reportUnavailable(restored.unavailableCount) }
    }

    /// Reopens the most recently closed shelf for a link (ADR 0016), which must never remove anything: resolved off
    /// the main thread without mounting a drive, and reopened only when every item is within reach. Otherwise the shelf
    /// stays in Recent as it was. `passed`: shelves found out of reach, as `restoreMostRecent` passes over them.
    func reopenMostRecentForLink(passing passed: Set<UUID> = []) {
        guard let archive, let latest = archive.newest(besides: passed) else { return }
        guard !reopeningForUser.contains(latest.id), reopeningForLink.insert(latest.id).inserted else {
            Log.shelf.notice("Not reopening the last shelf for a link: it is being reopened already")
            return
        }
        let policy = archive.bookmarkPolicy
        Task { [weak self] in
            let restored = try? await BlockingIO.fileSystem.run(until: .now + Self.showDeadline) {
                RecentShelfArchive.resolve(latest, policy: policy, mounts: false)
            }
            self?.finishReopeningForLink(latest, restored: restored, passing: passed)
        }
    }

    private func finishReopeningForLink(_ saved: ArchivedShelf, restored: RestoredShelf?, passing passed: Set<UUID>) {
        reopeningForLink.remove(saved.id)
        if restored?.isOutOfReach == true {
            reopenMostRecentForLink(passing: passed.union([saved.id]))
            return
        }
        guard let restored, restored.isComplete else {
            Log.shelf.notice("Not reopening the last shelf for a link: some of its items are out of reach")
            return
        }
        guard let archive, archive.shelves.contains(saved) else {
            Log.shelf.notice("Not reopening the last shelf for a link: it left Recent or changed meanwhile")
            return
        }
        do {
            try archive.remove(id: saved.id)
        } catch {
            Log.shelf.error(
                "Not reopening the last shelf for a link: \(error.logCode, privacy: .public)")
            return
        }
        let shelf = makeShelf(
            id: saved.id, contents: ShelfContents(restoring: restored), label: saved.label ?? ShelfLabel()
        )
        present(shelf, at: nil)
    }

    /// Shows a pinned shelf where it was, or brings it to the front if it is showing already. `quietly`: for a link,
    /// which never beeps when the shelf can't show (ADR 0016).
    func showPinned(id: UUID, quietly: Bool = false) {
        if let open = shelves.first(where: { $0.id == id }) {
            open.bringToFront()
            return
        }
        guard let pinned, let saved = pinned.shelf(id: id) else { return }
        if let showingQuietly = showingPinned[id] {
            // Being shown already. The user asking too makes a failure beep, as it would have.
            showingPinned[id] = showingQuietly && quietly
            return
        }
        showingPinned[id] = quietly
        // Resolving bookmarks can block on a drive that doesn't answer (a sleeping network share), so it runs off the
        // main thread, with a deadline: past it the shelf stays hidden, its saved record untouched.
        let policy = pinned.bookmarkPolicy
        Task { [weak self] in
            let restored = try? await BlockingIO.fileSystem.run(until: .now + Self.showDeadline) {
                PinnedShelfStore.resolve(saved, policy: policy)
            }
            self?.finishShowing(saved, restored: restored)
        }
    }

    /// The pinned shelf `reference` names, if one does (`ShelfReference.match`).
    func pinnedShelfID(matching reference: ShelfReference) -> UUID? {
        reference.match(in: pinned?.shelves.map { ($0.id, $0.label.name) } ?? [])
    }

    /// Adds content to a pinned shelf and brings it to the front, showing it first if it is hidden: the content then
    /// waits until the shelf has shown, and lands on it as it is then. `quietly`: for a link, which never beeps if the
    /// shelf can't show (ADR 0016); a shortcut has someone running it. Returns `false` when there is no such shelf.
    @discardableResult
    func add(_ content: DroppedContent, toPinned id: UUID, quietly: Bool = true) -> Bool {
        if let open = shelves.first(where: { $0.id == id }) {
            open.ingest(content)
            open.bringToFront()
            return true
        }
        guard pinned?.shelf(id: id) != nil else { return false }
        waitingContent[id, default: []].append(.content(content))
        showPinned(id: id, quietly: quietly)
        return true
    }

    /// Adds what a shortcut passed to a pinned shelf, as `add(_:toPinned:)` does for a link. Someone ran the shortcut,
    /// so the Mac beeps if the shelf can't show. Returns `false` when there is no such shelf any more.
    func add(_ delivery: ShortcutFiles.Delivery, toPinned id: UUID) -> Bool {
        if let open = shelves.first(where: { $0.id == id }) {
            open.receive(delivery)
            open.bringToFront()
            return true
        }
        guard pinned?.shelf(id: id) != nil else { return false }
        waitingContent[id, default: []].append(.delivery(delivery))
        showPinned(id: id)
        return true
    }

    /// Puts files found in a watched folder on that folder's pinned shelf (ADR 0020), showing it if it is hidden, or on
    /// a new pinned shelf named after the folder when it has none: it never had one, or it was unpinned. Returns the
    /// shelf's id, or `nil` when shelves can't be pinned; the files then open on a shelf that isn't.
    func addWatchedFiles(_ urls: [URL], toShelf id: UUID?, named name: String) -> UUID? {
        let content = DroppedContent.files(urls)
        if let id, pinned?.shelf(id: id) != nil {
            add(content, toPinned: id)
            return id
        }
        guard pinned != nil else {
            openShelf(holding: content, at: nil)
            return nil
        }
        // Pinned while empty, which saves at once; the files then save as their bookmarks are made.
        let shelf = makeShelf(label: ShelfLabel().renamed(name))
        present(shelf, at: nil)
        setPinned(shelf, true)
        shelf.ingest(content)
        return shelf.isPinned ? shelf.id : nil
    }

    /// How long showing a pinned shelf, or reopening a recent one, may wait on its files.
    private static let showDeadline: Duration = .seconds(20)
    /// How long a shortcut's files may take to read.
    private static let shortcutFilesDeadline: Duration = .seconds(30)

    private func finishShowing(_ saved: PinnedShelf, restored: RestoredShelf?) {
        defer { finishQuitIfReady() }
        let quietly = showingPinned.removeValue(forKey: saved.id) ?? false
        // Shown some other way meanwhile: what waited for it goes there.
        if let open = shelves.first(where: { $0.id == saved.id }) {
            addWaitingContent(to: open)
            return
        }
        guard let pinned, let restored, let current = pinned.shelf(id: saved.id) else {
            Log.shelf.error("A pinned shelf didn't answer in time or was unpinned")
            recoverWaitingFiles(for: saved.id)
            if !quietly { NSSound.beep() }
            return
        }
        // Changed meanwhile (an item arrived for it): show it as it is now.
        guard current == saved else {
            showPinned(id: saved.id, quietly: quietly)
            return
        }
        pinned.didRestore(saved, restored)
        if restored.unavailableCount > 0 {
            Log.shelf.info("\(restored.unavailableCount) item(s) of a pinned shelf are out of reach")
        }
        let shelf = makeShelf(
            id: saved.id, contents: ShelfContents(restoring: restored), label: saved.label)
        shelf.isPinned = true
        if let placement = saved.placement {
            register(shelf)
            shelf.show(at: placement)
        } else {
            present(shelf, at: nil)
        }
        // Saved again: it is open now.
        save(shelf)
        addWaitingContent(to: shelf)
    }

    /// The shortcut already returned. Keep its files and their access on a regular shelf if the pin can't open.
    private func recoverWaitingFiles(for id: UUID) {
        let files = waitingContent.removeValue(forKey: id)?.filter(\.hasFiles) ?? []
        guard !files.isEmpty else { return }
        let fallback = openShelf(at: nil)
        deliver(files, to: fallback)
        // Without Recent the fallback can't survive a quit. Leave it open instead.
        if archive == nil { stopWaitingToQuit() }
    }

    /// Cancels a quit that waits for files: a shelf has something to say first.
    private func stopWaitingToQuit() {
        guard let reply = quitReply else { return }
        quitReply = nil
        quitTimer?.cancel()
        reply(false)
    }

    private func addWaitingContent(to shelf: ShelfController) {
        deliver(waitingContent.removeValue(forKey: shelf.id) ?? [], to: shelf)
    }

    private func deliver(_ additions: [Addition], to shelf: ShelfController) {
        for addition in additions {
            switch addition {
            case .content(let content): shelf.ingest(content)
            case .delivery(let delivery): shelf.receive(delivery)
            }
        }
    }

    /// Shows the pinned shelves that were showing when Holdall last quit.
    func reopenPinnedShelves() {
        for shelf in pinned?.shelves ?? [] where shelf.isOpen {
            showPinned(id: shelf.id)
        }
    }

    // MARK: Quitting

    /// Let AppKit keep servicing the main loop until in-flight bookmark reads finish or time out.
    func requestQuit(reply: @escaping (Bool) -> Void) -> NSApplication.TerminateReply {
        quitFlow = QuitFlow()
        for shelf in shelves { shelf.prepareForQuit(isKept: isKept(shelf)) }
        return continueQuit(reply: reply)
    }

    /// New watched files stay in their folder while quit waits for the shelves it already has.
    var isQuitting: Bool { quitReply != nil }

    private var changingFiles: Bool { shelves.contains(where: \.isChangingFiles) }

    private var preparingSaves: Bool {
        shelves.contains { $0.isPreparingSave && isKept($0) }
    }

    private var hasArrivals: Bool {
        ingestor.previews.isPending || !lateItems.isEmpty
            || waitingContent.values.contains { $0.contains(where: \.hasFiles) }
            || shelves.contains { $0.isIdentifyingDrops && isKept($0) }
    }

    /// Whether anything saves the shelf when it closes. Without Recent (it didn't load) only a pin does, and waiting
    /// for the files of other shelves, or asking about them, would be for nothing.
    private func isKept(_ shelf: ShelfController) -> Bool {
        shelf.isPinned || shelf.requests.pinAfterBookmarks || archive != nil
    }

    private func finishQuitIfReady() {
        if quitReply != nil, !changingFiles, !preparingSaves, !hasArrivals { resumeQuit() }
    }

    private func resumeQuit() {
        guard let reply = quitReply else { return }
        quitReply = nil
        quitTimer?.cancel()
        let decision = continueQuit(reply: reply)
        if decision != .terminateLater { reply(decision == .terminateNow) }
    }

    private func continueQuit(reply: @escaping (Bool) -> Void) -> NSApplication.TerminateReply {
        while true {
            ingestor.previews.skip()
            let problem: QuitProblem
            switch quitFlow.next(isPreparing: preparingSaves, hasArrivals: hasArrivals, changingFiles: changingFiles) {
            case .wait(let patience):
                quitReply = reply
                let limit = patience == .full ? quitPatience : Self.handOverPatience
                quitTimer = Task { [weak self] in
                    try? await Task.sleep(for: limit)
                    guard !Task.isCancelled, let self else { return }
                    quitFlow.runOutOfPatience()
                    resumeQuit()
                }
                return .terminateLater
            case .ask(let found):
                problem = found
            case .save(let accepted):
                guard let found = saveForQuit(accepting: accepted) else {
                    // Any queued files still here were explicitly given up with Quit Anyway.
                    waitingContent.removeAll()
                    for shelf in shelves { shelf.finishClose() }
                    return .terminateNow
                }
                problem = found
            }
            // Live shelves are checked again after the modal alert.
            switch quitFlow.chose(decideQuit(problem), about: problem) {
            // Files still being read go on, and their shelves are saved once they are ready.
            case .cancel: return .terminateCancel
            case .prepareAgain: for shelf in shelves { shelf.prepareForQuit(isKept: isKept(shelf)) }
            case .carryOn: break
            }
        }
    }

    /// Pins are saved as open. Write Recent last, in one transaction, so Cancel never leaves
    /// a still-open shelf in Recent. Even on Quit Anyway, save everything we can.
    private func saveForQuit(accepting loss: Set<QuitProblem>) -> QuitProblem? {
        var problem: QuitProblem?
        for shelf in shelves where shelf.isPinned || shelf.requests.pinAfterBookmarks {
            // Asked for already: pinned with what is ready, rather than not at all.
            let isNew = !shelf.isPinned
            shelf.isPinned = true
            guard let saved = save(shelf) else {
                if isNew { shelf.isPinned = false }
                if !loss.contains(.writeFailed) { problem = .writeFailed }
                continue
            }
            shelf.requests.pinAfterBookmarks = false
            if !saved.unsaved.isEmpty, !loss.contains(.missingItems), problem == nil { problem = .missingItems }
        }
        let recent = shelves.filter { !$0.isPinned && !$0.items.isEmpty }
        let accepted = loss.compactMap { if case .tooManyShelves(let excess) = $0 { excess } else { nil } }.max() ?? 0
        if let problem { return problem }
        do {
            try archive?.archiveOnQuit(
                recent.map { ($0.id, $0.label, $0.items, $0.bookmarksMadeAhead) },
                skippingUnprepared: loss.contains(.missingItems), losing: accepted)
        } catch is ItemBookmark.NotPrepared {
            return .missingItems
        } catch let error as RecentShelfArchive.TooManyShelves {
            return .tooManyShelves(error.excess)
        } catch {
            Log.shelf.error("Could not save Recent at quit: \(error.logCode, privacy: .public)")
            if !loss.contains(.writeFailed) { return .writeFailed }
        }
        return nil
    }

    func closeAll() {
        for shelf in shelves { shelf.close() }
    }

    // MARK: Shelf lifecycle

    private func makeShelf(
        id: UUID = UUID(), contents: ShelfContents = ShelfContents(), label: ShelfLabel = ShelfLabel()
    ) -> ShelfController {
        ShelfController(
            id: id, contents: contents, label: label,
            bookmarkMaker: bookmarkMaker, appearance: appearance,
            docksAtEdges: docksShelves,
            ingestor: ingestor,
            storage: storage, preferences: preferences, thumbnails: thumbnails, savedFolders: savedFolders)
    }

    /// Shows a new shelf centered on `point`, or where Settings says new shelves open (ADR 0013). A shelf there
    /// already makes it step aside: freely, or, for a drag, only while it stays under the pointer.
    private func present(_ shelf: ShelfController, at point: CGPoint?, forDrag: Bool = false) {
        // Placed before it counts as open, so it doesn't step aside from itself.
        let frame = frame(forNewShelfAt: point, forDrag: forDrag)
        register(shelf)
        shelf.show(in: frame)
    }

    private func frame(forNewShelfAt point: CGPoint?, forDrag: Bool) -> NSRect {
        let screens = ShelfController.screens
        let occupied = shelves.map { CGPoint(x: $0.placement.x, y: $0.placement.y) }
        if point == nil, preferences.newShelfLocation == .lastPlace, let place = preferences.lastShelfPlace,
            let frame = NewShelfPlacement.atLastPlace(
                place.origin, size: ShelfController.size, screens: screens, occupied: occupied)
        {
            return frame
        }
        let point = point ?? NSEvent.mouseLocation
        return forDrag
            ? NewShelfPlacement.underPointer(point, size: ShelfController.size, screens: screens, occupied: occupied)
            : NewShelfPlacement.centered(on: point, size: ShelfController.size, screens: screens, occupied: occupied)
    }

    private func register(_ shelf: ShelfController) {
        shelf.canPin = pinned != nil
        shelf.onClose = { [weak self] closed in
            self?.shelfDidClose(closed)
        }
        shelf.onChange = { [weak self] changed in
            guard changed.isPinned else { return }
            self?.scheduleSave(of: changed)
        }
        shelf.onBookmarks = { [weak self] shelf in
            // A change like any other, whatever asked for them. Saved with the rest (`onSavePrepared`).
            if shelf.isPinned { self?.unsavedShelves.insert(shelf.id) }
        }
        shelf.onSavePrepared = { [weak self] shelf in
            guard let self, !shelf.isClosed else { return }
            // Pin first: a close requested in the meantime should hide it, not send it to Recent.
            if shelf.requests.pinAfterBookmarks {
                setPinned(shelf, true)
                shelf.requests.pinAfterBookmarks = false
            }
            if shelf.requests.closeAfter == .bookmarks {
                shelf.close()
                // Closing may now be waiting for an action instead.
                if shelf.requests.closeAfter == .bookmarks { shelf.requests.closeAfter = nil }
            }
            if unsavedShelves.contains(shelf.id) { scheduleSave(of: shelf) }
            finishQuitIfReady()
        }
        shelf.onUnkept = { [weak self] in
            if let self, quitFlow.stopsForLostFiles { stopWaitingToQuit() }
        }
        shelf.onLateItems = { [weak self] closed, items in
            self?.deliverLate(items, to: closed)
        }
        shelf.onForgetUnavailable = { [weak self] shelf in
            self?.forgetUnavailableItems(of: shelf)
        }
        shelf.shouldClose = { [weak self] shelf in
            self?.mayClose(shelf) ?? true
        }
        shelf.onPinChange = { [weak self] shelf, pin in
            self?.setPinned(shelf, pin)
        }
        shelf.onMoved = { [weak self] moved in
            let placement = moved.placement
            self?.preferences.lastShelfPlace = LastShelfPlace(origin: CGPoint(x: placement.x, y: placement.y))
        }
        shelf.otherDockedFrames = { [weak self] asking, edge in
            guard let self else { return [] }
            return shelves.compactMap { other in
                guard other !== asking, other.dockedEdge == edge else { return nil }
                let placement = other.placement
                return CGRect(
                    x: placement.x, y: placement.y, width: ShelfController.size.width,
                    height: ShelfController.size.height)
            }
        }
        shelf.onMoveToNewShelf = { [weak self] contents in
            guard let self else { return }
            present(makeShelf(contents: contents), at: nil)
        }
        shelves.append(shelf)
    }

    /// Items that arrived after their shelf closed (a file promise, a link preview) join the shelf as it is now:
    /// showing again, pinned and hidden, or in Recent.
    private func deliverLate(_ items: [ShelfItem], to closed: ShelfController) {
        let id = closed.id
        if let open = shelves.first(where: { $0.id == id }) {
            open.receive(items)
            return
        }
        guard !items.isEmpty else { return }
        guard archive != nil || pinned?.shelf(id: id) != nil else {
            saveLate(items, to: closed, prepared: [:])
            return
        }
        let delivery = UUID()
        lateItems[delivery] = Task {
            let made = await bookmarkMaker.bookmarks(for: items)
            // The shelf could have reopened, been unpinned or gone to Recent during the read.
            if let open = shelves.first(where: { $0.id == id }) {
                open.receive(items)
            } else {
                saveLate(items, to: closed, prepared: made)
            }
            lateItems[delivery] = nil
            finishQuitIfReady()
        }
    }

    private func saveLate(_ items: [ShelfItem], to closed: ShelfController, prepared: [UUID: ItemBookmark]) {
        let id = closed.id
        var unsaved = items
        if let pinned, pinned.shelf(id: id) != nil {
            do {
                unsaved = try pinned.add(items, toShelf: id, prepared: prepared)
            } catch {
                Log.shelf.error("Could not save pinned shelf: \(error.logCode, privacy: .public)")
            }
        } else if let archive {
            // Not pinned: it went to Recent, or closed empty and wasn't kept; either way its items keep it there.
            do {
                unsaved = try archive.add(items, toShelf: id, label: closed.label, prepared: prepared)
            } catch {
                Log.shelf.error("Could not update recent shelves: \(error.logCode, privacy: .public)")
            }
        }
        if !unsaved.isEmpty {
            Log.shelf.error(
                "\(unsaved.count, privacy: .public) item(s) arrived after their shelf closed and couldn't be kept")
        }
    }

    private func forgetUnavailableItems(of shelf: ShelfController) {
        guard let pinned else { return }
        do {
            try pinned.forgetUnavailableItems(id: shelf.id)
            shelf.unavailableItemCount = 0
        } catch {
            Log.shelf.error("Could not save pinned shelf: \(error.logCode, privacy: .public)")
            NSSound.beep()
        }
    }

    private func setPinned(_ shelf: ShelfController, _ pin: Bool) {
        guard let pinned else { return }
        if pin {
            if shelf.needsBookmarksForSave() {
                shelf.requests.pinAfterBookmarks = true
                return
            }
            shelf.isPinned = true
            // Pinned only once saved: a shelf the user believes kept must survive a relaunch.
            shelf.isPinned = save(shelf) != nil
            if !shelf.isPinned {
                NSSound.beep()
            }
        } else {
            do {
                try pinned.remove(id: shelf.id)
                shelf.isPinned = false
            } catch {
                Log.shelf.error("Could not unpin shelf: \(error.logCode, privacy: .public)")
                NSSound.beep()
            }
        }
        Log.shelf.notice("Shelf \(shelf.isPinned ? "pinned" : "unpinned", privacy: .public)")
    }

    private func scheduleSave(of shelf: ShelfController) {
        unsavedShelves.insert(shelf.id)
        guard saveTask == nil else { return }
        saveTask = Task { [weak self] in
            self?.saveChangedShelves()
        }
    }

    private func saveChangedShelves() {
        saveTask = nil
        let changed = unsavedShelves
        unsavedShelves = []
        for shelf in shelves where changed.contains(shelf.id) {
            // Save once the current drop has bookmarks, not a partial shelf, unless that takes long.
            if shelf.isPreparingSave {
                unsavedShelves.insert(shelf.id)
                savePartlyWhilePreparing()
                continue
            }
            save(shelf)
        }
    }

    /// A slow drive can take minutes over one file. What else changed on a pinned shelf is saved meanwhile.
    private func savePartlyWhilePreparing() {
        guard partialSaves == nil else { return }
        partialSaves = Task { [weak self] in
            while true {
                try? await Task.sleep(for: .seconds(5))
                guard let self else { return }
                let waiting = shelves.filter { $0.isPreparingSave && self.unsavedShelves.contains($0.id) }
                if waiting.isEmpty {
                    partialSaves = nil
                    return
                }
                for shelf in waiting { save(shelf, isPartial: true) }
            }
        }
    }

    /// An open pin may have unsaved items. A hidden pin must be complete.
    /// - Parameters:
    ///   - items: What to save, when the user lets go of the rest.
    ///   - isPartial: Items are still being prepared: those left out aren't missing.
    @discardableResult
    private func save(
        _ shelf: ShelfController, items: [ShelfItem]? = nil, isOpen: Bool = true, isPartial: Bool = false
    ) -> PinnedShelfStore.Saved? {
        guard let pinned, shelf.isPinned else { return nil }
        do {
            let saved = try pinned.save(
                id: shelf.id, label: shelf.label, items: items ?? shelf.items, placement: shelf.placement,
                isOpen: isOpen, known: shelf.bookmarksMadeAhead, preparedOnly: true)
            shelf.unavailableItemCount = pinned.unavailableCount(id: shelf.id)
            if !saved.unsaved.isEmpty, !isPartial { shelf.reportMissingBookmark() }
            return saved
        } catch {
            Log.shelf.error("Could not save pinned shelf: \(error.logCode, privacy: .public)")
            if let missing = error as? ItemBookmark.NotPrepared {
                shelf.reportMissingBookmark()
                offerToClose(shelf, without: missing.items)
            }
            return nil
        }
    }

    /// Ordinary close never discards an unsaved item without asking.
    private func mayClose(_ shelf: ShelfController) -> Bool {
        if isKept(shelf), shelf.needsBookmarksForSave() {
            shelf.requests.closeAfter = .bookmarks
            return false
        }
        return saveClosing(shelf)
    }

    /// - Parameter ids: Items the user lets go of, unless they can be saved by now.
    private func saveClosing(_ shelf: ShelfController, lettingGoOf ids: Set<UUID> = []) -> Bool {
        let items = CloseQuestion.kept(of: shelf.items, lettingGoOf: ids, known: shelf.bookmarksMadeAhead)
        if shelf.isPinned {
            guard save(shelf, items: items, isOpen: false) != nil else {
                NSSound.beep()
                return false
            }
            // A refused hide still needs the open pin's pending autosave.
            unsavedShelves.remove(shelf.id)
            return true
        }
        guard !items.isEmpty, let archive else { return true }
        do {
            try archive.archive(
                id: shelf.id, items: items, label: shelf.label, known: shelf.bookmarksMadeAhead,
                preparedOnly: true)
            return true
        } catch {
            Log.shelf.error("Could not remember closing shelf: \(error.logCode, privacy: .public)")
            NSSound.beep()
            if let missing = error as? ItemBookmark.NotPrepared {
                shelf.reportMissingBookmark()
                offerToClose(shelf, without: missing.items)
            }
            return false
        }
    }

    /// A file that is gone for good must not keep its shelf open for good.
    private func offerToClose(_ shelf: ShelfController, without items: Set<UUID>) {
        shelf.requests.closeAfter = .answer(without: items)
        if !isAskingToClose { askAboutIncompleteClosesSoon() }
    }

    /// In a moment, so that Close All asks once: each shelf first tries its files again. From a timer, not a task, so
    /// that bookmarks still being made can arrive while the question is on screen.
    private func askAboutIncompleteClosesSoon() {
        isAskingToClose = true
        Timer.scheduledTimer(withTimeInterval: 0.2, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.askAboutIncompleteCloses() }
        }
    }

    private func askAboutIncompleteCloses() {
        // Not a shelf shown again since: that cancels its close.
        let closing = shelves.compactMap { shelf in shelf.requests.unsaved.map { (shelf: shelf, items: $0) } }
        let question = CloseQuestion(
            unsaved: closing.map { shelf, ids in shelf.items.filter { ids.contains($0.id) } },
            // Holdall's own storage is on the startup disk, never on a volume that may not answer.
            exists: { [storage] in storage.owns($0) && FileManager.default.fileExists(atPath: $0.path) })
        // Quitting asks its own question about the same items.
        let mayClose = !isQuitting && question.itemCount > 0 && decideClose(question)
        // Nor one shown while the question was on screen.
        for (shelf, items) in closing where shelf.requests.unsaved != nil {
            shelf.requests.closeAfter = nil
            if mayClose { shelf.closeAnyway { saveClosing(shelf, lettingGoOf: items) } }
        }
        // Others may have been refused while the question was on screen.
        isAskingToClose = false
        if shelves.contains(where: { $0.requests.unsaved != nil }) { askAboutIncompleteClosesSoon() }
    }

    private func shelfDidClose(_ shelf: ShelfController) {
        shelves.removeAll { $0 === shelf }
        scheduleStorageCleanup()
        finishQuitIfReady()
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
        // What every shelf holds, as of now; which files that makes is worked out off the main thread, since reading
        // a full archive's bookmarks takes long enough to feel.
        // Archives still being made, and items held for ⌘Z undo on open shelves, are protected from cleanup.
        let open = shelves.flatMap { $0.items.map(\.url) + $0.undoableURLs } + ActionRunner.archivesInProgress
        // `nil` for a list that failed to load: what it holds is unknown, and `cleanupReferences` then allows nothing.
        let recent = archive.map { (shelves: $0.shelves, policy: $0.bookmarkPolicy) }
        let kept = pinned.map { (shelves: $0.shelves, policy: $0.bookmarkPolicy) }
        let storage = self.storage
        let result = await Task.detached(priority: .utility) {
            Result {
                // An unknown list means nothing may be cleaned up (`cleanupReferences`): never an empty list standing in
                // for it, which would delete everything.
                guard
                    let referenced = ItemStorage.cleanupReferences(
                        open: open,
                        saved: [
                            recent.map { RecentShelfArchive.referencedFiles(of: $0.shelves, policy: $0.policy) },
                            kept.map { PinnedShelfStore.referencedFiles(of: $0.shelves, policy: $0.policy) },
                        ])
                else { return [URL]?.none }
                return try storage.removeUnreferencedItems(
                    keeping: referenced, unchangedFor: Self.cleanupGracePeriod)
            }
        }.value
        switch result {
        case .success(let removed?):
            Log.shelf.notice("Storage cleanup removed \(removed.count, privacy: .public) item(s)")
        case .success(nil):
            Log.shelf.notice("Storage cleanup skipped: recent or pinned shelves unavailable")
        case .failure(let error):
            Log.shelf.error(
                "Storage cleanup failed: \((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public)"
            )
        }
    }
}
