#if DEBUG
    import AppKit

    /// QA hook, Debug builds only: logs each notch drop target and renders its open drop zone to PNG files in the
    /// app's temporary directory (ADR 0015). With `open`, it leaves the zones open, so a drag can be aimed at the part
    /// below the menu bar as well as at the notch.
    ///
    ///     open HoldallDebug.app --args -HoldallDebugNotch YES
    enum DebugNotch {
        static let argumentKey = "HoldallDebugNotch"

        @MainActor
        static func performIfRequested(target: NotchDropTarget) {
            guard let value = UserDefaults.standard.string(forKey: argumentKey) else { return }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(0.5))
                let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
                    "Snapshots", isDirectory: true)
                try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                for (index, panel) in target.debugPanels.enumerated() {
                    panel.setOpen(true)
                    try? await Task.sleep(for: .seconds(0.5))
                    let frame = panel.frame
                    Log.app.notice(
                        "Notch check panel \(index, privacy: .public): notch=\(Int(panel.notch.minX), privacy: .public),\(Int(panel.notch.minY), privacy: .public) open=\(Int(frame.minX), privacy: .public),\(Int(frame.minY), privacy: .public) \(Int(frame.width), privacy: .public)x\(Int(frame.height), privacy: .public) level=\(panel.level.rawValue, privacy: .public)"
                    )
                    render(panel.debugDropView, to: directory.appendingPathComponent("notch-drop-zone.png"))
                    panel.debugDropView.isTargeted = true
                    render(panel.debugDropView, to: directory.appendingPathComponent("notch-drop-zone-targeted.png"))
                    panel.debugDropView.isTargeted = false
                    if value != "open" { panel.setOpen(false) }
                }
                if target.debugPanels.isEmpty {
                    Log.app.notice("Notch check: no display with a notch")
                }
                Log.app.notice("Notch check done")
            }
        }

        /// As on screen: over a desktop, a translucent menu bar and the notch itself, with room round it.
        @MainActor
        private static func render(_ view: NSView, to url: URL) {
            let size = view.bounds.size
            let menuBar: CGFloat = 32
            let notchWidth: CGFloat = 179
            let sheet = NSImage(size: NSSize(width: size.width + 160, height: size.height + 70), flipped: false) {
                rect in
                NSGradient(
                    starting: NSColor(srgbRed: 0.34, green: 0.42, blue: 0.62, alpha: 1),
                    ending: NSColor(srgbRed: 0.62, green: 0.46, blue: 0.58, alpha: 1))?.draw(in: rect, angle: -60)
                NSColor(white: 1, alpha: 0.72).setFill()
                NSRect(x: 0, y: rect.maxY - menuBar, width: rect.width, height: menuBar).fill()
                NSColor.black.setFill()
                NSBezierPath(
                    roundedRect: NSRect(
                        x: rect.midX - notchWidth / 2, y: rect.maxY - menuBar, width: notchWidth, height: menuBar + 8),
                    xRadius: 8, yRadius: 8
                ).fill()
                // The view draws everything itself (it has no subviews), straight onto the sheet.
                NSGraphicsContext.saveGraphicsState()
                let transform = NSAffineTransform()
                transform.translateX(by: rect.midX - size.width / 2, yBy: rect.maxY - size.height)
                transform.concat()
                view.draw(view.bounds)
                NSGraphicsContext.restoreGraphicsState()
                return true
            }
            guard let tiff = sheet.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return }
            try? rep.representation(using: .png, properties: [:])?.write(to: url)
            Log.app.notice("Snapshot \(url.lastPathComponent, privacy: .public)")
        }
    }
#endif
