#if DEBUG
    import AppKit
    import ShelfCore

    /// QA hook, Debug builds only: moves a shelf through the same handlers a drag by the user calls, with
    /// pointer movement and times made up on the way, and logs where it ends up (ADR 0009). Real input can't be
    /// sent without Accessibility for the terminal; this checks everything after the mouse events.
    ///
    ///     open HoldallDebug.app --args -HoldallDebugDock YES
    enum DebugDock {
        static let argumentKey = "HoldallDebugDock"

        @MainActor
        static func performIfRequested(coordinator: ShelfCoordinator) {
            guard UserDefaults.standard.bool(forKey: argumentKey), let screen = NSScreen.main else { return }
            let visible = screen.visibleFrame
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("Dock check.txt")
            try? Data("Dock check\n".utf8).write(to: file)
            let shelf = coordinator.openShelf(at: CGPoint(x: visible.midX, y: visible.midY))
            let pasteboard = NSPasteboard(name: .init("Holdall.DebugDock"))
            pasteboard.clearContents()
            pasteboard.writeObjects([file as NSURL])
            shelf.ingest(from: pasteboard)

            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1))
                guard let view = shelf.debugShelfView, let panel = view.window else { return }
                let width = panel.frame.width
                @MainActor func report(_ step: String) async {
                    // Past the slide animations and the reveal and retract delays.
                    try? await Task.sleep(for: .seconds(0.8))
                    let frame = panel.frame
                    let state =
                        "\(shelf.debugDockState) x=\(Int(frame.minX)) y=\(Int(frame.minY)) alpha=\(panel.alphaValue)"
                    Log.app.notice("Dock check \(step, privacy: .public): \(state, privacy: .public)")
                }

                // Past the left edge by half the shelf, then held still before letting go.
                move(shelf, view, by: CGVector(dx: visible.minX - width / 2 - panel.frame.minX, dy: 0), seconds: 0.5)
                await report("half past the left edge (docked=left, x=\(Int(visible.minX - width * 0.84)))")
                view.debugSetHovered(true)
                await report("pointed at (revealed, x=\(Int(visible.minX)))")
                view.debugSetHovered(false)
                await report("left alone (tucked in again)")
                view.debugSetDropHighlight(true)
                await report("dragged over (revealed)")
                view.debugSetDropHighlight(false)
                await report("drag gone (tucked in again)")
                view.debugSetHovered(true)
                try? await Task.sleep(for: .seconds(0.5))
                move(shelf, view, by: CGVector(dx: 0, dy: -100), seconds: 0.5)
                view.debugSetHovered(false)
                await report("slid out, moved down along the edge (docked=left, y=\(Int(visible.midY - 190)))")

                // Out to the middle again: undocked.
                view.debugSetHovered(true)
                try? await Task.sleep(for: .seconds(0.5))
                move(shelf, view, by: CGVector(dx: visible.midX - panel.frame.midX, dy: 0), seconds: 0.5)
                view.debugSetHovered(false)
                await report("moved back out (undocked)")

                // Thrown at the right edge, just reaching past it.
                let toRight = visible.maxX - panel.frame.maxX + width * 0.1
                move(shelf, view, by: CGVector(dx: toRight, dy: 0), seconds: 0.15, flung: true)
                await report("flung 10% past the right edge (docked=right, x=\(Int(visible.maxX - width * 0.16)))")
                view.debugSetHovered(true)
                try? await Task.sleep(for: .seconds(0.5))
                move(shelf, view, by: CGVector(dx: visible.midX - panel.frame.midX, dy: 0), seconds: 0.5)
                view.debugSetHovered(false)
                await report("moved back out (undocked)")

                // Partly off the bottom: pulled back.
                move(shelf, view, by: CGVector(dx: 0, dy: visible.minY - panel.frame.minY - 60), seconds: 0.5)
                await report("left partly off the bottom (undocked, y=\(Int(visible.minY)))")

                // Command held on release: stays where it was left.
                move(
                    shelf, view, by: CGVector(dx: visible.minX - width / 2 - panel.frame.minX, dy: 0), seconds: 0.5,
                    freely: true)
                await report("half past the left edge with Command (undocked, x=\(Int(visible.minX - width / 2)))")
                move(shelf, view, by: CGVector(dx: visible.midX - panel.frame.midX, dy: 0), seconds: 0.5)

                // With its list open: only pulled back.
                shelf.expand()
                try? await Task.sleep(for: .seconds(0.5))
                move(
                    shelf, view, by: CGVector(dx: visible.minX - panel.frame.width / 2 - panel.frame.minX, dy: 0),
                    seconds: 0.5)
                await report("list open, half past the left edge (undocked, x=\(Int(visible.minX)))")
                shelf.collapse()
                try? await Task.sleep(for: .seconds(0.5))

                // Docking turned off in Settings (ADR 0012): a docked shelf slides out and stays, and none docks.
                move(shelf, view, by: CGVector(dx: visible.minX - width / 2 - panel.frame.minX, dy: 0), seconds: 0.5)
                await report("half past the left edge again (docked=left)")
                coordinator.docksShelves = false
                await report("docking turned off (undocked, x=\(Int(visible.minX)))")
                move(
                    shelf, view, by: CGVector(dx: visible.maxX - panel.frame.maxX + width * 0.1, dy: 0), seconds: 0.15,
                    flung: true)
                await report("flung past the right edge, docking off (undocked, x=\(Int(visible.maxX - width)))")
                coordinator.docksShelves = true
                Log.app.notice("Dock check done")
            }
        }

        /// Moves the shelf by `offset` over `seconds`, in 60 steps a second, as the pointer's own movement would
        /// (past the edge of the screen too), then lets go: at once if `flung`, otherwise after 0.2 s still.
        @MainActor
        static func move(
            _ shelf: ShelfController, _ view: ShelfView, by offset: CGVector, seconds: Double, flung: Bool = false,
            freely: Bool = false
        ) {
            var time = ProcessInfo.processInfo.systemUptime
            shelf.shelfViewDidBeginMoving(view, time: time)
            let steps = max(1, Int(seconds * 60))
            for step in 1...steps {
                time += seconds / Double(steps)
                let t = Double(step) / Double(steps)
                shelf.shelfView(view, didMoveBy: CGVector(dx: offset.dx * t, dy: offset.dy * t), time: time)
            }
            shelf.shelfView(view, didEndMovingAt: time + (flung ? 0.005 : 0.2), freely: freely)
        }
    }
#endif
