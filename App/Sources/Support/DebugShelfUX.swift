#if DEBUG
    import AppKit
    import ShelfCore

    /// QA hook, Debug builds only: exercises shelf UX features end to end — welcome suppression, undo removal (⌘Z),
    /// clipboard paste (⌘V), list sorting, inline filter (⌘F), the shelf's rounded outline, menu-bar icon click/drop,
    /// and a dropped file that macOS then deletes — and logs `UX check ok` or `UNEXPECTED` lines.
    ///
    ///     open HoldallDebug.app --args -HoldallDebugUX YES
    @MainActor
    enum DebugShelfUX {
        static let argumentKey = "HoldallDebugUX"

        static func performIfRequested(coordinator: ShelfCoordinator, statusItem: StatusItemController) {
            guard UserDefaults.standard.bool(forKey: argumentKey) else { return }
            Task { @MainActor in
                await Run(coordinator: coordinator, statusItem: statusItem).perform()
                Log.app.notice("UX check done")
            }
        }

        @MainActor
        private struct Run {
            let coordinator: ShelfCoordinator
            let statusItem: StatusItemController
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("UXCheck-\(UUID().uuidString)")

            let check = DebugCheck(name: "UX")

            func perform() async {
                let clipboard = DebugClipboard.save()
                defer { clipboard.restore() }
                let fileManager = FileManager.default
                do {
                    try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
                    for name in ["alpha.txt", "beta.txt", "gamma.txt"] {
                        try Data(name.utf8).write(to: root.appendingPathComponent(name))
                    }
                } catch {
                    check("fixtures", false, error.logCode)
                    return
                }
                defer { try? fileManager.removeItem(at: root) }

                // 1. Welcome window is suppressed on scripted debug launches.
                let welcomeShown = NSApp.windows.contains { $0.title == "Welcome to Holdall" && $0.isVisible }
                check("welcome suppressed during debug launch", !welcomeShown, "visible=\(welcomeShown)")

                // 2. Undo removal (⌘Z) restores removed items in original order.
                let files = ["alpha.txt", "beta.txt", "gamma.txt"].map { root.appendingPathComponent($0) }
                let shelf = coordinator.openShelf(holding: .files(files), at: nil)
                if let beta = shelf.items.first(where: { $0.url.lastPathComponent == "beta.txt" }) {
                    shelf.debugRemove(itemIDs: [beta.id])
                    let afterRemove = shelf.items.map(\.url.lastPathComponent)
                    shelf.undoLastRemoval()
                    let afterUndo = shelf.items.map(\.url.lastPathComponent)
                    check(
                        "undo removal restores original order",
                        afterRemove == ["alpha.txt", "gamma.txt"]
                            && afterUndo == ["alpha.txt", "beta.txt", "gamma.txt"],
                        "removed=\(afterRemove.count), restored=\(afterUndo.count)")
                } else {
                    check("undo removal restores original order", false, "fixture missing")
                }

                // 3. Clipboard paste (⌘V) ingests clipboard text onto an open shelf.
                let countBeforePaste = shelf.items.count
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString("Pasted via UX check", forType: .string)
                shelf.pasteFromClipboard()
                check(
                    "paste onto shelf",
                    shelf.items.count == countBeforePaste + 1
                        && shelf.items.last?.origin == .materialized,
                    "items \(countBeforePaste)→\(shelf.items.count)")

                // 4. List sorting & inline ⌘F filter.
                checkOutline(of: shelf, "closed")
                shelf.expand()
                checkOutline(of: shelf, "open")
                let list = shelf.debugItemList
                let savedSort = list.sort
                list.sort = .name
                let sortedNames = list.entries.map(\.url.lastPathComponent)
                let isAlphabetical =
                    sortedNames == sortedNames.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
                check("name sort orders entries", isAlphabetical, "count=\(sortedNames.count)")

                list.openFilter()
                list.debugSetFilter("beta")
                let singleMatch = list.entries.map(\.url.lastPathComponent)
                list.debugSetFilter("txt gamma")
                let multiTermMatch = list.entries.map(\.url.lastPathComponent)
                list.closeFilter(refocusing: true)
                let restoredCount = list.entries.count
                list.sort = savedSort
                check(
                    "inline filter narrows and clears cleanly",
                    singleMatch == ["beta.txt"] && multiTermMatch == ["gamma.txt"]
                        && restoredCount == shelf.items.count,
                    "single=\(singleMatch.count), multi=\(multiTermMatch.count), restored=\(restoredCount)")

                shelf.collapse()
                try? await Task.sleep(for: .seconds(0.6))
                let size = shelf.debugShelfView?.window?.frame.size ?? .zero
                check(
                    "closing the list restores the shelf's size", size == ShelfController.size,
                    "\(Int(size.width))x\(Int(size.height))")
                checkOutline(of: shelf, "closed again")
                shelf.close()

                // 5. Menu-bar icon overlay, menu rebuild, and drop-to-open-shelf.
                let bar = statusItem.debugCheckMenuBar()
                check(
                    "menu-bar overlay and menu rebuild",
                    bar.hasOverlay && bar.coversButton && bar.menuRebuilds,
                    "overlay=\(bar.hasOverlay), covers=\(bar.coversButton), rebuilds=\(bar.menuRebuilds)")

                let openBeforeDrop = coordinator.debugOpenShelves.count
                statusItem.debugSimulateDrop(.text("Dropped on menu bar"))
                let openAfterDrop = coordinator.debugOpenShelves.count
                let droppedShelf = coordinator.debugOpenShelves.last
                check(
                    "menu-bar drop opens a shelf",
                    openAfterDrop == openBeforeDrop + 1 && droppedShelf?.items.count == 1,
                    "open \(openBeforeDrop)→\(openAfterDrop)")
                droppedShelf?.close()

                await checkTemporaryFile()
            }

            /// 6. A file dropped from macOS's temporary folder, as a screenshot's floating preview is, outlives it. The
            /// cache folder is there too, and is the one part of it a sandboxed app is given: its own temporary folder is
            /// in its container.
            private func checkTemporaryFile() async {
                let name = "a dropped file outlives macOS's temporary folder"
                var path = [CChar](repeating: 0, count: Int(PATH_MAX))
                guard confstr(_CS_DARWIN_USER_CACHE_DIR, &path, path.count) > 1 else {
                    check(name, false, "no temporary folder")
                    return
                }
                let folder = URL(fileURLWithFileSystemRepresentation: path, isDirectory: true, relativeTo: nil)
                    .appendingPathComponent("UXCheck-\(UUID().uuidString)", isDirectory: true)
                defer { try? FileManager.default.removeItem(at: folder) }
                let file = folder.appendingPathComponent("Screenshot.txt")
                guard DroppedFiles.isTemporary(file) else {
                    check(name, false, "the check's own file isn't in a temporary folder")
                    return
                }
                do {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    try Data("screenshot".utf8).write(to: file)
                } catch {
                    check(name, false, error.logCode)
                    return
                }
                let shelf = coordinator.openShelf(holding: .files([file]), at: nil)
                try? await Task.sleep(for: .seconds(0.5))
                try? FileManager.default.removeItem(at: folder)
                let item = shelf.items.first
                let contents = item.flatMap { try? String(contentsOf: $0.url, encoding: .utf8) }
                check(
                    name,
                    shelf.items.count == 1 && contents == "screenshot"
                        && item?.url.lastPathComponent == "Screenshot.txt" && item?.origin == .materialized,
                    "items=\(shelf.items.count), readable=\(contents != nil), kept=\(item?.origin == .materialized)")
                shelf.close()
            }

            /// Nothing shows outside the shelf's rounded corners. The snapshots can't tell: they paint a stand-in for
            /// the glass, which only the window server draws.
            private func checkOutline(of shelf: ShelfController, _ state: String) {
                let outline = shelf.debugShelfView?.debugOutline
                check("rounded outline, list \(state)", outline?.isRounded == true, outline?.summary ?? "no shelf")
            }
        }
    }
#endif
