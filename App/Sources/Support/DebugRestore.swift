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
                let check = DebugCheck(name: "Restore")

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

                // A shelf whose only file is gone: nothing to reopen, so it beeps, and stays in Recent.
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
                    "file gone", goneStarted && !goneOpen && goneRecent,
                    "started=\(goneStarted) opened=\(goneOpen) still in Recent=\(goneRecent)")

                coordinator.removeRecent(id: gone.id)

                // One file of two gone: the rest opens, and says so for long enough to be seen.
                try? Data("Restore check\n".utf8).write(to: file)
                let partial = await shelf(holding: "Restore check: partial")
                partial.ingest(.files([file]))
                try? await Task.sleep(for: .seconds(0.3))
                partial.close()
                try? FileManager.default.removeItem(at: file)
                try? await Task.sleep(for: .seconds(0.5))
                let before = Set(coordinator.recentShelves.map(\.id))
                _ = coordinator.restoreRecent(id: partial.id)
                try? await Task.sleep(for: .seconds(5))
                let reopened = coordinator.debugOpenShelves.first { $0.id == partial.id }
                let caption = reopened?.debugShelfView?.debugCaption ?? "none"
                // What stays behind is a recent shelf of its own.
                let left = coordinator.recentShelves.filter { !before.contains($0.id) }
                check(
                    "one file of two gone",
                    reopened?.items.count == 1 && caption == "1 file unavailable" && left.count == 1,
                    "opened=\(reopened?.items.count ?? 0) says so after 5 s=\(caption == "1 file unavailable") left in Recent=\(left.count)"
                )
                reopened?.close()
                try? await Task.sleep(for: .seconds(0.5))
                for id in left.map(\.id) + [partial.id] { coordinator.removeRecent(id: id) }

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
                do {
                    try await checkQuit(at: center, check: check)
                    try await checkStuckShelves(at: center, check: check)
                } catch {
                    Log.app.error("Restore check UNEXPECTED: fixtures: \(error.logCode, privacy: .public)")
                }
                Log.app.notice("Restore check done")
            }
        }

        /// The real quit path with scripted choices and scratch stores, not the user's shelves or a modal alert.
        @MainActor
        private static func checkQuit(at center: CGPoint, check: DebugCheck) async throws {
            let fm = FileManager.default
            let root = fm.temporaryDirectory.appendingPathComponent("QuitCheck-\(UUID().uuidString)")
            let folder = root.appendingPathComponent("Recent")
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: root) }
            let recent = RecentShelfArchive(
                fileURL: folder.appendingPathComponent("recent.json"), policy: .securityScoped)
            let pins = PinnedShelfStore(fileURL: root.appendingPathComponent("pins.json"), policy: .securityScoped)
            let coordinator = ShelfCoordinator(
                storage: ItemStorage(rootDirectory: root.appendingPathComponent("Items")),
                archive: recent, pinned: pins, preferences: Preferences())

            let temporary = root.appendingPathComponent("temporary.txt")
            func quit(_ choices: [ShelfCoordinator.QuitChoice]) async -> (Bool?, [ShelfCoordinator.QuitProblem]) {
                var decisions = choices.makeIterator()
                var asked: [ShelfCoordinator.QuitProblem] = []
                coordinator.decideQuit = { problem in
                    asked.append(problem)
                    let choice = decisions.next() ?? .cancel
                    if choice == .retry { try? Data("back".utf8).write(to: temporary) }
                    return choice
                }
                var allowed: Bool?
                let reply = coordinator.requestQuit { allowed = $0 }
                if reply != .terminateLater { allowed = reply == .terminateNow }
                for _ in 0..<100 where allowed == nil {
                    try? await Task.sleep(for: .milliseconds(20))
                }
                return (allowed, asked)
            }

            let good = root.appendingPathComponent("good.txt")
            try Data("keep".utf8).write(to: good)
            try Data("temp".utf8).write(to: temporary)
            let healthy = coordinator.openShelf(holding: .files([good]), at: center)
            let mixed = coordinator.openShelf(holding: .files([good, temporary]), at: center)
            let pin = coordinator.openShelf(at: center)
            pin.onPinChange?(pin, true)
            pin.ingest(.files([good, temporary]))
            pin.label = ShelfLabel(name: "Updated")
            // The background bookmark task cannot start until we yield.
            try fm.removeItem(at: temporary)
            pin.close()
            for _ in 0..<50 where pins.shelf(id: pin.id)?.items.count != 1 {
                try? await Task.sleep(for: .milliseconds(20))
            }
            try pins.load()
            let saved = pins.shelf(id: pin.id)
            check(
                "a refused hide still saves healthy pinned items",
                saved?.isOpen == true && saved?.items.count == 1 && saved?.label.name == "Updated"
                    && pin.items.count == 2 && !pin.isClosed, "saved=\(saved?.items.count ?? 0)")
            let cancel = await quit([.cancel])
            try recent.load()
            check(
                "cancel quit preserves all open shelves",
                cancel == (false, [.missingItems])
                    && !healthy.isClosed && !mixed.isClosed && !pin.isClosed && recent.shelves.isEmpty,
                "open=\(coordinator.debugOpenShelves.count)")

            // An independent write failure still needs consent after accepting a missing item.
            try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
            let refused = await quit([.quit, .cancel])
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            check(
                "cancel on archive failure keeps windows",
                refused == (false, [.missingItems, .writeFailed])
                    && coordinator.debugOpenShelves.count == 3, "prompts=\(refused.1.count)")
            let accepted = await quit([.quit])
            try recent.load()
            check(
                "quit anyway saves every reachable item",
                accepted == (true, [.missingItems])
                    && !coordinator.hasOpenShelves && recent.shelves.map(\.items.count) == [1, 1],
                "shelves=\(recent.shelves.count)")

            let retry = coordinator.openShelf(holding: .files([temporary]), at: center)
            let recovered = await quit([.retry])
            try recent.load()
            check(
                "retry bookmarks a returning file",
                recovered == (true, [.missingItems]) && recent.shelves.first?.id == retry.id,
                "prompts=\(recovered.1.count)")

            // Link identification defers the entire drop, including ordinary files alongside a link.
            let link = root.appendingPathComponent("site.webloc")
            try PropertyListSerialization.data(
                fromPropertyList: ["URL": "https://example.com"], format: .xml, options: 0
            ).write(to: link)
            let open = coordinator.openShelf(holding: .files([good, link]), at: center)
            let closing = coordinator.openShelf(holding: .files([link, good]), at: center)
            closing.close()
            let immediate = await quit([])
            try recent.load()
            let counts = [open, closing].map { shelf in recent.shelves.first { $0.id == shelf.id }?.items.count ?? 0 }
            check(
                "quit waits for mixed file drops",
                immediate == (true, []) && counts == [2, 2], "saved=\(counts)")

            // A move succeeded, but the destination was unavailable during the first bookmark attempt.
            let source = root.appendingPathComponent("source.txt")
            let destination = root.appendingPathComponent("destination.txt")
            try Data("original".utf8).write(to: source)
            let moving = coordinator.openShelf(holding: .files([source]), at: center)
            for _ in 0..<100 where moving.isPreparingSave { try? await Task.sleep(for: .milliseconds(20)) }
            guard let item = moving.items.first else {
                return check("move fixture", false, "missing")
            }
            try fm.removeItem(at: source)
            moving.debugActions.replaceItems([(item.id, destination, .userFile)])
            for _ in 0..<100 where moving.isPreparingSave { try? await Task.sleep(for: .milliseconds(20)) }
            try Data("original".utf8).write(to: destination)
            let moved = await quit([])
            try recent.load()
            let savedMove = recent.shelves.first
            let result = try await BlockingIO.fileSystem.run {
                savedMove.map { RecentShelfArchive.resolve($0, policy: .securityScoped, mounts: false) }
            }
            check(
                "quit retries the destination after a move",
                moved == (true, [])
                    && result?.items.first?.url.lastPathComponent == destination.lastPathComponent,
                "recovered=\(result?.items.count ?? 0)")

            // Accepting a pin write failure doesn't authorize skipping unprepared items in Recent.
            let retained = coordinator.openShelf(at: center)
            retained.onPinChange?(retained, true)
            let unavailable = coordinator.openShelf(holding: .files([source]), at: center)
            try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: root.path)
            // A pin that didn't change has nothing to write, and so nothing to ask about.
            retained.ingest(.files([good]))
            let missingAfterWrite = await quit([.quit, .cancel])
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
            check(
                "warn about missing items even after a write failure",
                missingAfterWrite == (false, [.writeFailed, .missingItems]) && !unavailable.isClosed,
                "prompts=\(missingAfterWrite.1.count)")
            _ = await quit([.quit])
        }

        /// A shelf whose only file was moved out of reach stays in Recent, first. The shelves under it still reopen.
        @MainActor
        private static func checkStuckShelves(at center: CGPoint, check: DebugCheck) async throws {
            let fm = FileManager.default
            let root = fm.temporaryDirectory.appendingPathComponent("StuckCheck-\(UUID().uuidString)")
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: root) }
            let storage = ItemStorage(rootDirectory: root.appendingPathComponent("Items"))
            let recent = RecentShelfArchive(
                fileURL: root.appendingPathComponent("recent.json"), policy: .securityScoped)
            let coordinator = ShelfCoordinator(
                storage: storage, archive: recent, pinned: nil, preferences: Preferences())
            func settle(_ isDone: () -> Bool) async {
                for _ in 0..<100 where !isDone() { try? await Task.sleep(for: .milliseconds(20)) }
            }
            func close(_ name: String, movedAway: Bool = false) async throws -> UUID {
                let file = root.appendingPathComponent(name)
                try Data("x".utf8).write(to: file)
                let shelf = coordinator.openShelf(holding: .files([file]), at: center)
                await settle { !shelf.isPreparingSave }
                if movedAway, let item = shelf.items.first {
                    try fm.removeItem(at: file)
                    shelf.debugActions.replaceItems([(item.id, root.appendingPathComponent("away/" + name), .userFile)])
                    await settle { !shelf.isPreparingSave }
                }
                shelf.close()
                await settle { shelf.isClosed }
                return shelf.id
            }
            let byLink = try await close("by-link.txt")
            let byUser = try await close("by-user.txt")
            let stuck = try await close("stuck.txt", movedAway: true)
            func isOpen(_ id: UUID) -> Bool { coordinator.debugOpenShelves.contains { $0.id == id } }
            let started = coordinator.restoreMostRecent()
            await settle { isOpen(byUser) }
            check(
                "reopens the next shelf when the newest is out of reach",
                started && isOpen(byUser) && !isOpen(byLink) && recent.shelves.map(\.id) == [stuck, byLink],
                "in Recent=\(recent.shelves.count)")
            coordinator.reopenMostRecentForLink()
            await settle { isOpen(byLink) }
            check(
                "so does a link", isOpen(byLink) && recent.shelves.map(\.id) == [stuck],
                "in Recent=\(recent.shelves.count)")
            // Nothing else is left: it is tried, beeps and stays, rather than being tried for ever.
            _ = coordinator.restoreMostRecent()
            try? await Task.sleep(for: .milliseconds(300))
            check(
                "the shelf out of reach stays", recent.shelves.map(\.id) == [stuck], "in Recent=\(recent.shelves.count)"
            )
            coordinator.closeAll()

            // Recent didn't load, so nothing is kept there this session: trying again couldn't save the shelf.
            let forgetful = ShelfCoordinator(storage: storage, archive: nil, pinned: nil, preferences: Preferences())
            let file = root.appendingPathComponent("unsaved.txt")
            try Data("x".utf8).write(to: file)
            _ = forgetful.openShelf(holding: .files([file]), at: center)
            var asked = 0
            forgetful.decideQuit = { _ in
                asked += 1
                return .cancel
            }
            let reply = forgetful.requestQuit { _ in }
            check(
                "quits without asking when Recent didn't load", reply == .terminateNow && asked == 0, "asked=\(asked)")
            // Started over, it keeps shelves again, those already open included.
            let unreadable = root.appendingPathComponent("unreadable.json")
            try Data("{".utf8).write(to: unreadable)
            let fresh = RecentShelfArchive(fileURL: unreadable, policy: .securityScoped)
            let kept = forgetful.openShelf(holding: .files([file]), at: center)
            let startedOver = forgetful.startRecentOver(fresh)
            await settle { !kept.isPreparingSave }
            kept.close()
            await settle { kept.isClosed }
            check(
                "keeps shelves once Recent is started over",
                startedOver && forgetful.remembersShelves && fresh.shelves.map(\.id) == [kept.id],
                "in Recent=\(fresh.shelves.count)")
            forgetful.closeAll()
        }
    }
#endif
