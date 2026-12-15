#if DEBUG
    import AppKit
    import ShelfCore

    /// QA hook, Debug builds only: watches a folder in the app's own storage (which needs no consent) and writes
    /// files into it the ways apps do, then logs `Watch check ok` or `UNEXPECTED` lines (ADR 0020): what reached the
    /// folder's shelf, and the longest the main thread stalled while three hundred files arrived at once.
    ///
    ///     open HoldallDebug.app --args -HoldallDebugWatch YES
    ///
    /// It shows and hides the check's shelf a few times, and leaves the last one in Recent.
    @MainActor
    enum DebugWatch {
        static let argumentKey = "HoldallDebugWatch"

        static func performIfRequested(folders: WatchedFolders?, coordinator: ShelfCoordinator) {
            guard let folders else { return }
            if UserDefaults.standard.string(forKey: argumentKey) == "relaunch" {
                Task { @MainActor in await relaunch(folders: folders, coordinator: coordinator) }
                return
            }
            guard UserDefaults.standard.bool(forKey: argumentKey) else { return }
            Task { @MainActor in
                await Run(folders: folders, coordinator: coordinator).perform()
                Log.app.notice("Watch check done")
            }
        }

        /// `-HoldallDebugWatch relaunch`, twice, quitting normally between: the first launch watches a folder and puts a
        /// file on its shelf; the second checks that watching resumed and the shelf came back with the file readable,
        /// then takes a new file and cleans up.
        static func relaunch(folders: WatchedFolders, coordinator: ShelfCoordinator) async {
            let name = "Watch Relaunch"
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("WatchRelaunch")
            let run = Run(folders: folders, coordinator: coordinator, root: folder)
            guard let id = folders.rows.first(where: { $0.name == name })?.id else {
                try? FileManager.default.removeItem(at: folder)
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                guard let id = await folders.debugWatch(folder, named: name, rules: .everything) else {
                    run.check("relaunch, first launch", false, "the folder couldn't be watched")
                    return
                }
                _ = await run.wait(seconds: 5) { folders.debugState(of: id) == .watching }
                await run.write("before quitting.txt")
                await run.expect("relaunch, first launch", on: id, holding: ["before quitting.txt"])
                Log.app.notice("Watch check relaunch: quit and launch again")
                return
            }
            let watching = await run.wait(seconds: 5) { folders.debugState(of: id) == .watching }
            run.check("relaunch: watching again", watching, "state \(String(describing: folders.debugState(of: id)))")
            let readable = await run.wait(seconds: 5) {
                run.shelf(of: id)?.items.contains { FileManager.default.isReadableFile(atPath: $0.url.path) } ?? false
            }
            run.check(
                "relaunch: the shelf is back and its file readable", readable,
                "shelf holds [\(run.names(on: id).joined(separator: ", "))]")
            await run.write("after relaunch.txt")
            await run.expect("relaunch: a new file", on: id, holding: ["before quitting.txt", "after relaunch.txt"])
            folders.remove(id)
            if let shelf = run.shelf(of: id) ?? coordinator.debugOpenShelves.first(where: { $0.label.name == name }) {
                shelf.onPinChange?(shelf, false)
                shelf.close()
            }
            try? FileManager.default.removeItem(at: folder)
            Log.app.notice("Watch check done")
        }

        @MainActor
        private struct Run {
            let folders: WatchedFolders
            let coordinator: ShelfCoordinator
            var root = FileManager.default.temporaryDirectory.appendingPathComponent("WatchCheck-\(UUID().uuidString)")

            func check(_ what: String, _ passed: Bool, _ detail: String) {
                Log.app.notice(
                    "Watch check \(passed ? "ok" : "UNEXPECTED", privacy: .public) \(what, privacy: .public): \(detail, privacy: .public)"
                )
            }

            /// Written off the main thread, as another app would.
            func write(_ name: String, in folder: URL? = nil, _ contents: String = "x") async {
                let url = (folder ?? root).appendingPathComponent(name)
                await Task.detached { try? Data(contents.utf8).write(to: url) }.value
            }

            func wait(seconds: Double, until done: () -> Bool) async -> Bool {
                for _ in 0..<Int(seconds * 10) {
                    if done() { return true }
                    try? await Task.sleep(for: .seconds(0.1))
                }
                return done()
            }

            func shelf(of id: UUID) -> ShelfController? {
                guard let shelfID = folders.debugShelfID(of: id) else { return nil }
                return coordinator.debugOpenShelves.first { $0.id == shelfID }
            }

            func names(on id: UUID) -> [String] {
                shelf(of: id)?.items.map(\.url.lastPathComponent) ?? []
            }

            /// Waits for the folder's shelf to hold `expected`, in any order, and logs what it holds.
            func expect(_ what: String, on id: UUID, holding expected: [String], seconds: Double = 5) async {
                let wanted = expected.sorted()
                _ = await wait(seconds: seconds) { names(on: id).sorted() == wanted }
                let held = names(on: id).sorted()
                check(
                    what, held == wanted,
                    "shelf holds [\(held.joined(separator: ", "))], expected [\(wanted.joined(separator: ", "))]")
            }

            func perform() async {
                try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                await write("already there.txt")
                let rules = WatchRules(match: .any, criteria: [.fileExtension(is: true, "txt"), .screenshot(true)])
                guard let id = await folders.debugWatch(root, named: "Watch Check", rules: rules) else {
                    check("watching", false, "the folder couldn't be watched")
                    return
                }
                let watching = await wait(seconds: 5) { folders.debugState(of: id) == .watching }
                check("watching", watching, "state \(String(describing: folders.debugState(of: id)))")

                await write("one.txt")
                await expect("a new file, on a new shelf", on: id, holding: ["one.txt"])
                let first = shelf(of: id)
                check(
                    "the shelf is pinned and named after the folder",
                    first?.isPinned == true && first?.label.name == "Watch Check",
                    "pinned \(first?.isPinned == true), named \(first?.label.name ?? "nothing")")

                await write("photo.jpg")
                await write(".hidden.txt")
                await write("report.txt.crdownload")
                try? await Task.sleep(for: .seconds(2.5))
                check(
                    "a file the rules don't take, a hidden one and a partial download",
                    names(on: id) == ["one.txt"], "shelf holds [\(names(on: id).joined(separator: ", "))]")
                await Task.detached { [root] in
                    try? FileManager.default.moveItem(
                        at: root.appendingPathComponent("report.txt.crdownload"),
                        to: root.appendingPathComponent("report.txt"))
                }.value
                await expect("the download, once renamed", on: id, holding: ["one.txt", "report.txt"])

                // Grows for two seconds, then holds still.
                let growing = root.appendingPathComponent("growing.txt")
                let finalSize = await Task.detached { () -> Int in
                    for chunk in 0..<5 {
                        let line = Data(String(repeating: "\(chunk)", count: 1000).utf8)
                        if let handle = try? FileHandle(forWritingTo: growing) {
                            _ = try? handle.seekToEnd()
                            try? handle.write(contentsOf: line)
                            try? handle.close()
                        } else {
                            try? line.write(to: growing)
                        }
                        try? await Task.sleep(for: .seconds(0.5))
                    }
                    return (try? growing.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                }.value
                await expect("a file written slowly, once", on: id, holding: ["one.txt", "report.txt", "growing.txt"])
                check("it was finished when taken", finalSize == 5000, "\(finalSize) bytes written (5000)")

                let shot = root.appendingPathComponent("Shot.png")
                await Task.detached {
                    try? Data([0x89, 0x50, 0x4E, 0x47]).write(to: shot)
                    let value = try? PropertyListSerialization.data(fromPropertyList: true, format: .binary, options: 0)
                    value?.withUnsafeBytes { bytes in
                        _ = setxattr(
                            shot.path, "com.apple.metadata:kMDItemIsScreenCapture", bytes.baseAddress, bytes.count, 0, 0
                        )
                    }
                }.value
                var held = ["one.txt", "report.txt", "growing.txt", "Shot.png"]
                await expect("a screenshot", on: id, holding: held)

                let inner = root.appendingPathComponent("Inner")
                await Task.detached {
                    try? FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
                }
                .value
                await write("deep.txt", in: inner)
                try? await Task.sleep(for: .seconds(2.5))
                check(
                    "a file in a subfolder", names(on: id).sorted() == held.sorted(),
                    "shelf holds \(names(on: id).count) items (\(held.count))")

                folders.setPaused(id, true)
                await write("while off.txt")
                try? await Task.sleep(for: .seconds(2))
                folders.setPaused(id, false)
                _ = await wait(seconds: 5) { folders.debugState(of: id) == .watching }
                await write("after.txt")
                held.append("after.txt")
                await expect("turned off and on: only what came after", on: id, holding: held)

                // Three hundred at once, as an archive unzips.
                let meter = StallMeter()
                _ = meter.take()
                await Task.detached { [root] in
                    for number in 1...300 {
                        try? Data("burst".utf8).write(to: root.appendingPathComponent("burst \(number).txt"))
                    }
                }.value
                held += (1...300).map { "burst \($0).txt" }
                await expect("three hundred at once", on: id, holding: held, seconds: 15)
                try? await Task.sleep(for: .seconds(1))
                let longest = Int(meter.take() / .milliseconds(1))
                meter.stop()
                check("the main thread through the burst", longest <= 100, "longest stall \(longest) ms (100)")

                // A drive that stops answering, with files arriving meanwhile.
                // The shelf's own reads of the files above are done first: only the watching is counted.
                _ = await wait(seconds: 10) { shelf(of: id)?.isPreparingSave == false }
                DebugHangingVolume.hang(root)
                for name in ["hung one.txt", "hung two.txt"] {
                    await write(name)
                    try? await Task.sleep(for: .seconds(4))
                }
                let blocked = DebugHangingVolume.blockedCount
                check(
                    "a drive that stops answering holds at most two reads",
                    (1...VolumeHealth.callLimit).contains(blocked), "\(blocked) blocked")
                DebugHangingVolume.answer()
                held += ["hung one.txt", "hung two.txt"]
                let recovered = await wait(seconds: 30) { Set(names(on: id)) == Set(held) }
                check("its files, once it answers", recovered, "\(names(on: id).count) items (\(held.count))")
                DebugHangingVolume.forget()

                // Three hundred from a slow drive: more than twenty seconds of reading, which once had to fit in one go.
                DebugHangingVolume.slow(root, by: 0.08)
                _ = await Task.detached { [root] in
                    for number in 1...300 {
                        try? Data("slow".utf8).write(to: root.appendingPathComponent("slow \(number).txt"))
                    }
                }.value
                let before = held.count
                let started = await wait(seconds: 15) { names(on: id).count > before }
                check(
                    "a slow drive's files arrive as they are read", started && names(on: id).count < before + 300,
                    "\(names(on: id).count - before) so far")
                await write("after the slow ones.txt")
                held += (1...300).map { "slow \($0).txt" } + ["after the slow ones.txt"]
                await expect("all of them, and one after", on: id, holding: held, seconds: 75)
                DebugHangingVolume.forget()
                _ = await wait(seconds: 15) { shelf(of: id)?.isPreparingSave == false }

                // Hidden: shown again with what arrives.
                shelf(of: id)?.close()
                _ = await wait(seconds: 3) { shelf(of: id) == nil }
                await write("while hidden.txt")
                held.append("while hidden.txt")
                await expect("a hidden shelf shows again", on: id, holding: held)

                // Unpinned: the next file makes a new shelf.
                let unpinnedID = folders.debugShelfID(of: id)
                if let open = shelf(of: id) {
                    open.onPinChange?(open, false)
                    open.close()
                }
                await write("after unpinning.txt")
                await expect("an unpinned shelf is replaced", on: id, holding: ["after unpinning.txt"])
                check(
                    "by another shelf", folders.debugShelfID(of: id) != unpinnedID,
                    "shelf \(folders.debugShelfID(of: id)?.uuidString ?? "none")")

                // Moved: found again through its bookmark.
                let moved = root.deletingLastPathComponent().appendingPathComponent(root.lastPathComponent + " moved")
                await Task.detached { [root] in try? FileManager.default.moveItem(at: root, to: moved) }.value
                _ = await wait(seconds: 5) {
                    folders.debugState(of: id) == .watching && folders.rows.first { $0.id == id }?.path == moved.path
                }
                await write("after moving.txt", in: moved)
                await expect(
                    "a moved folder is followed", on: id, holding: ["after unpinning.txt", "after moving.txt"])

                await Task.detached { try? FileManager.default.removeItem(at: moved) }.value
                let missing = await wait(seconds: 5) { folders.debugState(of: id) == .missing }
                check("a deleted folder is missing", missing, "state \(String(describing: folders.debugState(of: id)))")

                folders.remove(id)
                check("removed", !folders.rows.contains { $0.id == id }, "\(folders.rows.count) watched")
                if let last = coordinator.debugOpenShelves.first(where: { $0.label.name == "Watch Check" }) {
                    last.onPinChange?(last, false)
                    last.close()
                }
            }
        }
    }
#endif
