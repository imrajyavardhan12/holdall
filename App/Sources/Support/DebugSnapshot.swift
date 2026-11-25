#if DEBUG
    import AppKit
    import QuickLookUI
    import ShelfCore

    /// QA hook, Debug builds only: opens a shelf filled with sample images, a folder and a text item, and
    /// renders it to PNG files in the app's temporary directory (resting, drop-highlight, item grid and
    /// item list) and the settings window's panes, light and dark, so UI changes can be reviewed without screen
    /// recording. It checks that both views can reach an
    /// entry out of view, then renames and removes an item through the shelf's own code paths and logs the outcome.
    ///
    ///     open HoldallDebug.app --args -HoldallDebugSnapshot YES
    ///
    /// Liquid Glass is composited by the window server and does not appear in layer renders; the
    /// snapshot paints a dark backdrop in its place.
    enum DebugSnapshot {
        static let argumentKey = "HoldallDebugSnapshot"

        @MainActor
        static func performIfRequested(
            coordinator: ShelfCoordinator, settings: @autoclosure () -> SettingsWindowController
        ) {
            guard UserDefaults.standard.bool(forKey: argumentKey) else { return }
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
                "Snapshots", isDirectory: true)
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let settings = settings()
            Task { @MainActor in await settings.debugRender(to: directory) }
            renderMenuBarIcon(to: directory.appendingPathComponent("menu-bar-icon.png"))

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
                // A short link and a link already on the shelf (skipped).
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
                // Named and tinted (the glass tint itself doesn't show in layer renders; the caption does).
                shelf.label = ShelfLabel(name: "Invoices", color: .green)
                try? await Task.sleep(for: .seconds(0.5))
                shelf.debugRender(to: directory.appendingPathComponent("shelf-labeled.png"), highlighted: false)
                shelf.label = ShelfLabel()

                let list = shelf.debugItemList
                shelf.expand()
                // After opening, which applies the user's saved choice.
                list.mode = .grid
                try? await Task.sleep(for: .seconds(2))
                list.debugSelect([2])
                shelf.debugRender(to: directory.appendingPathComponent("shelf-grid.png"), highlighted: false)
                Log.app.notice("Item grid: \(list.debugSummary, privacy: .public)")
                if let view = shelf.debugShelfView {
                    Log.app.notice("Item grid routing: \(view.debugRoutingSummary, privacy: .public)")
                }

                // The command palette for a picture (Rename dimmed: it's the user's file), then searched.
                if let picture = list.debugIndex(named: "Sample 4.png") { list.debugSelect([picture]) }
                shelf.showActions()
                if let palette = list.debugPalette {
                    try? await Task.sleep(for: .seconds(0.3))
                    // On the window: the search field's text is drawn by the window's field editor.
                    let window = palette.window
                    let shown = window?.appearance
                    for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                        window?.appearance = NSAppearance(named: appearance)
                        try? await Task.sleep(for: .seconds(0.2))
                        palette.debugRenderView(to: directory.appendingPathComponent("palette-\(name).png"))
                    }
                    palette.debugType("re")
                    palette.debugRenderView(to: directory.appendingPathComponent("palette-search.png"))
                    window?.appearance = shown
                    Log.app.notice("Palette: \(palette.debugTitles.joined(separator: " | "), privacy: .public)")
                }
                list.closeActions()

                list.mode = .list
                try? await Task.sleep(for: .seconds(1))
                shelf.debugRender(to: directory.appendingPathComponent("shelf-list.png"), highlighted: false)
                Log.app.notice("Item list: \(list.debugSummary, privacy: .public)")

                await exerciseQuickLook(on: shelf)

                list.debugOpenFirstFolder()
                try? await Task.sleep(for: .seconds(1))
                shelf.debugRender(to: directory.appendingPathComponent("shelf-folder.png"), highlighted: false)
                Log.app.notice("Folder: \(list.debugSummary, privacy: .public)")

                // A folder longer than the list, in both modes: reaching an entry out of view.
                list.debugOpenFirstFolder()
                for _ in 0..<50 where list.entries.count != manyFiles {
                    try? await Task.sleep(for: .seconds(0.1))
                }
                if list.entries.count != manyFiles {
                    Log.app.error("Scrolling: \(manyFiles, privacy: .public) files not listed in 5 s")
                }
                for mode in [ItemListMode.grid, .list] {
                    list.mode = mode
                    try? await Task.sleep(for: .seconds(0.5))
                    Log.app.notice("Scrolling: \(list.debugCheckScrolling(), privacy: .public)")
                }
                list.reset()

                exerciseItemActions(on: shelf)
                try? await Task.sleep(for: .seconds(1))
                shelf.debugRender(to: directory.appendingPathComponent("shelf-list-edited.png"), highlighted: false)
                list.mode = .grid
                shelf.collapse()
                Log.app.notice("Debug snapshots written to \(directory.path, privacy: .public)")
            }
        }

        /// Opens Quick Look on an image and drives it with real key events through the app's event path:
        /// Down moves the preview to the next item, Space closes it, Escape closes it without collapsing the list.
        /// Also checks that a click on the preview counts as a click on Holdall's own window.
        @MainActor
        private static func exerciseQuickLook(on shelf: ShelfController) async {
            let list = shelf.debugItemList
            guard let index = list.debugIndex(named: "Sample 4.png") else {
                Log.app.error("Quick Look check: sample image missing")
                return
            }
            list.debugSelect([index])
            let shelfWindow = shelf.debugShelfView?.window
            shelfWindow?.makeKey()
            let shelfKeyBefore = shelfWindow?.isKeyWindow == true
            list.quickLookSelection(nil)
            try? await Task.sleep(for: .seconds(1.5))
            let preview = QLPreviewPanel.shared()
            func item() -> String { (preview?.currentPreviewItem as? URL)?.lastPathComponent ?? "none" }
            let opened = item()
            let keyWindow =
                "shelfKeyBefore=\(shelfKeyBefore) shelfKeyAfter=\(shelfWindow?.isKeyWindow == true) previewKey=\(preview?.isKeyWindow == true)"
            let center = NSPoint(x: preview?.frame.midX ?? 0, y: preview?.frame.midY ?? 0)
            let previewIsOwn = ShelfController.isOverOwnWindow(center)
            let desktopIsOwn = ShelfController.isOverOwnWindow(NSPoint(x: 2, y: 2))

            sendKey(125, characters: String(Character(UnicodeScalar(NSDownArrowFunctionKey)!)))
            try? await Task.sleep(for: .seconds(1))
            let afterDown = item()
            sendKey(49, characters: " ")
            try? await Task.sleep(for: .seconds(0.8))
            let closedBySpace = preview?.isVisible == false

            list.quickLookSelection(nil)
            try? await Task.sleep(for: .seconds(1))
            sendKey(53, characters: "\u{1b}")
            try? await Task.sleep(for: .seconds(0.8))
            let listKeyAfterClose = shelfWindow?.isKeyWindow == true
            Log.app.notice(
                "Quick Look: opened=\(opened, privacy: .public) key=\(keyWindow, privacy: .public) down=\(afterDown, privacy: .public) spaceCloses=\(closedBySpace, privacy: .public) escCloses=\(preview?.isVisible == false, privacy: .public) stillExpanded=\(shelf.isExpanded, privacy: .public) listKeyAfterClose=\(listKeyAfterClose, privacy: .public) clickOnPreviewIsOwn=\(previewIsOwn, privacy: .public) clickOnDesktopIsOwn=\(desktopIsOwn, privacy: .public)"
            )
        }

        /// Posts a key press as the system would deliver it: to whichever window is key, through that window.
        @MainActor
        private static func sendKey(_ keyCode: UInt16, characters: String) {
            guard let keyWindow = NSApp.windows.first(where: { $0.isKeyWindow }) else {
                Log.app.error("Quick Look check: no key window")
                return
            }
            guard
                let event = NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: (NSApp.windows.first { $0.isKeyWindow })?.windowNumber ?? 0, context: nil,
                    characters: characters,
                    charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode)
            else { return }
            keyWindow.sendEvent(event)
        }

        /// Logs the quarantine of the files Holdall made (text and link files), renames the text item (and tries
        /// to rename a user file), then removes one image, logging each outcome. Exercises the same controller
        /// methods the item list calls.
        @MainActor
        private static func exerciseItemActions(on shelf: ShelfController) {
            let list = shelf.debugItemList
            // The sandbox quarantines every file Holdall writes; opening them shows no prompt (ADR 0007).
            let quarantine = shelf.items.filter { $0.origin == .materialized }.map { item in
                let agent: String
                do {
                    let properties = try item.url.resourceValues(forKeys: [.quarantinePropertiesKey])
                        .quarantineProperties
                    agent = properties.map { $0["LSQuarantineAgentName"] as? String ?? "unnamed" } ?? "none"
                } catch {
                    agent = "unreadable"
                }
                return "\(item.url.pathExtension)=\(agent)"
            }
            Log.app.notice("Quarantine of files Holdall made: \(quarantine.joined(separator: " "), privacy: .public)")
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

        /// The menu-bar glyph, outlined and filled, on a light and a dark menu bar, at 1x and 3x: as the menu bar
        /// tints a template image.
        @MainActor
        private static func renderMenuBarIcon(to url: URL) {
            let sheet = NSImage(size: NSSize(width: 260, height: 120), flipped: false) { _ in
                for (row, (bar, ink)) in [
                    (NSColor(white: 0.93, alpha: 1), NSColor.black), (.init(white: 0.16, alpha: 1), .white),
                ]
                .enumerated() {
                    let y = CGFloat(row) * 60
                    bar.setFill()
                    NSRect(x: 0, y: y, width: 260, height: 60).fill()
                    for (column, open) in [false, true].enumerated() {
                        let glyph = tinted(MenuBarIcon.image(shelvesOpen: open), ink)
                        let x = CGFloat(column) * 130
                        glyph.draw(in: NSRect(x: x + 10, y: y + 21, width: 18, height: 18))
                        glyph.draw(in: NSRect(x: x + 44, y: y + 3, width: 54, height: 54))
                    }
                }
                return true
            }
            guard let tiff = sheet.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return }
            try? rep.representation(using: .png, properties: [:])?.write(to: url)
            Log.app.notice("Snapshot \(url.lastPathComponent, privacy: .public): outlined and filled glyphs")
        }

        private static func tinted(_ template: NSImage, _ ink: NSColor) -> NSImage {
            NSImage(size: template.size, flipped: false) { rect in
                template.draw(in: rect)
                ink.set()
                rect.fill(using: .sourceAtop)
                return true
            }
        }

        /// Files in the sample folder's subfolder: more than the list shows at once, in either mode.
        private static let manyFiles = 40

        private static func sampleFolder(directory: URL) -> URL? {
            let folder = directory.appendingPathComponent("Sample Folder", isDirectory: true)
            try? FileManager.default.removeItem(at: folder)
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try Data(count: 150_000).write(to: folder.appendingPathComponent("Notes.bin"))
                try Data("Hello".utf8).write(to: folder.appendingPathComponent("Readme.txt"))
                let many = folder.appendingPathComponent("Many Files", isDirectory: true)
                try FileManager.default.createDirectory(at: many, withIntermediateDirectories: true)
                for number in 1...manyFiles {
                    try Data("\(number)".utf8).write(to: many.appendingPathComponent("File \(number).txt"))
                }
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

    extension NSView {
        /// Draws the view as AppKit does into a PNG at 2x, over the window background. Vibrancy doesn't show.
        func debugRenderView(to url: URL) {
            layoutSubtreeIfNeeded()
            guard let drawn = bitmapImageRepForCachingDisplay(in: bounds) else { return }
            cacheDisplay(in: bounds, to: drawn)
            let size = NSSize(width: drawn.pixelsWide, height: drawn.pixelsHigh)
            guard
                let rep = NSBitmapImageRep(
                    bitmapDataPlanes: nil, pixelsWide: drawn.pixelsWide, pixelsHigh: drawn.pixelsHigh,
                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                    bytesPerRow: 0, bitsPerPixel: 0),
                let context = NSGraphicsContext(bitmapImageRep: rep)
            else { return }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            effectiveAppearance.performAsCurrentDrawingAppearance {
                NSColor.windowBackgroundColor.setFill()
                NSRect(origin: .zero, size: size).fill()
            }
            drawn.draw(in: NSRect(origin: .zero, size: size))
            NSGraphicsContext.restoreGraphicsState()
            try? rep.representation(using: .png, properties: [:])?.write(to: url)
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
