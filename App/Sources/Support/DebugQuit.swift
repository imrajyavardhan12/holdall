#if DEBUG
    import AppKit
    import ShelfCore

    /// QA hook, Debug builds only: quits with files still being read, saves that fail and every answer to the alert, one
    /// after another in the combinations that could lose a file (ADR 0024), and logs `Quit check ok` or `UNEXPECTED`
    /// lines. Each runs the real quit path on scratch stores of its own, with scripted answers, and never ends the app.
    ///
    ///     open HoldallDebug.app --args -HoldallDebugQuit YES
    enum DebugQuit {
        static let argumentKey = "HoldallDebugQuit"

        @MainActor
        static func performIfRequested() {
            guard UserDefaults.standard.bool(forKey: argumentKey), let screen = NSScreen.main else { return }
            let center = CGPoint(x: screen.visibleFrame.midX, y: screen.visibleFrame.midY)
            Task { @MainActor in
                let scenarios: [(String, @MainActor (Scene) async throws -> String?)] = [
                    ("a late file survives a cancelled quit", lateFileThenCancel),
                    ("a late file is asked about after a write failure", lateFileDuringWriteFailure),
                    ("a pin asked for is kept, with Recent", { try await requestedPin($0) }),
                    ("a pin asked for is kept, without Recent", { try await requestedPin($0) }),
                    ("a cancelled quit completes a pinned shelf", pinThenCancel),
                    ("a pinned shelf's file that came back is saved", pinReadyBeforeCancel),
                    ("Quit Anyway doesn't wait for a drop", quitDuringDrop),
                    ("Quit Anyway keeps what got ready meanwhile", readyDuringAlert),
                    ("Retry waits for the drive", retryThenAnswer),
                    ("a shortcut reaches a hidden pin before quitting", { try await hiddenPin($0) }),
                    ("a shortcut survives losing its pin", { try await hiddenPin($0, remove: true) }),
                    ("a shortcut survives losing its pin without Recent", { try await hiddenPin($0, remove: true) }),
                    ("quit before the preview saves the link", { try await pendingLink($0, closing: false) }),
                    ("close then quit before the preview saves the link", { try await pendingLink($0, closing: true) }),
                    ("quit waits for a moved file and its new bookmark", duringMove),
                    ("show supersedes a hide waiting for a bookmark", showDuringHide),
                    (unkept, unkeptShelf),
                    ("a shared file that can't be kept stops a close and a quit", unkeptCopy),
                    ("quitting asks before it loses shelves Recent has no room for", tooManyShelves),
                    ("closing asks before it lets go of a file", { try await unreachableFile($0, pinned: false) }),
                    ("hiding a pin asks before it lets go of a file", { try await unreachableFile($0, pinned: true) }),
                ]
                for (name, run) in scenarios {
                    var problem: String?
                    do {
                        let scene = try Scene(at: center, hasRecent: !name.contains("without Recent") && name != unkept)
                        problem = try await run(scene)
                        scene.end()
                    } catch {
                        problem = "fixture: \(error.logCode)"
                    }
                    Log.app.notice(
                        "Quit check \(problem == nil ? "ok" : "UNEXPECTED", privacy: .public) \(name, privacy: .public)\(problem.map { ": " + $0 } ?? "", privacy: .public)"
                    )
                }
                Log.app.notice("Quit check done")
            }
        }

        private static let unkept = "a shelf nothing keeps isn't waited for or asked about"

        /// Files, stores and a coordinator of one scenario's own.
        @MainActor
        private final class Scene {
            struct Outcome: Equatable {
                var allowed: Bool?
                var asked: [ShelfCoordinator.QuitProblem]
            }

            let coordinator: ShelfCoordinator
            let recent: RecentShelfArchive?
            let pins: PinnedShelfStore
            let storage: ItemStorage
            /// How long the app went on after the last answer.
            private(set) var lastWait: Duration = .zero
            private let root: URL
            private let recentFolder: URL
            private let center: CGPoint
            let drive: URL

            init(at center: CGPoint, hasRecent: Bool) throws {
                self.center = center
                let fm = FileManager.default
                root = fm.temporaryDirectory.appendingPathComponent("QuitCheck-\(UUID().uuidString)")
                recentFolder = root.appendingPathComponent("Recent")
                drive = root.appendingPathComponent("Drive")
                for folder in [recentFolder, drive] {
                    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                }
                storage = ItemStorage(rootDirectory: root.appendingPathComponent("Items"))
                let url = recentFolder.appendingPathComponent("recent.json")
                recent = hasRecent ? RecentShelfArchive(fileURL: url, policy: .securityScoped) : nil
                pins = PinnedShelfStore(fileURL: root.appendingPathComponent("pins.json"), policy: .securityScoped)
                coordinator = ShelfCoordinator(
                    storage: storage, archive: recent, pinned: pins, preferences: Preferences())
                coordinator.quitPatience = .milliseconds(500)
            }

            func end() {
                DebugHangingVolume.forget()
                try? setRecentWritable(true)
                for shelf in coordinator.debugOpenShelves { shelf.finishClose() }
                try? FileManager.default.removeItem(at: root)
            }

            func file(_ name: String, onDrive: Bool = false) throws -> URL {
                let url = (onDrive ? drive : root).appendingPathComponent(name)
                try Data(name.utf8).write(to: url)
                return url
            }

            func shelf(_ files: [URL] = []) -> ShelfController {
                files.isEmpty
                    ? coordinator.openShelf(at: center) : coordinator.openShelf(holding: .files(files), at: center)
            }

            func settle(_ isDone: () -> Bool) async {
                for _ in 0..<250 where !isDone() { try? await Task.sleep(for: .milliseconds(20)) }
            }

            func setRecentWritable(_ isWritable: Bool) throws {
                try FileManager.default.setAttributes(
                    [.posixPermissions: isWritable ? 0o700 : 0o500], ofItemAtPath: recentFolder.path)
            }

            /// Answers each question with the next choice, doing what comes with it first.
            func quit(_ answers: [(ShelfCoordinator.QuitChoice, () -> Void)]) async -> Outcome {
                var answers = answers.makeIterator()
                var outcome = Outcome(allowed: nil, asked: [])
                var answered = ContinuousClock.now
                coordinator.decideQuit = { problem in
                    outcome.asked.append(problem)
                    guard let (choice, action) = answers.next() else { return .cancel }
                    action()
                    answered = .now
                    return choice
                }
                var allowed: Bool?
                let reply = coordinator.requestQuit { allowed = $0 }
                if reply != .terminateLater { allowed = reply == .terminateNow }
                await settle { allowed != nil }
                lastWait = ContinuousClock.now - answered
                outcome.allowed = allowed
                return outcome
            }
        }

        /// A closed shelf in Recent holding one file, for a late one to join.
        @MainActor
        private static func closedShelf(_ scene: Scene) async throws -> ShelfController {
            let shelf = scene.shelf([try scene.file("first.txt")])
            await scene.settle { !shelf.isPreparingSave }
            shelf.close()
            await scene.settle { shelf.isClosed }
            return shelf
        }

        @MainActor
        private static func lateFileThenCancel(_ scene: Scene) async throws -> String? {
            let closed = try await closedShelf(scene)
            let open = scene.shelf([try scene.file("open.txt")])
            await scene.settle { !open.isPreparingSave }
            let late = try scene.storage.writeText("late")
            DebugHangingVolume.hang(scene.storage.rootDirectory)
            closed.receive([ShelfItem(url: late, origin: .materialized)])
            try scene.setRecentWritable(false)
            let outcome = await scene.quit([(.quit, {}), (.cancel, {})])
            try scene.setRecentWritable(true)
            DebugHangingVolume.answer()
            let kept = { scene.recent?.shelves.first { $0.id == closed.id }?.items.count ?? 0 }
            await scene.settle { kept() == 2 }
            return expect(outcome, false, [.missingItems, .writeFailed]) ?? expect(kept(), 2)
        }

        @MainActor
        private static func lateFileDuringWriteFailure(_ scene: Scene) async throws -> String? {
            let closed = try await closedShelf(scene)
            let open = scene.shelf([try scene.file("open.txt")])
            await scene.settle { !open.isPreparingSave }
            let late = try scene.storage.writeText("late")
            DebugHangingVolume.hang(scene.storage.rootDirectory)
            try scene.setRecentWritable(false)
            let arrives = { closed.receive([ShelfItem(url: late, origin: .materialized)]) }
            let outcome = await scene.quit([(.quit, arrives), (.cancel, {})])
            try scene.setRecentWritable(true)
            DebugHangingVolume.answer()
            let kept = { scene.recent?.shelves.first { $0.id == closed.id }?.items.count ?? 0 }
            await scene.settle { kept() == 2 }
            return expect(outcome, false, [.writeFailed, .missingItems]) ?? expect(kept(), 2)
        }

        @MainActor
        private static func requestedPin(_ scene: Scene) async throws -> String? {
            let files = [try scene.file("good.txt"), try scene.file("hung.txt", onDrive: true)]
            DebugHangingVolume.hang(scene.drive)
            let shelf = scene.shelf(files)
            shelf.onPinChange?(shelf, true)
            let outcome = await scene.quit([(.quit, {})])
            try scene.pins.load()
            return expect(outcome, true, [.missingItems])
                ?? expect(scene.pins.shelf(id: shelf.id)?.items.count ?? 0, 1)
                ?? expect(scene.recent?.shelves.count ?? 0, 0)
        }

        @MainActor
        private static func pinThenCancel(_ scene: Scene) async throws -> String? {
            let pinned = scene.shelf()
            pinned.onPinChange?(pinned, true)
            let back = scene.drive.appendingPathComponent("back.txt")
            // Out of reach at first, so that only quitting starts to read it again.
            pinned.ingest(.files([try scene.file("good.txt"), back]))
            let open = scene.shelf([try scene.file("open.txt")])
            let saved = { scene.pins.shelf(id: pinned.id)?.items.count ?? 0 }
            await scene.settle { !pinned.isPreparingSave && !open.isPreparingSave && saved() == 1 }
            _ = try scene.file("back.txt", onDrive: true)
            DebugHangingVolume.hang(scene.drive)
            try scene.setRecentWritable(false)
            let outcome = await scene.quit([(.quit, {}), (.cancel, {})])
            try scene.setRecentWritable(true)
            DebugHangingVolume.answer()
            await scene.settle { saved() == 2 }
            try scene.pins.load()
            return expect(outcome, false, [.missingItems, .writeFailed]) ?? expect(saved(), 2)
        }

        /// The pinned shelf is ready before the question, which is about another file.
        @MainActor
        private static func pinReadyBeforeCancel(_ scene: Scene) async throws -> String? {
            let closed = try await closedShelf(scene)
            let pinned = scene.shelf()
            pinned.onPinChange?(pinned, true)
            let back = try scene.file("back.txt")
            try FileManager.default.removeItem(at: back)
            pinned.ingest(.files([try scene.file("good.txt"), back]))
            let saved = { scene.pins.shelf(id: pinned.id)?.items.count ?? 0 }
            await scene.settle { !pinned.isPreparingSave && saved() == 1 }
            _ = try scene.file("back.txt")
            let late = try scene.storage.writeText("late")
            DebugHangingVolume.hang(scene.storage.rootDirectory)
            closed.receive([ShelfItem(url: late, origin: .materialized)])
            let outcome = await scene.quit([(.cancel, {})])
            await scene.settle { saved() == 2 }
            try scene.pins.load()
            return expect(outcome, false, [.missingItems]) ?? expect(saved(), 2)
        }

        @MainActor
        private static func quitDuringDrop(_ scene: Scene) async throws -> String? {
            let link = scene.drive.appendingPathComponent("site.webloc")
            try PropertyListSerialization.data(
                fromPropertyList: ["URL": "https://example.com"], format: .xml, options: 0
            ).write(to: link)
            let ready = scene.shelf([try scene.file("good.txt")])
            await scene.settle { !ready.isPreparingSave }
            DebugHangingVolume.hang(scene.drive)
            _ = scene.shelf([link])
            // As long as it really waits, from the answer on.
            let outcome = await scene.quit([(.quit, { scene.coordinator.quitPatience = .seconds(20) })])
            if scene.lastWait > .seconds(2) { return "went on for \(scene.lastWait / .seconds(1)) s" }
            return expect(outcome, true, [.missingItems]) ?? expect(scene.recent?.shelves.count ?? 0, 1)
        }

        @MainActor
        private static func readyDuringAlert(_ scene: Scene) async throws -> String? {
            let files = [try scene.file("good.txt"), try scene.file("slow.txt", onDrive: true)]
            DebugHangingVolume.hang(scene.drive)
            let shelf = scene.shelf(files)
            let outcome = await scene.quit([
                (
                    .quit,
                    {
                        // As the alert does, this holds the main thread: nothing can be handed over.
                        DebugHangingVolume.answer()
                        Thread.sleep(forTimeInterval: 0.5)
                    }
                )
            ])
            return expect(outcome, true, [.missingItems])
                ?? expect(scene.recent?.shelves.first { $0.id == shelf.id }?.items.count ?? 0, 2)
        }

        @MainActor
        private static func retryThenAnswer(_ scene: Scene) async throws -> String? {
            let files = [try scene.file("good.txt"), try scene.file("slow.txt", onDrive: true)]
            DebugHangingVolume.hang(scene.drive)
            let shelf = scene.shelf(files)
            let outcome = await scene.quit([(.retry, {}), (.retry, { DebugHangingVolume.answer() })])
            return expect(outcome, true, [.missingItems, .missingItems])
                ?? expect(scene.recent?.shelves.first { $0.id == shelf.id }?.items.count ?? 0, 2)
        }

        /// No suspension between accepting a shortcut and asking to quit: nothing is on an open shelf yet.
        @MainActor
        private static func hiddenPin(_ scene: Scene, remove: Bool = false) async throws -> String? {
            let id = UUID()
            try scene.pins.save(id: id, label: ShelfLabel(), items: [], placement: nil, isOpen: false)
            let file = ShortcutFile(fileURL: nil, name: "text.txt") { Data("only copy".utf8) }
            let delivery = try await scene.coordinator.receive([file])
            guard let item = delivery.items.first, scene.coordinator.add(delivery, toPinned: id) else {
                return "couldn't send the shortcut"
            }
            // Losing the destination and a show timeout take the same recovery path.
            if remove { try scene.pins.remove(id: id) }
            scene.coordinator.quitPatience = .seconds(3)
            let outcome = await scene.quit([])
            if !remove {
                try scene.pins.load()
                return expect(outcome, true, [])
                    ?? (scene.pins.shelf(id: id)?.items.first?.id == item.id ? nil : "not saved to pin")
            }
            if let recent = scene.recent {
                try recent.load()
                return expect(outcome, true, [])
                    ?? (recent.shelves.first?.items.first?.id == item.id ? nil : "no fallback in Recent")
            }
            let open = scene.coordinator.debugOpenShelves.first
            return expect(outcome, false, []) ?? (open?.items.first?.id == item.id ? nil : "no fallback shelf")
        }

        @MainActor
        private static func pendingLink(_ scene: Scene, closing: Bool) async throws -> String? {
            let link = URL(string: "https://example.invalid/held")!
            scene.coordinator.fetchesLinkPreviews = true
            let shelf = scene.shelf()
            shelf.ingest(.webLinks([link]))
            if closing { shelf.close() }
            // Quit in the same turn, before the preview task has even started.
            let outcome = await scene.quit([])
            if let problem = expect(outcome, true, []) { return problem }
            guard let recent = scene.recent else { return "no Recent" }
            try recent.load()
            guard let saved = recent.shelves.first(where: { $0.id == shelf.id }) else { return "link lost" }
            let opened = RecentShelfArchive.resolve(saved, policy: recent.bookmarkPolicy, mounts: false)
            return opened.items.map(\.linkKey) == [LinkIdentity.key(for: link)] ? nil : "wrong link after quit"
        }

        @MainActor
        private static func duringMove(_ scene: Scene) async throws -> String? {
            let folders = SavedFolders(store: SavedFolderStore(fileURL: scene.drive.appending(path: "folders.json")))
            scene.coordinator.savedFolders = folders
            guard let id = await folders.debugSave(scene.drive, named: "Destination") else { return "no destination" }
            let shelf = scene.shelf()
            shelf.ingest(.text("moving"))
            await scene.settle { !shelf.isPreparingSave }
            guard let item = shelf.items.first else { return "no file" }
            let runner = shelf.debugActions
            let replace = runner.replaceItems
            var allowed: Bool?
            scene.coordinator.decideQuit = { _ in .cancel }
            // The worker has moved the file. Quit just before its result reaches the shelf.
            runner.replaceItems = { moved in
                let reply = scene.coordinator.requestQuit { allowed = $0 }
                if reply != .terminateLater { allowed = reply == .terminateNow }
                replace(moved)
            }
            runner.run(.move(to: .saved(id)), on: [.init(url: item.url, item: item)])
            await scene.settle { allowed != nil && !runner.isRunning }
            runner.replaceItems = replace
            let target = scene.drive.appending(path: item.url.lastPathComponent)
            guard FileManager.default.fileExists(atPath: target.path) else { return "file not moved" }
            guard allowed == true, let recent = scene.recent else { return "quit did not complete" }
            try recent.load()
            let saved = recent.shelves.first?.items.first
            return saved?.id == item.id && saved?.origin == .userFile && saved?.movedTo == nil
                ? nil : "saved the pre-move item"
        }

        @MainActor
        private static func showDuringHide(_ scene: Scene) async throws -> String? {
            let shelf = scene.shelf()
            shelf.onPinChange?(shelf, true)
            DebugHangingVolume.hang(scene.drive)
            shelf.ingest(.files([try scene.file("slow.txt", onDrive: true)]))
            shelf.close()
            guard !shelf.isClosed else { return "did not wait for the file" }
            scene.coordinator.showPinned(id: shelf.id)
            DebugHangingVolume.answer()
            await scene.settle { !shelf.isPreparingSave && scene.pins.shelf(id: shelf.id)?.items.count == 1 }
            try scene.pins.load()
            return !shelf.isClosed && scene.pins.shelf(id: shelf.id)?.isOpen == true
                ? nil : "closed after show"
        }

        /// Recent didn't load: its files' bookmarks are for nothing.
        @MainActor
        private static func unkeptShelf(_ scene: Scene) async throws -> String? {
            let file = try scene.file("hung.txt", onDrive: true)
            DebugHangingVolume.hang(scene.drive)
            let closing = scene.shelf([file])
            closing.close()
            if !closing.isClosed { return "closing waited" }
            let late = try scene.file("late.txt", onDrive: true)
            closing.receive([ShelfItem(url: late, origin: .userFile)])
            _ = scene.shelf([file])
            scene.coordinator.quitPatience = .seconds(20)
            let outcome = await scene.quit([])
            if scene.lastWait > .seconds(1) { return "quitting waited" }
            return expect(outcome, true, [])
        }

        /// The app it came from may have deleted its own copy: the shelf has to stay and say so.
        @MainActor
        private static func unkeptCopy(_ scene: Scene) async throws -> String? {
            let root = scene.storage.rootDirectory
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            func setWritable(_ isWritable: Bool) throws {
                try FileManager.default.setAttributes(
                    [.posixPermissions: isWritable ? 0o700 : 0o500], ofItemAtPath: root.path)
            }
            try setWritable(false)
            defer { try? setWritable(true) }
            let copy = DroppedContent.copies([SharedFile(name: "shared.txt", data: Data("shared".utf8))])
            let closing = scene.coordinator.openShelf(holding: copy, at: nil)
            closing.close()
            if closing.isClosed { return "closing didn't wait" }
            await scene.settle { !closing.isPreparingSave }
            if closing.isClosed { return "closed" }
            _ = scene.coordinator.openShelf(holding: copy, at: nil)
            let outcome = await scene.quit([])
            if let problem = expect(outcome, false, []) { return problem }

            // Told to quit without what is missing: a copy that fails after that changes nothing.
            let held = DispatchSemaphore(value: 0)
            let holding = Task { try? await BlockingIO.sharedCopies.runToEnd { _ in held.wait() } }
            try? await Task.sleep(for: .milliseconds(100))
            _ = scene.coordinator.openShelf(holding: copy, at: nil)
            let accepted = await scene.quit([(.quit, { held.signal() })])
            await holding.value
            return expect(accepted, true, [.missingItems])
        }

        /// One shelf more than Recent keeps, beside a pinned and an empty one, which take no room there.
        @MainActor
        private static func tooManyShelves(_ scene: Scene) async throws -> String? {
            let pinned = scene.shelf()
            pinned.onPinChange?(pinned, true)
            _ = scene.shelf()
            let file = try scene.file("a.txt")
            let capacity = RecentShelfArchive.defaultCapacity
            let open = (0..<capacity).map { _ in scene.shelf([file]) }
            let cancelled = scene.shelf([file])
            await scene.settle { !scene.coordinator.debugOpenShelves.contains(where: \.isPreparingSave) }
            let stayed = await scene.quit([(.cancel, {})])
            let kept = { scene.recent?.shelves.map(\.id) ?? [] }
            if let problem = expect(stayed, false, [.tooManyShelves(1)]) ?? expect(kept().count, 0) { return problem }
            cancelled.onPinChange?(cancelled, true)
            await scene.settle { cancelled.isPinned }
            let last = scene.shelf([file])
            let quit = await scene.quit([(.quit, {})])
            return expect(quit, true, [.tooManyShelves(1)])
                ?? (kept() == ([last] + open.dropFirst().reversed()).map(\.id) ? nil : "kept the wrong shelves")
        }

        /// A file that can never be saved is let go of only when the user says so, and takes nothing else with it.
        @MainActor
        private static func unreachableFile(_ scene: Scene, pinned: Bool) async throws -> String? {
            var asked: [[Int]] = []
            var answer = false
            var shownAgain: ShelfController?
            scene.coordinator.decideClose = { question in
                asked.append([question.itemCount, question.shelfCount])
                shownAgain?.bringToFront()
                return answer
            }
            let kept = try scene.file("kept.txt")
            let gone = try scene.file("gone.txt")
            try FileManager.default.removeItem(at: gone)
            let shelf = scene.shelf([kept])
            await scene.settle { !shelf.isPreparingSave }
            if pinned { shelf.onPinChange?(shelf, true) }
            shelf.ingest(.files([gone]))
            let alone = scene.shelf([gone])
            await scene.settle { !shelf.isPreparingSave && !alone.isPreparingSave }

            scene.coordinator.closeAll()
            await scene.settle { !asked.isEmpty }
            if shelf.isClosed || alone.isClosed || shelf.items.count != 2 { return "let go without being told to" }
            // Shown again before the question is on screen: it was about a close that is off.
            alone.close()
            await scene.settle { alone.requests.unsaved != nil }
            guard alone.requests.unsaved != nil, asked.count == 1 else { return "too late to show it again" }
            alone.bringToFront()
            try? await Task.sleep(for: .milliseconds(400))
            if asked.count != 1 { return "asked about a shelf shown again" }
            answer = true
            // And while the question is on screen.
            shownAgain = alone
            alone.close()
            await scene.settle { asked.count == 2 }
            try? await Task.sleep(for: .milliseconds(100))
            if alone.isClosed { return "closed a shelf shown again" }
            shownAgain = nil
            var expected = [[2, 2], [1, 1], [2, 2]]
            if !pinned {
                // Told to, but the rest can't be written: nothing may leave the shelf.
                try scene.setRecentWritable(false)
                scene.coordinator.closeAll()
                await scene.settle { alone.isClosed }
                if shelf.isClosed || shelf.items.count != 2 { return "let go though the rest wasn't saved" }
                try scene.setRecentWritable(true)
                expected.append([1, 1])
            }
            scene.coordinator.closeAll()
            await scene.settle { shelf.isClosed && alone.isClosed }
            guard shelf.isClosed, alone.isClosed else { return "still open" }
            guard asked == expected else { return "asked \(asked)" }
            try scene.pins.load()
            try scene.recent?.load()
            let saved = pinned ? scene.pins.shelf(id: shelf.id)?.items : scene.recent?.shelves.first?.items
            guard saved?.map(\.displayName) == ["kept.txt"] else { return "the other file wasn't kept" }
            return scene.recent?.shelves.count == (pinned ? 0 : 1) ? nil : "an empty shelf was kept"
        }

        private static func expect(
            _ outcome: Scene.Outcome, _ allowed: Bool, _ asked: [ShelfCoordinator.QuitProblem]
        ) -> String? {
            if outcome.allowed == allowed, outcome.asked == asked { return nil }
            let quit = outcome.allowed.map { $0 ? "quit" : "stayed" } ?? "never answered"
            return "\(quit) after asking about \(outcome.asked), expected \(asked)"
        }

        private static func expect(_ kept: Int, _ expected: Int) -> String? {
            kept == expected ? nil : "kept \(kept), expected \(expected)"
        }
    }
#endif
