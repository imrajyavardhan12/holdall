#if DEBUG
    import AppKit
    import ShelfCore

    /// QA hook, Debug builds only: reopens recent shelves the way ⌃⌥⌘R and the Recent Shelves menu do (the installed
    /// copy holds the real shortcut), and logs `Restore check` lines. Covers two presses in a row, which reopen two
    /// shelves, a shelf whose file is gone, and saves of the recent shelves that fail.
    ///
    ///     open HoldallDebug.app --args -HoldallDebugRestore YES
    enum DebugRestore {
        static let argumentKey = "HoldallDebugRestore"

        @MainActor
        static func performIfRequested(coordinator: ShelfCoordinator) {
            guard UserDefaults.standard.bool(forKey: argumentKey), let screen = NSScreen.main else { return }
            let visible = screen.visibleFrame
            let center = CGPoint(x: visible.midX, y: visible.midY)

            Task { @MainActor in
                @MainActor func shelf(holding text: String) async -> ShelfController {
                    let shelf = coordinator.openShelf(at: center)
                    shelf.ingest(.text(text))
                    try? await Task.sleep(for: .seconds(0.3))
                    return shelf
                }
                @MainActor func check(_ step: String, _ passed: Bool, _ detail: String) {
                    Log.app.notice(
                        "Restore check \(passed ? "ok" : "UNEXPECTED", privacy: .public) \(step, privacy: .public): \(detail, privacy: .public)"
                    )
                }

                // Two presses in a row reopen the two most recent shelves, not one twice.
                let first = await shelf(holding: "Restore check: first")
                let second = await shelf(holding: "Restore check: second")
                first.close()
                second.close()
                try? await Task.sleep(for: .seconds(0.5))
                let started = (coordinator.restoreMostRecent(), coordinator.restoreMostRecent())
                try? await Task.sleep(for: .seconds(1))
                let open = Set(coordinator.debugOpenShelves.map(\.id))
                let recent = Set(coordinator.recentShelves.map(\.id))
                check(
                    "two presses",
                    started == (true, true) && open.isSuperset(of: [first.id, second.id])
                        && recent.isDisjoint(with: [first.id, second.id]),
                    "started=\(started) both open=\(open.isSuperset(of: [first.id, second.id])) left Recent=\(recent.isDisjoint(with: [first.id, second.id]))"
                )

                // From the menu, by id; asking twice while it is on its way opens it once.
                let third = await shelf(holding: "Restore check: third")
                third.close()
                try? await Task.sleep(for: .seconds(0.5))
                let asked = (coordinator.restoreRecent(id: third.id), coordinator.restoreRecent(id: third.id))
                try? await Task.sleep(for: .seconds(1))
                let copies = coordinator.debugOpenShelves.filter { $0.id == third.id }.count
                check(
                    "menu, asked twice", asked == (true, true) && copies == 1, "started=\(asked) open copies=\(copies)")

                // A shelf whose only file is gone: nothing to reopen, so it beeps, and it leaves Recent as before.
                let file = FileManager.default.temporaryDirectory.appendingPathComponent("Restore check.txt")
                try? Data("Restore check\n".utf8).write(to: file)
                let gone = coordinator.openShelf(at: center)
                gone.ingest(.files([file]))
                try? await Task.sleep(for: .seconds(0.3))
                gone.close()
                try? FileManager.default.removeItem(at: file)
                try? await Task.sleep(for: .seconds(0.5))
                let goneStarted = coordinator.restoreRecent(id: gone.id)
                try? await Task.sleep(for: .seconds(1))
                let goneOpen = coordinator.debugOpenShelves.contains { $0.id == gone.id }
                let goneRecent = coordinator.recentShelves.contains { $0.id == gone.id }
                check(
                    "file gone", goneStarted && !goneOpen && !goneRecent,
                    "started=\(goneStarted) opened=\(goneOpen) still in Recent=\(goneRecent)")

                // A link and the user reopening one shelf at once: each resolves on its own, and it opens once.
                let raced = await shelf(holding: "Restore check: raced")
                raced.close()
                try? await Task.sleep(for: .seconds(0.5))
                coordinator.reopenMostRecentForLink()
                let raceStarted = coordinator.restoreRecent(id: raced.id)
                try? await Task.sleep(for: .seconds(1))
                let racedCopies = coordinator.debugOpenShelves.filter { $0.id == raced.id }.count
                let racedRecent = coordinator.recentShelves.contains { $0.id == raced.id }
                check(
                    "link and user at once", raceStarted && racedCopies == 1 && !racedRecent,
                    "user started=\(raceStarted) open copies=\(racedCopies) still in Recent=\(racedRecent)")

                // At most three of the user's reopens resolve at once; started in one turn, none has finished.
                var many: [ShelfController] = []
                for index in 1...4 {
                    many.append(await shelf(holding: "Restore check: many \(index)"))
                }
                many.forEach { $0.close() }
                try? await Task.sleep(for: .seconds(0.5))
                let manyStarted = many.map { coordinator.restoreRecent(id: $0.id) }
                try? await Task.sleep(for: .seconds(1))
                let manyOpen = many.filter { item in coordinator.debugOpenShelves.contains { $0.id == item.id } }.count
                check(
                    "four at once", manyStarted == [true, true, true, false] && manyOpen == 3,
                    "started=\(manyStarted) opened=\(manyOpen)")

                // Saves that fail: the folder holding the recent shelves made read-only for a moment.
                let support = try? FileManager.default.url(
                    for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
                @MainActor func whileReadOnly(_ body: () async -> Void) async {
                    guard let path = support?.path else { return }
                    try? FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: path)
                    await body()
                    try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path)
                }
                // Closing a shelf that can't go to Recent keeps it open (and beeps), rather than lose its items.
                let unsaved = await shelf(holding: "Restore check: unsaved")
                await whileReadOnly {
                    unsaved.close()
                    try? await Task.sleep(for: .seconds(0.3))
                }
                let keptOpen = coordinator.debugOpenShelves.contains { $0.id == unsaved.id }
                unsaved.close()
                try? await Task.sleep(for: .seconds(0.3))
                let savedOnRetry = coordinator.recentShelves.first?.id == unsaved.id
                check(
                    "close when Recent can't be saved", keptOpen && savedOnRetry,
                    "kept open=\(keptOpen) in Recent once saving works=\(savedOnRetry)")
                // Reopening a shelf that can't leave Recent doesn't open it (and beeps): open and still listed, it
                // could be opened twice.
                await whileReadOnly {
                    _ = coordinator.restoreRecent(id: unsaved.id)
                    try? await Task.sleep(for: .seconds(1))
                }
                let openedTwice = coordinator.debugOpenShelves.contains { $0.id == unsaved.id }
                let stillListed = coordinator.recentShelves.contains { $0.id == unsaved.id }
                check(
                    "reopen when Recent can't be saved", !openedTwice && stillListed,
                    "opened=\(openedTwice) still in Recent=\(stillListed)")

                check(
                    "nothing left", coordinator.restoreRecent(id: UUID()) == false, "an unknown shelf isn't started")
                let opened = Set([first.id, second.id, third.id, raced.id] + many.map(\.id))
                for shelf in coordinator.debugOpenShelves where opened.contains(shelf.id) {
                    shelf.close()
                }
                Log.app.notice("Restore check done")
            }
        }
    }
#endif
