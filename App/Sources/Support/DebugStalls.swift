#if DEBUG
    import AppKit
    import ShelfCore
    import os

    /// QA hook, Debug builds only: takes one shelf of a thousand pictures through what a user does with a shelf, and
    /// logs `Stall check` lines: the longest the main thread went without answering during each step, against a
    /// budget. A step over budget is a freeze the user would feel.
    ///
    ///     open HoldallDebug.app --args -HoldallDebugStalls YES
    ///
    /// The pictures are in the app's own folder, on the startup disk: this measures the work, not a slow drive.
    @MainActor
    enum DebugStalls {
        static let argumentKey = "HoldallDebugStalls"
        static let count = 1000
        /// Past this, a pause shows: a dropped frame or two is not a freeze, a tenth of a second is.
        private static let budget: Duration = .milliseconds(100)

        static func performIfRequested(coordinator: ShelfCoordinator) {
            guard UserDefaults.standard.bool(forKey: argumentKey), let screen = NSScreen.main else { return }
            let center = CGPoint(x: screen.visibleFrame.midX, y: screen.visibleFrame.midY)
            Task { @MainActor in
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent(
                    "StallCheck-\(UUID().uuidString)")
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let files = (1...count).compactMap { number in
                    autoreleasepool { ManyPictures.makePicture(number: number, in: folder) }
                }
                try? await Task.sleep(for: .seconds(2))
                var run = Run(coordinator: coordinator)
                await run.perform(files: files, at: center)
                run.meter.stop()
                await checkDraggingOut(files: Array(files.prefix(3)), at: center, coordinator: coordinator)
                try? FileManager.default.removeItem(at: folder)
                let verdict = run.over.isEmpty ? "ok" : "UNEXPECTED"
                Log.app.notice(
                    "Stall check \(verdict, privacy: .public): \(run.over.isEmpty ? "no step over \(budget)" : "over \(budget): " + run.over.joined(separator: ", "), privacy: .public)"
                )
                Log.app.notice("Stall check done")
            }
        }

        /// A shelf whose pile was dragged away (moved, or trashed) closes without going to Recent: its bookmarks, made
        /// ahead, would follow the files to wherever they went.
        private static func checkDraggingOut(files: [URL], at center: CGPoint, coordinator: ShelfCoordinator) async {
            let shelf = coordinator.openShelf(holding: .files(files), at: center)
            guard let view = shelf.debugShelfView else { return }
            for _ in 0..<50 where shelf.bookmarksMadeAhead.count < files.count {
                try? await Task.sleep(for: .seconds(0.1))
            }
            let made = shelf.bookmarksMadeAhead.count
            shelf.shelfView(view, didEndDraggingItemsWithIDs: Set(shelf.items.map(\.id)), operation: .move)
            try? await Task.sleep(for: .seconds(0.5))
            let inRecent = coordinator.recentShelves.contains { $0.id == shelf.id }
            let verdict = made == files.count && shelf.isClosed && !inRecent ? "ok" : "UNEXPECTED"
            Log.app.notice(
                "Stall check \(verdict, privacy: .public) dragging the pile away: bookmarks-made-ahead=\(made, privacy: .public) closed=\(shelf.isClosed, privacy: .public) in-recent=\(inRecent, privacy: .public) (false)"
            )
        }

        @MainActor
        private struct Run {
            let coordinator: ShelfCoordinator
            let meter = StallMeter()
            var over: [String] = []

            /// Runs `step`, gives what it started `seconds` to finish, and logs the longest stall in all of it.
            mutating func measure(_ name: String, settling seconds: Double = 0.5, _ step: () -> Void) async {
                // Whatever came before is not this step's.
                try? await Task.sleep(for: .seconds(0.1))
                _ = meter.take()
                step()
                try? await Task.sleep(for: .seconds(seconds))
                let longest = meter.take()
                let milliseconds = Int(longest / .milliseconds(1))
                if longest > DebugStalls.budget { over.append("\(name) \(milliseconds) ms") }
                Log.app.notice(
                    "Stall check \(name, privacy: .public): longest=\(milliseconds, privacy: .public) ms")
            }

            func open(_ id: UUID) -> ShelfController? {
                coordinator.debugOpenShelves.first { $0.id == id }
            }

            /// Waits for a shelf being shown or reopened off the main thread.
            func waitUntilOpen(_ id: UUID) async -> ShelfController? {
                for _ in 0..<100 {
                    if let shelf = open(id) { return shelf }
                    try? await Task.sleep(for: .seconds(0.1))
                }
                Log.app.error("Stall check UNEXPECTED: the shelf didn't show again in 10 s")
                return nil
            }

            mutating func perform(files: [URL], at center: CGPoint) async {
                guard files.count == DebugStalls.count else {
                    Log.app.error("Stall check UNEXPECTED: made \(files.count, privacy: .public) pictures")
                    return
                }
                // A copy: the steps below are passed to `measure`, which changes `self`.
                let coordinator = coordinator
                let cold = coordinator.openShelf(at: center)
                await measure("drop and close immediately", settling: 3) {
                    cold.ingest(.files(files))
                    cold.close()
                }
                let kept = coordinator.recentShelves.first { $0.id == cold.id }?.items.count
                if !cold.isClosed || kept != files.count {
                    Log.app.error("Stall check UNEXPECTED: immediate close did not save every file")
                }
                coordinator.removeRecent(id: cold.id)

                var shelf: ShelfController?
                await measure("drop \(files.count) files", settling: 2) {
                    shelf = coordinator.openShelf(holding: .files(files), at: center)
                }
                guard var shelf, let view = shelf.debugShelfView else { return }
                let id = shelf.id

                await measure("drop one more", settling: 1) { shelf.ingest(.text("Stall check")) }
                await measure("open the list", settling: 2) { shelf.expand() }
                let list = shelf.debugItemList
                await measure("scroll to the middle", settling: 1) { list.debugScroll(to: list.debugEntryCount / 2) }
                await measure("scroll to the end", settling: 1) { list.debugScroll(to: list.debugEntryCount - 1) }
                await measure("remove one item", settling: 1) { list.debugRemoveFirstItem() }
                await measure("switch to list view", settling: 1) { list.mode = .list }
                await measure("switch to grid view", settling: 1) { list.mode = .grid }
                // Compressing every picture (ADR 0021): staging clones and `ditto` run off the main thread.
                await measure("compress every item", settling: 4) {
                    shelf.debugActions.run(
                        .compress, on: shelf.items.map { ActionRunner.Target(url: $0.url, item: $0) })
                }
                for _ in 0..<300 where shelf.debugActions.isRunning {
                    try? await Task.sleep(for: .seconds(0.1))
                }
                let archive = shelf.items.first { $0.url.lastPathComponent == "Archive.zip" }
                Log.app.notice(
                    "Stall check \(archive == nil ? "UNEXPECTED" : "ok", privacy: .public) compress made an archive: \(archive != nil, privacy: .public)"
                )
                await measure("close the list") { shelf.collapse() }

                await measure("pin") { shelf.onPinChange?(shelf, true) }
                await measure("name the pinned shelf") { shelf.label = ShelfLabel(name: "Stall Check", color: .blue) }
                await measure("move the pinned shelf") {
                    DebugDock.move(shelf, view, by: CGVector(dx: 60, dy: 40), seconds: 0.3, freely: true)
                }
                await measure("hide the pinned shelf") { shelf.close() }
                await measure("show the pinned shelf", settling: 2) { coordinator.showPinned(id: id) }
                guard let shown = await waitUntilOpen(id) else { return }
                shelf = shown
                await measure("unpin") { shelf.onPinChange?(shelf, false) }
                await measure("close to Recent") { shelf.close() }
                await measure("reopen from Recent", settling: 2) { coordinator.restoreRecent(id: id) }
                guard let reopened = await waitUntilOpen(id) else { return }
                await measure("close again") { reopened.close() }
                // Storage cleanup runs two seconds after a shelf closes.
                await measure("clean up storage", settling: 4) {}
            }
        }
    }

    /// The longest the main thread took to answer, asked every few milliseconds from a thread of its own.
    final class StallMeter: Sendable {
        private let longest = OSAllocatedUnfairLock(initialState: Duration.zero)
        private let running = OSAllocatedUnfairLock(initialState: true)

        init() {
            Thread.detachNewThread { [longest, running] in
                let clock = ContinuousClock()
                while running.withLock({ $0 }) {
                    let asked = clock.now
                    DispatchQueue.main.async {
                        let waited = clock.now - asked
                        longest.withLock { $0 = max($0, waited) }
                    }
                    Thread.sleep(forTimeInterval: 0.005)
                }
            }
        }

        /// The longest wait since the last call.
        func take() -> Duration {
            longest.withLock { value in
                defer { value = .zero }
                return value
            }
        }

        func stop() {
            running.withLock { $0 = false }
        }
    }
#endif
