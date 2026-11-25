import AppKit
import ShelfCore

/// Folders the user copied or moved items to, offered by name after the first time (ADR 0021).
///
/// An open panel is the consent: the folder chosen is one Holdall may write to. Each is kept as a security-scoped
/// bookmark, and access to it, once started, is held while Holdall runs: items moved there stay on their shelf and
/// are bookmarked through it.
@MainActor
final class SavedFolders: ObservableObject {
    struct Row: Identifiable, Equatable {
        let id: UUID
        let name: String
        let path: String
    }

    /// Most recently used first.
    @Published private(set) var rows: [Row] = []
    @Published private(set) var problem: String?

    /// `nil` when the list couldn't be read: folders chosen then work but aren't remembered.
    private let store: SavedFolderStore?
    /// Access started to each folder used, kept while Holdall runs.
    private var accesses: [UUID: SecurityScopedAccess] = [:]
    /// Access to folders chosen while the list was unavailable, or forgotten while items may still sit there.
    private var otherAccesses: [SecurityScopedAccess] = []

    init(store: SavedFolderStore?) {
        self.store = store
        refreshRows()
    }

    static func load() -> SavedFolderStore? {
        do {
            let store = try SavedFolderStore.applicationDefault()
            try store.load()
            return store
        } catch {
            // Never overwrite a file we failed to read; folders chosen meanwhile aren't remembered.
            Log.actions.error("Saved folders unavailable: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    var isAvailable: Bool { store != nil }

    var ids: [UUID] { rows.map(\.id) }

    func name(of id: UUID) -> String? {
        rows.first { $0.id == id }?.name
    }

    /// A folder the user can write to, from an open panel, remembered for next time. Access to it is started.
    func choose(prompt: String) async -> (id: UUID?, url: URL, name: String)? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = prompt
        panel.message = "Choose a folder. Holdall will offer it by name next time."
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        let access = SecurityScopedAccess(url: url)
        // Its name and bookmark ask the disk, which may be a network volume.
        let looked = try? await BlockingIO.fileSystem.run(until: .now + .seconds(20)) {
            (FileManager.default.displayName(atPath: url.path), BookmarkPolicy.securityScoped.bookmark(for: url))
        }
        let name = looked?.0 ?? url.lastPathComponent
        guard let store else {
            otherAccesses.append(access)
            return (nil, url, name)
        }
        guard let bookmark = looked?.1 else {
            otherAccesses.append(access)
            problem = "Holdall couldn't remember that folder, so it will ask again next time."
            return (nil, url, name)
        }
        do {
            let saved = try store.remember(bookmark: bookmark, name: name, path: url.path, at: .now)
            accesses[saved.id] = access
            problem = nil
            refreshRows()
            Log.actions.notice("Saved a folder (\(saved.id, privacy: .public))")
            return (saved.id, url, name)
        } catch {
            otherAccesses.append(access)
            problem = "Holdall couldn't save its list of folders."
            Log.actions.error("Saving a folder failed: \((error as NSError).code, privacy: .public)")
            return (nil, url, name)
        }
    }

    /// The saved folder `id`, with access started, or `nil` when it can't be reached (gone, or on a drive that isn't
    /// connected). Resolving its bookmark can wait on a drive, so it happens off the main thread.
    func open(_ id: UUID) async -> URL? {
        guard let folder = store?.folder(id: id) else { return nil }
        // Access held already: whether the folder is still there asks the disk, which may not answer.
        if let access = accesses[id] {
            let url = access.url
            let there = try? await BlockingIO.fileSystem.run(until: .now + .seconds(20)) {
                FileManager.default.fileExists(atPath: url.path)
            }
            if there == true {
                markUsed(id, bookmark: nil)
                return url
            }
        }
        let bookmark = folder.bookmark
        let opened = try? await BlockingIO.fileSystem.run(until: .now + .seconds(20)) {
            () -> (SecurityScopedAccess, Data?)? in
            let policy = BookmarkPolicy.securityScoped
            var stale = false
            guard
                let url = try? URL(
                    resolvingBookmarkData: bookmark, options: policy.resolutionOptions, relativeTo: nil,
                    bookmarkDataIsStale: &stale),
                url.pathComponents.allSatisfy({ $0 != ".Trash" && $0 != ".Trashes" })
            else { return nil }
            let access = SecurityScopedAccess(url: url)
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            return (access, stale ? policy.bookmark(for: url) : nil)
        }
        guard let opened else {
            Log.actions.notice("Saved folder \(id, privacy: .public) can't be reached")
            return nil
        }
        let (access, fresh) = opened
        if let old = accesses[id] { otherAccesses.append(old) }
        accesses[id] = access
        markUsed(id, bookmark: fresh)
        return access.url
    }

    /// Forgets a folder. Access to it is kept while Holdall runs: items moved there may still be on a shelf.
    func remove(_ id: UUID) {
        guard let store else { return }
        do {
            try store.remove(id: id)
            if let access = accesses.removeValue(forKey: id) { otherAccesses.append(access) }
            refreshRows()
        } catch {
            problem = "Holdall couldn't save its list of folders."
            Log.actions.error("Forgetting a folder failed: \((error as NSError).code, privacy: .public)")
        }
    }

    private func markUsed(_ id: UUID, bookmark: Data?) {
        do {
            try store?.used(id: id, at: .now, bookmark: bookmark)
        } catch {
            Log.actions.error("Saving a folder's use failed: \((error as NSError).code, privacy: .public)")
        }
        refreshRows()
    }

    private func refreshRows() {
        let rows = (store?.folders ?? []).map { Row(id: $0.id, name: $0.name, path: $0.path) }
        if rows != self.rows { self.rows = rows }
    }

    #if DEBUG
        /// Shows `rows` in place of the saved ones, for Settings snapshots; `nil` puts them back.
        func debugSetRows(_ rows: [Row]?) {
            if let rows { self.rows = rows } else { refreshRows() }
        }

        /// Saves `url` without asking, for the QA hook: a folder in Holdall's own container needs no consent.
        func debugSave(_ url: URL, named name: String) async -> UUID? {
            guard let store,
                let bookmark = try? await BlockingIO.fileSystem.run({ BookmarkPolicy.securityScoped.bookmark(for: url) }
                ),
                let saved = try? store.remember(bookmark: bookmark, name: name, path: url.path, at: .now)
            else { return nil }
            refreshRows()
            return saved.id
        }
    #endif
}
