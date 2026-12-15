import AppKit
import ShelfCore

/// The folders Holdall watches (ADR 0020): what Settings shows and changes, and where their files go. Each folder's
/// files go to a pinned shelf of its own, named after it.
@MainActor
final class WatchedFolders: ObservableObject {
    struct Row: Identifiable, Equatable {
        let id: UUID
        var name: String
        var path: String?
        var state: FolderWatcher.State
        var rules: WatchRules
    }

    @Published private(set) var rows: [Row] = []
    /// What went wrong at the last change made in Settings, said there; cleared by the next one.
    @Published private(set) var problem: String?
    /// The folder whose rules Settings shows; one at a time keeps the pane short.
    @Published var expanded: UUID?
    /// `false` when the list couldn't be read: nothing is watched, and nothing is saved over it.
    var isAvailable: Bool { store != nil }

    private let store: WatchedFolderStore?
    private weak var coordinator: ShelfCoordinator?
    private var watchers: [UUID: FolderWatcher] = [:]
    /// Accesses of folders no longer watched, for the files of theirs still on shelves (`FolderWatcher.accesses`).
    private var formerAccesses: [SecurityScopedAccess] = []
    private var ruleSave: Task<Void, Never>?

    init(store: WatchedFolderStore?, coordinator: ShelfCoordinator?) {
        self.store = store
        self.coordinator = coordinator
    }

    /// Loads the store under Application Support. A file that can't be read is left alone, and nothing is watched.
    static func load() -> WatchedFolderStore? {
        do {
            let store = try WatchedFolderStore.applicationDefault()
            try store.load()
            return store
        } catch {
            Log.watch.error("Watched folders unavailable: \(error.logCode, privacy: .public)")
            return nil
        }
    }

    func start() {
        for folder in store?.folders ?? [] {
            startWatching(folder)
        }
        refreshRows()
    }

    private func startWatching(_ folder: WatchedFolder) {
        let watcher = FolderWatcher(
            id: folder.id, bookmark: folder.bookmark, rules: folder.rules, paused: folder.isPaused)
        watcher.onFiles = { [weak self] urls in self?.deliver(urls, from: folder.id) }
        watcher.mayHandOn = { [weak self] in self?.coordinator?.isQuitting != true }
        watcher.onStateChange = { [weak self] in self?.refreshRows() }
        watcher.onBookmarkRefreshed = { [weak self] bookmark in self?.change(folder.id) { $0.bookmark = bookmark } }
        watchers[folder.id] = watcher
        watcher.start()
    }

    private func refreshRows() {
        rows = (store?.folders ?? []).map { folder in
            let watcher = watchers[folder.id]
            return Row(
                id: folder.id, name: folder.name, path: watcher?.location?.path,
                // Rules typed but not saved yet are what the folder uses and what Settings is editing.
                state: watcher?.state ?? .missing, rules: pendingRules[folder.id] ?? folder.rules)
        }
    }

    // MARK: Files arriving

    private func deliver(_ urls: [URL], from id: UUID) {
        guard let folder = store?.folder(id: id), let coordinator else { return }
        let shelf = coordinator.addWatchedFiles(urls, toShelf: folder.shelfID, named: folder.name)
        if shelf != folder.shelfID {
            change(id) { $0.shelfID = shelf }
        }
        Log.watch.notice(
            "Watched folder \(id, privacy: .public) put \(urls.count, privacy: .public) file(s) on its shelf")
    }

    // MARK: Changes from Settings

    /// Asks for a folder to watch, taking every new file in it.
    func chooseFolder() {
        guard let url = choose(message: "Choose a folder. New files in it will appear on a shelf.", in: nil) else {
            return
        }
        add(url, named: url.lastPathComponent, rules: .everything)
    }

    /// Asks for the folder screenshots are saved in, the Desktop unless the user changed it, and takes the screenshots
    /// that arrive there.
    func watchScreenshots() {
        let desktop = Self.homeFolder.appendingPathComponent("Desktop")
        guard
            let url = choose(
                message: "Choose the folder your screenshots are saved in. Unless you changed it, that's the Desktop.",
                in: desktop)
        else { return }
        add(url, named: "Screenshots", rules: .screenshots)
    }

    /// Asks again for a folder that went missing, keeping its rules and shelf.
    func chooseAgain(_ id: UUID) {
        guard let folder = store?.folder(id: id), let watcher = watchers[id] else { return }
        guard let url = choose(message: "Choose “\(folder.name)” again.", in: watcher.location) else { return }
        problem = nil
        Task {
            guard let bookmark = await Self.bookmark(for: url) else {
                problem = "Holdall couldn't keep access to “\(url.lastPathComponent)”."
                return
            }
            change(id) { $0.bookmark = bookmark }
            watcher.replaceBookmark(bookmark)
        }
    }

