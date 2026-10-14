#if DEBUG
    import AppKit

    /// QA hook, Debug builds only: opens a shelf filled with sample images and renders it to PNG files
    /// in the app's temporary directory (resting state and drop-highlight state), so UI changes can be
    /// reviewed without screen recording.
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
            pasteboard.writeObjects(samples.map { $0 as NSURL })
            let shelf = coordinator.openShelf(at: CGPoint(x: 400, y: 400))
            shelf.ingest(from: pasteboard)

            // Give Quick Look time to produce thumbnails and animations time to settle.
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                shelf.debugRender(to: directory.appendingPathComponent("shelf.png"), highlighted: false)
                shelf.debugRender(to: directory.appendingPathComponent("shelf-drop.png"), highlighted: true)
                Log.app.notice("Debug snapshots written to \(directory.path, privacy: .public)")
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
