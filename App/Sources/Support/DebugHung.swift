#if DEBUG
    import AppKit
    import ShelfCore
    import os

    /// QA hook, Debug builds only: one shelf holding files in a folder made to stop answering (`DebugHangingVolume`),
    /// as a server that went away does, and files elsewhere. Logs `Hung check ok` or `UNEXPECTED` lines (ADR 0022):
    /// the main thread keeps answering, files elsewhere get their pictures, the hung folder holds at most two
    /// threads, a folder not yet known to be one opens once its volume answers, and once it answers every picture
    /// arrives. Then saves (ADR 0024): they wait for bookmarks without stalling, and only a file that doesn't answer is
    /// ever left out of one.
    ///
    ///     open HoldallDebug.app --args -HoldallDebugHung YES
    ///
    /// Preview reads and bookmarks of files on the hung volume wait until it answers.
    @MainActor
    enum DebugHung {
        static let argumentKey = "HoldallDebugHung"
        private static let count = 20
        private static let budget: Duration = .milliseconds(100)

        static func performIfRequested(coordinator: ShelfCoordinator) {
            guard UserDefaults.standard.bool(forKey: argumentKey), let screen = NSScreen.main else { return }
            let center = CGPoint(x: screen.visibleFrame.midX, y: screen.visibleFrame.midY)
            Task { @MainActor in
                let root = FileManager.default.temporaryDirectory.appendingPathComponent(
                    "HungCheck-\(UUID().uuidString)")
                var problems: [String] = []
                await perform(in: root, at: center, coordinator: coordinator, problems: &problems)
                DebugHangingVolume.forget()
                try? FileManager.default.removeItem(at: root)
                let verdict = problems.isEmpty ? "ok" : "UNEXPECTED"
                Log.app.notice(
                    "Hung check \(verdict, privacy: .public): \(problems.isEmpty ? "the shelf kept answering" : problems.joined(separator: "; "), privacy: .public)"
                )
                Log.app.notice("Hung check done")
            }
        }

        private static func perform(
            in root: URL, at center: CGPoint, coordinator: ShelfCoordinator, problems: inout [String]
        ) async {
            let hungFolder = root.appendingPathComponent("hung")
            let localFolder = root.appendingPathComponent("local")
            let folder = hungFolder.appendingPathComponent("Folder")
            for url in [hungFolder, localFolder, folder] {
                try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            }
            let local = (1...count).compactMap { ManyPictures.makePicture(number: $0, in: localFolder) }
            let hung = (101...100 + count).compactMap { ManyPictures.makePicture(number: $0, in: hungFolder) }
            guard local.count == count, hung.count == count else {
                problems.append("made \(local.count + hung.count) pictures")
                return
            }
            DebugHangingVolume.hang(hungFolder)
            let meter = StallMeter()
            defer { meter.stop() }
            var stalls: [(String, Duration)] = []
            func step(_ name: String) { stalls.append((name, meter.take())) }
            // The hung files last: the pile shows them in front, and the list at the top, with the others under them.
            let shelf = coordinator.openShelf(holding: .files(local + hung + [folder]), at: center)
            guard let view = shelf.debugShelfView else {
                problems.append("no shelf")
                return
            }
            try? await Task.sleep(for: .seconds(1))
            step("open the shelf")
            let list = shelf.debugItemList
            if view.debugThumbnailCount != 0 {
                problems.append("the pile has \(view.debugThumbnailCount) pictures of files that don't answer")
            }

            shelf.expand()
            try? await Task.sleep(for: .seconds(1))
            step("open the list")
            // Files elsewhere get their pictures, read beside the hung ones' in the same lane: those on screen at the
            // end of the list, under the hung ones.
            list.debugScroll(to: list.debugEntryCount - 1)
            let localNames = local.suffix(10).map(\.lastPathComponent)
            for _ in 0..<50 where !localNames.allSatisfy(list.debugHasPicture(named:)) {
                try? await Task.sleep(for: .seconds(0.1))
            }
            // A read stuck for `VolumeReads`' timeout marks the folder unresponsive; the pictures above came before.
            for _ in 0..<60 where !list.debugIsHeldBack(hung[0]) {
                try? await Task.sleep(for: .seconds(0.1))
            }
            step("scroll to the end")
            let localShown = localNames.count(where: list.debugHasPicture(named:))
            let hungShown = hung.count { list.debugHasPicture(named: $0.lastPathComponent) }
            let heldBack = list.debugIsHeldBack(hung[0])
            let blocked = DebugHangingVolume.blockedCount
            Log.app.notice(
                "Hung check while hung: local-pictures=\(localShown, privacy: .public)/\(localNames.count, privacy: .public) hung-pictures=\(hungShown, privacy: .public) (0) held-back=\(heldBack, privacy: .public) blocked-reads=\(blocked, privacy: .public) (at most \(VolumeHealth.callLimit, privacy: .public))"
            )
            if localShown < localNames.count {
                problems.append("\(localNames.count - localShown) files elsewhere got no picture")
            }
            if hungShown > 0 { problems.append("\(hungShown) hung files got pictures") }
            if !heldBack { problems.append("the hung folder isn't held back") }
            if blocked > VolumeHealth.callLimit { problems.append("\(blocked) reads blocked in the hung folder") }

            // Opening the folder waits for its volume to say it is one.
            list.debugScroll(to: 0)
            let folderName = folder.lastPathComponent
            if let index = list.debugIndex(named: folderName) {
                if list.debugKnowsIfFolder(named: folderName) { problems.append("the hung folder's kind is known") }
                list.debugSelect([index])
                list.openSelection(nil)
            } else {
                problems.append("the folder isn't listed")
            }
            try? await Task.sleep(for: .seconds(0.5))
            if list.debugCurrentFolder != nil { problems.append("the folder opened before its volume answered") }

            step("open the hung folder")
            DebugHangingVolume.answer()
            let answered = ContinuousClock.now
            for _ in 0..<100 where list.debugCurrentFolder == nil || list.debugIsHeldBack(hung[0]) {
                try? await Task.sleep(for: .seconds(0.1))
            }
            let entered = list.debugCurrentFolder?.lastPathComponent == folderName
            let recovered = answered.duration(to: .now)
            // Back at the top, the hung files' pictures arrive.
            shelf.collapse()
            try? await Task.sleep(for: .seconds(0.5))
            shelf.expand()
            let hungNames = hung.prefix(10).map(\.lastPathComponent)
            for _ in 0..<50 where !hungNames.allSatisfy(list.debugHasPicture(named:)) {
                try? await Task.sleep(for: .seconds(0.1))
            }
            step("the volume answers")
            let hungAfter = hungNames.count(where: list.debugHasPicture(named:))
            let pile = view.debugThumbnailCount
            shelf.collapse()
            for _ in 0..<30 where view.debugThumbnailCount < PileLayout.previewedItems(of: shelf.items).count {
                try? await Task.sleep(for: .seconds(0.1))
            }
            let pileAfter = view.debugThumbnailCount
            let heldBackAfter = list.debugIsHeldBack(hung[0])
            step("close the list")
            shelf.close()

            // Hold back a cold bookmark batch. Neither close nor quit may bypass it with a synchronous save.
            DebugHangingVolume.hang(hungFolder)
            let cold = coordinator.openShelf(holding: .files([hung[0]]), at: center)
            cold.close()
            var quitAllowed: Bool?
            let reply = coordinator.requestQuit { quitAllowed = $0 }
            try? await Task.sleep(for: .milliseconds(300))
            if cold.isClosed || !cold.isPreparingSave || reply != .terminateLater || quitAllowed != nil {
                problems.append("close or quit ran ahead of a missing bookmark")
            }
            step("close and quit while bookmarking")
            DebugHangingVolume.answer()
            for _ in 0..<50 where quitAllowed == nil {
                try? await Task.sleep(for: .milliseconds(100))
            }
            let saved = coordinator.recentShelves.first { $0.id == cold.id }
            if !cold.isClosed || quitAllowed != true || saved?.items.map(\.id) != cold.items.map(\.id) {
                problems.append("immediate close did not keep the item before quit")
            }
            step("finish deferred saves")
            problems += await savesBesideAHungFile(
                hung[1], in: hungFolder, with: Array(local.prefix(3)), at: center,
                coordinator: coordinator)
            step("save beside a hung file")
            let saving = stalls.count - 1
            let over = stalls.enumerated().filter { $1.1 > budget + ($0 == saving ? alertTime : .zero) }.map(\.element)
                .map { "\($0.0) \(Int($0.1 / .milliseconds(1))) ms" }
            Log.app.notice(
                "Hung check stalls: \(stalls.map { "\($0.0) \(Int($0.1 / .milliseconds(1))) ms" }.joined(separator: ", "), privacy: .public)"
            )
            Log.app.notice(
                "Hung check after it answers: entered-folder=\(entered, privacy: .public) held-back=\(heldBackAfter, privacy: .public) recovered-in=\(Int(recovered / .milliseconds(1)), privacy: .public) ms hung-pictures=\(hungAfter, privacy: .public)/\(hungNames.count, privacy: .public) pile-pictures=\(pileAfter, privacy: .public) (was \(pile, privacy: .public))"
            )
            if !entered { problems.append("the folder didn't open once its volume answered") }
            if heldBackAfter { problems.append("the folder is still held back") }
            if hungAfter < hungNames.count {
                problems.append("\(hungNames.count - hungAfter) hung files got no picture")
            }
            if pileAfter < PileLayout.previewedItems(of: shelf.items).count {
                problems.append("the pile has \(pileAfter) pictures")
            }
            if !over.isEmpty { problems.append("the main thread stalled: " + over.joined(separator: ", ")) }
        }

        /// How long the scripted quit alert holds the main thread, as the real one does.
        private static let alertTime: Duration = .milliseconds(500)

        /// One drop of files that answer and one that doesn't, then a file that arrives after its shelf closed, while
        /// every `BlockingIO.fileSystem` thread is stuck.
        private static func savesBesideAHungFile(
            _ hung: URL, in hungFolder: URL, with local: [URL], at center: CGPoint,
            coordinator: ShelfCoordinator
        ) async -> [String] {
            var problems: [String] = []
            func settle(_ isDone: () -> Bool) async {
                for _ in 0..<250 where !isDone() { try? await Task.sleep(for: .milliseconds(100)) }
            }
            DebugHangingVolume.hang(hungFolder)
            defer { DebugHangingVolume.answer() }
            let shelf = coordinator.openShelf(holding: .files([hung] + local), at: center)
            await settle { !shelf.isPreparingSave }
            let made = shelf.bookmarksMadeAhead.count
            if made != local.count { problems.append("\(made) of \(local.count) files beside a hung one can be saved") }

            shelf.close()
            await settle { !shelf.isPreparingSave }
            if shelf.isClosed { problems.append("a shelf closed without its hung file") }

            let decide = coordinator.decideQuit
            defer { coordinator.decideQuit = decide }
            let patience = coordinator.quitPatience
            defer { coordinator.quitPatience = patience }
            coordinator.quitPatience = .seconds(2)
            var asked = 0
            coordinator.decideQuit = { _ in
                asked += 1
                if asked == 1 { return .retry }
                // The drive answers while the alert is up, when nothing can be handed over.
                DebugHangingVolume.answer()
                Thread.sleep(forTimeInterval: alertTime / .seconds(1))
                return .quit
            }
            let quitting = ContinuousClock.now
            var quitAllowed: Bool?
            let reply = coordinator.requestQuit { quitAllowed = $0 }
            if reply != .terminateLater { quitAllowed = reply == .terminateNow }
            await settle { quitAllowed != nil }
            let quitTook = ContinuousClock.now - quitting
            if asked != 2 || quitTook > .seconds(10) {
                problems.append("quitting asked \(asked) times in \(quitTook / .seconds(1)) s, not twice in 4 s")
            }
            let kept = coordinator.recentShelves.first { $0.id == shelf.id }?.items.count ?? 0
            if quitAllowed != true || kept != local.count + 1 {
                problems.append("Quit Anyway kept \(kept) of \(local.count + 1) files that answered")
            }

            // A pinned shelf is saved while one of its files keeps it waiting.
            let pinned = coordinator.openShelf(holding: .files([local[0]]), at: center)
            await settle { !pinned.isPreparingSave }
            pinned.onPinChange?(pinned, true)
            DebugHangingVolume.hang(hungFolder)
            pinned.receive([hung, local[1]].map { ShelfItem(url: $0, origin: .userFile) })
            let pinnedCount = { coordinator.pinnedShelves?.first { $0.shelf.id == pinned.id }?.shelf.items.count ?? 0 }
            await settle { pinnedCount() == 2 || !pinned.isPreparingSave }
            if pinnedCount() != 2 || !pinned.isPreparingSave {
                problems.append("a pinned shelf waited for its hung file to be saved")
            }
            DebugHangingVolume.answer()
            await settle { pinnedCount() == 3 }
            if pinnedCount() != 3 { problems.append("a pinned shelf wasn't saved again once its file answered") }
            pinned.onPinChange?(pinned, false)
            pinned.close()

            let gate = DispatchSemaphore(value: 0)
            let stuck = BlockingIO.fileSystem.limit
            for _ in 0..<stuck { Task.detached { try? await BlockingIO.fileSystem.run { gate.wait() } } }
            defer { for _ in 0..<stuck { gate.signal() } }
            try? await Task.sleep(for: .milliseconds(300))
            guard let url = try? ItemStorage.applicationDefault().writeText("Hung check: late") else {
                return problems + ["no late file"]
            }
            let late = ShelfItem(url: url, origin: .materialized)
            shelf.receive([late])
            func isKept() -> Bool {
                coordinator.recentShelves.first { $0.id == shelf.id }?.items.contains { $0.id == late.id } == true
            }
            await settle(isKept)
            if !isKept() { problems.append("a file that arrived late was lost while other reads were stuck") }
            Log.app.notice(
                "Hung check saves: beside-a-hung-file=\(made, privacy: .public)/\(local.count, privacy: .public) quit-anyway-kept=\(kept, privacy: .public)/\(local.count + 1, privacy: .public) late-kept=\(isKept(), privacy: .public)"
            )
            return problems
        }
    }
#endif
