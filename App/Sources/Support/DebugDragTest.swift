#if DEBUG
    import AppKit
    import Quartz

    /// QA hook, Debug builds only: sets up shelves for real drags driven from outside the app with
    /// synthetic mouse events, and logs where every item is on screen so a script can aim.
    ///
    ///     open HoldallDebug.app --args -HoldallDebugDragTest "x,y"
    ///
    /// Shelf A (top centre at x,y) holds four text files, a picture, a folder and some dropped text, opened as a
    /// list.
    /// Shelf B (300 points to its right) holds only `last.txt`, opened too. The files are created in the
    /// app's temporary folder. The layout is logged whenever it changes.
    enum DebugDragTest {
        static let argumentKey = "HoldallDebugDragTest"

        @MainActor
        static func performIfRequested(coordinator: ShelfCoordinator) {
            guard let value = UserDefaults.standard.string(forKey: argumentKey) else { return }
            let parts = value.split(separator: ",").compactMap { Double($0) }
            guard parts.count == 2 else { return }
            let top = CGPoint(x: parts[0], y: parts[1])

            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("DragTest", isDirectory: true)
            try? FileManager.default.removeItem(at: folder)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let names = ["a.txt", "b.txt", "c.txt", "d.txt", "last.txt"]
            for name in names {
                try? Data("Drag test file \(name)\n".utf8).write(to: folder.appendingPathComponent(name))
            }
            let picture = folder.appendingPathComponent("picture.png")
            writeSamplePicture(to: picture)
            let subfolder = folder.appendingPathComponent("Folder", isDirectory: true)
            try? FileManager.default.createDirectory(at: subfolder, withIntermediateDirectories: true)
            for name in ["inside-1.txt", "inside-2.txt"] {
                try? Data("Inside \(name)\n".utf8).write(to: subfolder.appendingPathComponent(name))
            }

            // Shelves open centred on a point; place them so their expanded top edge is at `top`.
            let half = ShelfController.size.height / 2
            let shelfA = coordinator.openShelf(at: CGPoint(x: top.x, y: top.y - half))
            let shelfB = coordinator.openShelf(at: CGPoint(x: top.x + 300, y: top.y - half))
            let pasteboard = NSPasteboard(name: .init("Holdall.DebugDragTest"))
            pasteboard.clearContents()
            pasteboard.writeObjects(
                (names.dropLast().map { folder.appendingPathComponent($0) } + [picture, subfolder]).map { $0 as NSURL })
            shelfA.ingest(from: pasteboard)
            pasteboard.clearContents()
            pasteboard.setString("Dropped text for the drag test", forType: .string)
            shelfA.ingest(from: pasteboard)
            pasteboard.clearContents()
            pasteboard.writeObjects([folder.appendingPathComponent("last.txt") as NSURL])
            shelfB.ingest(from: pasteboard)
            Log.app.notice("DragTest files: \(folder.path, privacy: .public)")

            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1))
                shelfB.expand()
                shelfB.debugItemList.mode = .list
                shelfA.expand()
                shelfA.debugItemList.mode = .list
                var last = ""
                while true {
                    let preview =
                        QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared()?.isVisible == true
                        ? (QLPreviewPanel.shared()?.currentPreviewItem as? URL)?.lastPathComponent ?? "?" : "none"
                    let layout = "A{\(describe(shelfA))} B{\(describe(shelfB))} quickLook=\(preview)"
                    if layout != last {
                        Log.app.notice("DragTest layout: \(layout, privacy: .public)")
                        last = layout
                    }
                    try? await Task.sleep(for: .seconds(0.3))
                }
            }
        }

        /// Frame and each item's image centre, in screen coordinates (origin bottom left).
        @MainActor
        private static func describe(_ shelf: ShelfController) -> String {
            guard let window = shelf.debugShelfView?.window, window.isVisible else { return "closed" }
            let frame = window.frame
            let items = shelf.debugItemList.debugEntryCenters()
                .map { "\($0.name)@\(Int($0.center.x)),\(Int($0.center.y))" }
                .joined(separator: ";")
            return "frame=\(Int(frame.minX)),\(Int(frame.minY)),\(Int(frame.width)),\(Int(frame.height)) "
                + "expanded=\(shelf.isExpanded) \(shelf.debugDockState) count=\(shelf.items.count) \(shelf.debugItemList.debugSummary) items=\(items)"
        }

        private static func writeSamplePicture(to url: URL) {
            let image = NSImage(size: NSSize(width: 320, height: 240), flipped: false) { rect in
                NSGradient(colors: [.systemTeal, .systemIndigo])?.draw(in: rect, angle: 30)
                return true
            }
            guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
                let png = bitmap.representation(using: .png, properties: [:])
            else { return }
            try? png.write(to: url)
        }
    }
#endif
