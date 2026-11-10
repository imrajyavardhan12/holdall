#if DEBUG
    import AppKit
    import ShelfCore

    /// QA hook, Debug builds only: takes a shelf through pinning the way the shelf's menu and the menu bar do, and
    /// logs what the pinned shelves hold at each step (ADR 0010).
    ///
    ///     open HoldallDebug.app --args -HoldallDebugPin YES
    enum DebugPin {
        static let argumentKey = "HoldallDebugPin"

        @MainActor
        static func performIfRequested(coordinator: ShelfCoordinator) {
            guard UserDefaults.standard.bool(forKey: argumentKey), let screen = NSScreen.main else { return }
            let visible = screen.visibleFrame
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("Pin check.txt")
            try? Data("Pin check\n".utf8).write(to: file)

            Task { @MainActor in
                // Pinned shelves left by an earlier check would muddle this one.
                for (shelf, _) in coordinator.pinnedShelves ?? [] {
                    coordinator.showPinned(id: shelf.id)
                }
                for shelf in coordinator.debugOpenShelves where shelf.isPinned {
                    shelf.onPinChange?(shelf, false)
                    shelf.close()
                }

                @MainActor func report(_ step: String) {
                    let pinned = (coordinator.pinnedShelves ?? []).map { shelf, isOpen in
                        let place = shelf.placement.map {
                            "\(Int($0.x)),\(Int($0.y)),\($0.dockedEdge?.rawValue ?? "-")"
                        }
                        return
                            "\(shelf.label.name ?? "unnamed")/\(shelf.label.color?.rawValue ?? "none") items=\(shelf.items.count) saved=\(shelf.isOpen ? "open" : "hidden") showing=\(isOpen) at=\(place ?? "-")"
                    }
                    let state = pinned.isEmpty ? "none pinned" : pinned.joined(separator: "; ")
                    Log.app.notice("Pin check \(step, privacy: .public): \(state, privacy: .public)")
                }

                let shelf = coordinator.openShelf(at: CGPoint(x: visible.midX, y: visible.midY))
                let pasteboard = NSPasteboard(name: .init("Holdall.DebugPin"))
                pasteboard.clearContents()
                pasteboard.writeObjects([file as NSURL])
                shelf.ingest(from: pasteboard)
                try? await Task.sleep(for: .seconds(0.5))

                shelf.onPinChange?(shelf, true)
                report("pinned (Pin Check.txt on it)")
                shelf.label = ShelfLabel(name: "Pin Check", color: .blue)
                // Changes are saved together, once the current burst is over.
                try? await Task.sleep(for: .seconds(0.2))
                report("named and colored (Pin Check/blue)")
                // Docked to the left edge.
                guard let view = shelf.debugShelfView else { return }
                var time = ProcessInfo.processInfo.systemUptime
                shelf.shelfViewDidBeginMoving(view, time: time)
                let past = visible.minX - ShelfController.size.width / 2 - (view.window?.frame.minX ?? 0)
                for step in 1...30 {
                    time += 1.0 / 60
                    shelf.shelfView(view, didMoveBy: CGVector(dx: past * Double(step) / 30, dy: 0), time: time)
                }
                shelf.shelfView(view, didEndMovingAt: time + 0.2, freely: false)
                try? await Task.sleep(for: .seconds(0.5))
                report("docked (at=…,left)")

                shelf.close()
                try? await Task.sleep(for: .seconds(0.5))
                report("closed (saved=hidden showing=false, still pinned)")

                coordinator.showPinned(id: shelf.id)
                try? await Task.sleep(for: .seconds(0.5))
                let shown = coordinator.debugOpenShelves.first { $0.id == shelf.id }
                Log.app.notice(
                    "Pin check shown again: items=\(shown?.items.count ?? -1, privacy: .public) name=\(shown?.label.name ?? "-", privacy: .public) \(shown?.debugDockState ?? "-", privacy: .public)"
                )
                report("shown from the menu (saved=open showing=true)")

                // Its items moved away (a drag out to Finder that moves): it stays, empty.
                if let shown, let shownView = shown.debugShelfView {
                    shown.shelfView(shownView, didEndDraggingItemsWithIDs: Set(shown.items.map(\.id)), operation: .move)
                }
                try? await Task.sleep(for: .seconds(0.5))
                report("items moved away (items=0 showing=true)")

                coordinator.closeAll(quitting: true)
                try? await Task.sleep(for: .seconds(0.5))
                report("quitting (saved=open, to show at launch)")
                coordinator.reopenPinnedShelves()
                try? await Task.sleep(for: .seconds(0.5))
                report("launched again (showing=true)")

                if let again = coordinator.debugOpenShelves.first(where: { $0.id == shelf.id }) {
                    again.onPinChange?(again, false)
                    again.close()
                }
                try? await Task.sleep(for: .seconds(0.5))
                report("unpinned and closed (none pinned)")
                Log.app.notice(
                    "Pin check recent: \(coordinator.recentShelves.first?.label?.name ?? "none", privacy: .public) (an unpinned shelf goes to Recent with its name; empty ones aren't kept)"
                )
                Log.app.notice("Pin check done")
            }
        }
    }
#endif