    func remove(_ id: UUID) {
        guard let store else { return }
        do {
            try store.remove(id: id)
            problem = nil
        } catch {
            problem = "Holdall couldn't save the change."
            Log.watch.error("Couldn't remove a watched folder: \(error.logCode, privacy: .public)")
            return
        }
        if let watcher = watchers.removeValue(forKey: id) {
            watcher.stop()
            formerAccesses += watcher.accesses
        }
        refreshRows()
    }

    func setPaused(_ id: UUID, _ paused: Bool) {
        guard change(id, { $0.isPaused = paused }), let watcher = watchers[id] else { return }
        if paused { watcher.pause() } else { watcher.resume() }
    }

    /// Applies new rules at once; saves them a moment later, as they are typed.
    func setRules(_ id: UUID, _ rules: WatchRules) {
        watchers[id]?.rules = rules
        if let index = rows.firstIndex(where: { $0.id == id }) { rows[index].rules = rules }
        pendingRules[id] = rules
        ruleSave?.cancel()
        ruleSave = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            self?.saveRules()
        }
    }

    private var pendingRules: [UUID: WatchRules] = [:]

    /// Saves rules still waiting (`setRules`); at quit too.
    func saveRules() {
        let pending = pendingRules
        pendingRules = [:]
        for (id, rules) in pending {
            change(id) { $0.rules = rules }
        }
    }

    private func add(_ url: URL, named name: String, rules: WatchRules) {
        guard let store else { return }
        problem = nil
        let standardized = url.standardizedFileURL.path
        if let already = rows.first(where: {
            $0.path.map { URL(fileURLWithPath: $0).standardizedFileURL.path } == standardized
        }) {
            problem = "“\(url.lastPathComponent)” is watched already, as “\(already.name)”."
            return
        }
        guard store.folders.count < WatchedFolderStore.limit else {
            problem = "Holdall watches up to \(WatchedFolderStore.limit) folders."
            return
        }
        Task {
            guard let bookmark = await Self.bookmark(for: url) else {
                problem = "Holdall couldn't keep access to “\(url.lastPathComponent)”."
                return
            }
            let folder = WatchedFolder(bookmark: bookmark, name: name, rules: rules)
            do {
                try store.add(folder)
            } catch {
                problem = "Holdall couldn't save the change."
                Log.watch.error("Couldn't add a watched folder: \(error.logCode, privacy: .public)")
                return
            }
            startWatching(folder)
            refreshRows()
        }
    }

    /// Changes a watched folder and saves it. Returns whether it was saved.
    @discardableResult
    private func change(_ id: UUID, _ edit: (inout WatchedFolder) -> Void) -> Bool {
        guard let store, var folder = store.folder(id: id) else { return false }
        edit(&folder)
        do {
            try store.update(folder)
        } catch {
            problem = "Holdall couldn't save the change."
            Log.watch.error("Couldn't save a watched folder: \(error.logCode, privacy: .public)")
            return false
        }
        refreshRows()
        return true
    }

    // MARK: Choosing

    /// An open panel is the user's consent: the folder chosen is the folder Holdall may read (ADR 0002).
    private func choose(message: String, in directory: URL?) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "Watch"
        panel.message = message
        panel.directoryURL = directory
        NSApp.activate()
        return panel.runModal() == .OK ? panel.url : nil
    }

    private static func bookmark(for url: URL) async -> Data? {
        try? await BlockingIO.fileSystem.run(until: .now + .seconds(20)) {
            BookmarkPolicy.securityScoped.bookmark(for: url)
        }
    }

    /// The user's home folder; in the sandbox `NSHomeDirectory()` is the app's container.
    private static var homeFolder: URL {
        guard let entry = getpwuid(getuid()), let directory = entry.pointee.pw_dir else {
            return URL(fileURLWithPath: NSHomeDirectory())
        }
        return URL(fileURLWithPath: String(cString: directory), isDirectory: true)
    }

    #if DEBUG
        /// Watches `url` without asking, for the QA hook: a folder in Holdall's own container needs no consent.
        func debugWatch(_ url: URL, named name: String, rules: WatchRules) async -> UUID? {
            guard let store, let bookmark = await Self.bookmark(for: url) else { return nil }
            let folder = WatchedFolder(bookmark: bookmark, name: name, rules: rules)
            guard (try? store.add(folder)) != nil else { return nil }
            startWatching(folder)
            refreshRows()
            return folder.id
        }

        func debugShelfID(of id: UUID) -> UUID? { store?.folder(id: id)?.shelfID }
        func debugState(of id: UUID) -> FolderWatcher.State? { watchers[id]?.state }
        func debugSetRows(_ sample: [Row]?) {
            if let sample { rows = sample } else { refreshRows() }
        }
    #endif
}
