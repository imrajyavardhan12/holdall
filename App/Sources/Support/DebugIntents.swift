#if DEBUG
    import AppIntents
    import AppKit
    import ShelfCore

    /// QA hook, Debug builds only: runs each Shortcuts action's `perform` in the app, and logs `Intent check ok` or
    /// `UNEXPECTED` lines (ADR 0018). Needs no team. Real runs go through Shortcuts, with a signed build:
    /// `Scripts/qa/shortcuts.py`.
    ///
    ///     open HoldallDebug.app --args -HoldallDebugIntents YES
    enum DebugIntents {
        static let argumentKey = "HoldallDebugIntents"
        private static let shelfName = "Intent Check"

        @MainActor
        static func performIfRequested(coordinator: ShelfCoordinator) {
            guard UserDefaults.standard.bool(forKey: argumentKey) else { return }

            Task { @MainActor in
                let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(
                    "IntentCheck-\(UUID().uuidString)", isDirectory: true)
                try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
                let file = scratch.appendingPathComponent("In place.txt")
                try? Data("A file in place".utf8).write(to: file)
                let folder = scratch.appendingPathComponent("In place folder", isDirectory: true)
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

                coordinator.closeAll()
                try? await Task.sleep(for: .seconds(0.5))
                let visible = NSScreen.main?.visibleFrame ?? .zero

                @MainActor func check(_ what: String, _ passed: Bool, _ detail: String = "") {
                    Log.app.notice(
                        "Intent check \(passed ? "ok" : "UNEXPECTED", privacy: .public) \(what, privacy: .public) \(detail, privacy: .public)"
                    )
                }
                @MainActor func newest() -> ShelfController? { coordinator.debugOpenShelves.last }
                @MainActor func opened() -> Int { coordinator.debugOpenShelves.count }
                @MainActor func message(of action: () async throws -> Void) async -> String? {
                    do {
                        try await action()
                        return nil
                    } catch {
                        return (error as? ShelfActionError).map { String(localized: $0.localizedStringResource) }
                            ?? "\(error)"
                    }
                }

                // New Shelf.
                _ = try? await NewShelfIntent().perform()
                check("New Shelf opens an empty shelf", opened() == 1 && newest()?.items.isEmpty == true)
                newest()?.close()

                // Add to Shelf: a new shelf.
                let add = AddToShelfIntent()
                add.items = [IntentFile(fileURL: file, filename: file.lastPathComponent)]
                add.shelf = nil
                _ = try? await add.perform()
                let inPlace = newest()
                check(
                    "a file in place goes on as itself",
                    inPlace?.items.map(\.url.path) == [file.path] && inPlace?.items.first?.origin == .userFile)
                inPlace?.close()

                add.items = [IntentFile(fileURL: folder, filename: folder.lastPathComponent)]
                _ = try? await add.perform()
                check(
                    "a folder in place goes on as itself",
                    newest()?.items.first?.origin == .userFile
                        && newest()?.items.first?.url.lastPathComponent == "In place folder")
                newest()?.close()

                add.items = [IntentFile(data: Data("Shopping list\nmilk".utf8), filename: "text.txt")]
                _ = try? await add.perform()
                check(
                    "text with no name is named after its first line",
                    newest()?.items.first?.url.lastPathComponent == "Shopping list.txt"
                        && newest()?.items.first?.origin == .materialized)
                newest()?.close()

                add.items = [IntentFile(data: Data([1, 2, 3]), filename: "Made.bin")]
                _ = try? await add.perform()
                check(
                    "a file with no path is stored",
                    newest()?.items.first?.url.lastPathComponent == "Made.bin"
                        && newest()?.items.first?.origin == .materialized)
                newest()?.close()

                // The previous closes wait for the files' bookmarks. Count new shelves only once those settle.
                for _ in 0..<100 where opened() != 0 {
                    try? await Task.sleep(for: .milliseconds(20))
                }
                check("shelves closed after their files were bookmarked", opened() == 0)
                add.items = []
                let before = opened()
                let nothing = await message { _ = try await add.perform() }
                check("adding nothing is refused", nothing != nil && opened() == before, nothing ?? "")

                // Add Links to Shelf.
                let addLinks = AddLinksToShelfIntent()
                let beforeLinks = opened()
                addLinks.links = [URL(fileURLWithPath: "/etc/hosts")]
                addLinks.shelf = nil
                let notWeb = await message { _ = try await addLinks.perform() }
                check("a link that isn't a web link is refused", notWeb != nil && opened() == beforeLinks, notWeb ?? "")
                addLinks.links = URL(string: "https://example.com").map { [$0] } ?? []
                _ = try? await addLinks.perform()
                try? await Task.sleep(for: .seconds(6))
                check(
                    "Add Links to Shelf puts a web link on a new shelf",
                    opened() == beforeLinks + 1 && newest()?.items.first?.url.pathExtension == "webloc")
                newest()?.close()
                try? await Task.sleep(for: .seconds(0.3))

                // A pinned shelf: found by name, hidden, showing and gone.
                let pinned = coordinator.openShelf(at: CGPoint(x: visible.midX, y: visible.midY))
                pinned.onPinChange?(pinned, true)
                pinned.label = ShelfLabel(name: shelfName, color: .green)
                try? await Task.sleep(for: .seconds(0.3))
                let query = PinnedShelfQuery()
                let found = (try? await query.entities(matching: "intent check")) ?? []
                check("a pinned shelf is found by name, ignoring case", found.map(\.id) == [pinned.id])
                let byID = (try? await query.entities(for: [pinned.id])) ?? []
                check("a pinned shelf is found by id", byID.first?.name == shelfName)
                let suggested = (try? await query.suggestedEntities()) ?? []
                check("pinned shelves are suggested", suggested.contains { $0.id == pinned.id })
                let entity = PinnedShelfEntity(id: pinned.id, name: shelfName)

                add.items = [IntentFile(fileURL: file, filename: file.lastPathComponent)]
                add.shelf = entity
                _ = try? await add.perform()
                check("Add reaches a showing pinned shelf", pinned.items.map(\.url.path) == [file.path])

                pinned.close()
                try? await Task.sleep(for: .seconds(0.3))
                add.items = [IntentFile(data: Data("While hidden".utf8), filename: "Hidden.txt")]
                _ = try? await add.perform()
                try? await Task.sleep(for: .seconds(1))
                let shown = coordinator.debugOpenShelves.first { $0.id == pinned.id }
                check(
                    "Add shows a hidden pinned shelf, and lands on it",
                    shown?.items.map(\.url.lastPathComponent) == ["In place.txt", "Hidden.txt"],
                    "items=\(shown?.items.count ?? -1)")

                shown?.close()
                try? await Task.sleep(for: .seconds(0.3))
                let show = ShowPinnedShelfIntent()
                show.shelf = entity
                _ = try? await show.perform()
                try? await Task.sleep(for: .seconds(1))
                let again = coordinator.debugOpenShelves.first { $0.id == pinned.id }
                check("Show Pinned Shelf shows it", again != nil)

                // Its file's access came through a bookmark made while the shelf held it.
                check(
                    "its file is readable through the bookmark",
                    again.map { $0.items.allSatisfy { FileManager.default.isReadableFile(atPath: $0.url.path) } }
                        ?? false)

                again?.onPinChange?(again!, false)
                again?.close()
                try? await Task.sleep(for: .seconds(0.3))
                let gone = await message { _ = try await show.perform() }
                check("a shelf no longer pinned is named in the refusal", gone?.contains(shelfName) == true, gone ?? "")
                add.shelf = entity
                let goneAdd = await message { _ = try await add.perform() }
                check("adding to it is refused too", goneAdd?.contains(shelfName) == true)

                // Reopen and Close All.
                add.shelf = nil
                add.items = [IntentFile(fileURL: file, filename: file.lastPathComponent)]
                _ = try? await add.perform()
                newest()?.close()
                try? await Task.sleep(for: .seconds(0.5))
                let reopen = await message { _ = try await ReopenLastShelfIntent().perform() }
                try? await Task.sleep(for: .seconds(1))
                check(
                    "Reopen Last Shelf reopens it, its file still within reach",
                    reopen == nil && newest()?.items.first?.url.path == file.path)

                _ = try? await NewShelfIntent().perform()
                let beforeClose = opened()
                _ = try? await CloseAllShelvesIntent().perform()
                try? await Task.sleep(for: .seconds(0.5))
                check("Close All Shelves closes them", beforeClose >= 2 && opened() == 0, "was \(beforeClose)")

                try? FileManager.default.removeItem(at: scratch)
                Log.app.notice("Intent check done")
            }
        }
    }
#endif
