#if DEBUG
    import AppKit
    import QuickLookUI

    /// QA hook, Debug builds only: opens a shelf filled with sample images, a folder and a text item, and
    /// renders it to PNG files in the app's temporary directory (resting, drop-highlight, item grid and
    /// item list), so UI changes can be reviewed without screen recording. It then renames and removes an
    /// item through the shelf's own code paths and logs the outcome.
    ///
    ///     open Holdall.app --args -HoldallDebugSnapshot YES
    ///
    /// Liquid Glass is composited by the window server and does not appear in layer renders; the
    /// snapshot paints a dark backdrop in its place.
    enum DebugSnapshot {
        static let argumentKey = "HoldallDebugSnapshot"

        @MainActor
        static func performIfRequested(coordinator: ShelfCoordinator) {
            guard UserDefaults.standard.bool(forKey: argumentKey) else { return }
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
                "Snapshots", isDirectory: true)
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

            let samples = (0..<4).compactMap { index in sampleImage(index: index, directory: directory) }
            let pasteboard = NSPasteboard(name: .init("Holdall.DebugSnapshot"))
            pasteboard.clearContents()
            pasteboard.writeObjects(
                (samples + [sampleFolder(directory: directory)].compactMap { $0 }).map { $0 as NSURL })
            let shelf = coordinator.openShelf(at: CGPoint(x: 400, y: 600))
            shelf.ingest(from: pasteboard)
            pasteboard.clearContents()
            pasteboard.setString("Shopping list\nmilk\neggs", forType: .string)
            shelf.ingest(from: pasteboard)
            // One page with a large preview image and one without (site badge), fetched live.
            pasteboard.clearContents()
            pasteboard.writeObjects(
                ["https://en.wikipedia.org/wiki/Salman_Khan", "https://en.wikipedia.org/wiki/Disney%2B_Hotstar"]
                    .compactMap { URL(string: $0) as NSURL? })
            shelf.ingest(from: pasteboard)

            // Give link previews time to arrive, Quick Look time to produce thumbnails and animations
            // time to settle.
            Task { @MainActor in
                for _ in 0..<40 where shelf.items.count < samples.count + 4 {
                    try? await Task.sleep(for: .seconds(0.5))
                }
                // A short link (shown by where it leads) and a link already on the shelf (skipped).
                pasteboard.clearContents()
                pasteboard.writeObjects(
                    ["https://youtu.be/jNQXAC9IVRw", "https://EN.wikipedia.org/wiki/Salman_Khan"]
                        .compactMap { URL(string: $0) as NSURL? })
                shelf.ingest(from: pasteboard)
                for _ in 0..<40 where shelf.items.count < samples.count + 5 {
                    try? await Task.sleep(for: .seconds(0.5))
                }
                Log.app.notice("Links: \(shelf.items.count, privacy: .public) items after a repeated link")
                try? await Task.sleep(for: .seconds(2.5))
                shelf.debugRender(to: directory.appendingPathComponent("shelf.png"), highlighted: false)
                shelf.debugRender(to: directory.appendingPathComponent("shelf-drop.png"), highlighted: true)

                let list = shelf.debugItemList
                list.mode = .grid
                shelf.expand()
                try? await Task.sleep(for: .seconds(2))
                list.debugSelect([2])
                shelf.debugRender(to: directory.appendingPathComponent("shelf-grid.png"), highlighted: false)
                Log.app.notice("Item grid: \(list.debugSummary, privacy: .public)")
                if let view = shelf.debugShelfView {
                    Log.app.notice("Item grid routing: \(view.debugRoutingSummary, privacy: .public)")
                }

                list.mode = .list
                try? await Task.sleep(for: .seconds(1))
                shelf.debugRender(to: directory.appendingPathComponent("shelf-list.png"), highlighted: false)
                Log.app.notice("Item list: \(list.debugSummary, privacy: .public)")

                list.quickLookSelection(nil)
                try? await Task.sleep(for: .seconds(1.5))
                let preview = QLPreviewPanel.shared()
                let previewed = (preview?.currentPreviewItem as? URL)?.lastPathComponent ?? "none"
                Log.app.notice(
                    "Quick Look: visible=\(preview?.isVisible == true, privacy: .public) controlled=\(preview?.dataSource === list, privacy: .public) key=\(NSApp.keyWindow?.className ?? "none", privacy: .public) item=\(previewed, privacy: .public)"
                )
                list.quickLookSelection(nil)

                list.debugOpenFirstFolder()
                try? await Task.sleep(for: .seconds(1))
                shelf.debugRender(to: directory.appendingPathComponent("shelf-folder.png"), highlighted: false)
                Log.app.notice("Folder: \(list.debugSummary, privacy: .public)")
                list.reset()

                exerciseItemActions(on: shelf)
                try? await Task.sleep(for: .seconds(1))
                shelf.debugRender(to: directory.appendingPathComponent("shelf-list-edited.png"), highlighted: false)
                list.mode = .grid
                shelf.collapse()
                Log.app.notice("Debug snapshots written to \(directory.path, privacy: .public)")
            }
        }

        /// Renames the text item (and tries to rename a user file), then removes one image, logging each
        /// outcome. Exercises the same controller methods the item list calls.
        @MainActor
        private static func exerciseItemActions(on shelf: ShelfController) {
            let list = shelf.debugItemList
            if let text = shelf.items.first(where: { $0.origin == .materialized }) {
                do {
                    try shelf.itemListView(list, renameItemWithID: text.id, to: "Groceries")
                    let renamed = shelf.items.first { $0.id == text.id }?.url.lastPathComponent ?? "missing"
                    Log.app.notice("Rename materialized item: ok -> \(renamed, privacy: .public)")
                } catch {
                    Log.app.error("Rename materialized item failed: \(String(describing: error), privacy: .public)")
                }
            }
            if let userFile = shelf.items.first(where: { $0.origin == .userFile }) {
                do {
                    try shelf.itemListView(list, renameItemWithID: userFile.id, to: "Nope")
                    Log.app.error("Rename user file unexpectedly succeeded")
                } catch {
                    Log.app.notice("Rename user file refused: \(String(describing: error), privacy: .public)")
                }
            }
            if let image = shelf.items.first(where: { $0.url.pathExtension == "png" }) {
                let before = shelf.items.count
                shelf.itemListView(list, removeItemsWithIDs: [image.id])
                let stillOnDisk = FileManager.default.fileExists(atPath: image.url.path)
                Log.app.notice(
                    "Remove: \(before, privacy: .public) -> \(shelf.items.count, privacy: .public) items, file kept: \(stillOnDisk, privacy: .public)"
                )
            }
        }

        private static func sampleFolder(directory: URL) -> URL? {
            let folder = directory.appendingPathComponent("Sample Folder", isDirectory: true)
            try? FileManager.default.removeItem(at: folder)
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try Data(count: 150_000).write(to: folder.appendingPathComponent("Notes.bin"))
                try Data("Hello".utf8).write(to: folder.appendingPathComponent("Readme.txt"))
                return folder
            } catch {
                return nil
            }
        }

        private static func sampleImage(index: Int, directory: URL) -> URL? {
            let palettes: [(NSColor, NSColor)] = [
                (.systemPink, .systemOrange), (.systemBlue, .systemTeal), (.systemGreen, .systemYellow),
                (.systemPurple, .systemIndigo),
            ]
            let size = index.isMultiple(of: 2) ? NSSize(width: 640, height: 420) : NSSize(width: 420, height: 600)
            let image = NSImage(size: size, flipped: false) { rect in
                NSGradient(starting: palettes[index].0, ending: palettes[index].1)?.draw(in: rect, angle: 45)
                let label = "Photo \(index + 1)" as NSString
                label.draw(
                    at: NSPoint(x: 30, y: 30),
                    withAttributes: [.font: NSFont.boldSystemFont(ofSize: 56), .foregroundColor: NSColor.white])
                return true
            }
            guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
                let png = rep.representation(using: .png, properties: [:])
            else { return nil }
            let url = directory.appendingPathComponent("Sample \(index + 1).png")
            return (try? png.write(to: url)) == nil ? nil : url
        }
    }

    extension ShelfController {
        /// Renders the shelf's layer tree over a dark backdrop into a PNG at 2x.
        func debugRender(to url: URL, highlighted: Bool) {
            guard let view = debugShelfView else { return }
            view.debugSetDropHighlight(highlighted)
            view.layoutSubtreeIfNeeded()

            let scale: CGFloat = 2
            let size = view.bounds.size
            guard
                let rep = NSBitmapImageRep(
                    bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                    bytesPerRow: 0, bitsPerPixel: 0),
                let graphicsContext = NSGraphicsContext(bitmapImageRep: rep)
            else { return }

            // Keep `graphicsContext` alive while drawing: its CGContext is only valid for its lifetime.
            let context = graphicsContext.cgContext
            context.scaleBy(x: scale, y: scale)
            context.setFillColor(NSColor(white: 0.12, alpha: 1).cgColor)
            context.addPath(CGPath(roundedRect: view.bounds, cornerWidth: 24, cornerHeight: 24, transform: nil))
            context.fillPath()
            for (sublayer, origin) in view.debugSnapshotLayers {
                context.saveGState()
                context.translateBy(x: origin.x, y: origin.y)
                sublayer.render(in: context)
                context.restoreGState()
            }
            graphicsContext.flushGraphics()
            Log.app.notice(
                "Snapshot \(url.lastPathComponent, privacy: .public): \(view.debugPileSummary, privacy: .public)")
            try? rep.representation(using: .png, properties: [:])?.write(to: url)
            view.debugSetDropHighlight(false)
        }
    }
#endif
