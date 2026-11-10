#if DEBUG
    import Activation
    import AppKit
    import ShelfCore

    /// QA hook, Debug builds only: opens shelves with "where you last left one" chosen, through the coordinator and
    /// the drag trigger handler, and logs where each opens; then ignores the app in front and logs that a drag from
    /// it opens nothing (ADR 0013). Restores the settings it changed.
    ///
    ///     open HoldallDebug.app --args -HoldallDebugPlacement YES
    enum DebugPlacement {
        static let argumentKey = "HoldallDebugPlacement"

        @MainActor
        static func performIfRequested(
            coordinator: ShelfCoordinator, preferences: Preferences,
            trigger: @escaping (DragActivationMonitor.Reason, CGPoint) -> Void
        ) {
            guard UserDefaults.standard.bool(forKey: argumentKey), let screen = NSScreen.main else { return }
            let visible = screen.visibleFrame
            let saved = (preferences.newShelfLocation, preferences.lastShelfPlace, preferences.ignoredApps)

            Task { @MainActor in
                coordinator.closeAll()
                preferences.newShelfLocation = .lastPlace
                preferences.lastShelfPlace = nil
                try? await Task.sleep(for: .seconds(0.5))

                @MainActor func origin(_ shelf: ShelfController?) -> String {
                    shelf.map { "\(Int($0.placement.x)),\(Int($0.placement.y))" } ?? "none"
                }
                @MainActor func newest() -> ShelfController? { coordinator.debugOpenShelves.last }
                @MainActor func report(_ step: String, _ shelf: ShelfController?) {
                    let place = preferences.lastShelfPlace.map { "\(Int($0.origin.x)),\(Int($0.origin.y))" } ?? "none"
                    Log.app.notice(
                        "Placement check \(step, privacy: .public): at=\(origin(shelf), privacy: .public) lastPlace=\(place, privacy: .public) open=\(coordinator.debugOpenShelves.count, privacy: .public)"
                    )
                }

                let pointer = NSEvent.mouseLocation
                let first = coordinator.openShelf()
                report(
                    "nothing left anywhere yet (under the pointer, \(Int(pointer.x - 90)),\(Int(pointer.y - 90)) on screen)",
                    first)

                // Moved by hand to a spot and left there.
                let target = CGPoint(x: visible.minX + 200, y: visible.minY + 150)
                guard let view = first.debugShelfView else { return }
                DebugDock.move(
                    first, view, by: CGVector(dx: target.x - first.placement.x, dy: target.y - first.placement.y),
                    seconds: 0.5)
                try? await Task.sleep(for: .seconds(0.8))
                report("moved and left (at=lastPlace=\(Int(target.x)),\(Int(target.y)))", first)
                first.close()
                try? await Task.sleep(for: .seconds(0.5))

                let second = coordinator.openShelf()
                report("opened again (at the last place)", second)
                let third = coordinator.openShelf()
                report("another while it shows (24 right, 24 down)", third)

                trigger(.shake, CGPoint(x: visible.midX, y: visible.midY))
                report(
                    "shaken during a drag (under the pointer, \(Int(visible.midX - 90)),\(Int(visible.midY - 90)))",
                    newest())

                // Docked: not a place a new shelf opens.
                if let shelf = newest(), let view = shelf.debugShelfView {
                    DebugDock.move(
                        shelf, view, by: CGVector(dx: visible.minX - 90 - shelf.placement.x, dy: 0), seconds: 0.5)
                    try? await Task.sleep(for: .seconds(0.8))
                    report("docked (\(shelf.debugDockState), lastPlace unchanged)", shelf)
                }

                // Ignored: a drag from the app in front opens nothing; ⌃⌥⌘N still does.
                let front = NSWorkspace.shared.frontmostApplication
                var ignored = preferences.ignoredApps
                ignored.add(
                    IgnoredApps.App(
                        bundleID: front?.bundleIdentifier ?? "-", name: front?.localizedName ?? "the app in front"))
                preferences.ignoredApps = ignored
                let before = coordinator.debugOpenShelves.count
                trigger(.shake, CGPoint(x: visible.midX, y: visible.midY))
                trigger(.modifierKey, CGPoint(x: visible.midX, y: visible.midY))
                Log.app.notice(
                    "Placement check dragging from ignored \(front?.bundleIdentifier ?? "-", privacy: .public): shelves \(before, privacy: .public) -> \(coordinator.debugOpenShelves.count, privacy: .public) (unchanged)"
                )
                coordinator.openShelf()
                Log.app.notice(
                    "Placement check a new shelf from the menu, still: shelves -> \(coordinator.debugOpenShelves.count, privacy: .public) (\(before + 1, privacy: .public))"
                )
                ignored.remove(bundleID: front?.bundleIdentifier ?? "-")
                preferences.ignoredApps = ignored
                trigger(.shake, CGPoint(x: visible.midX, y: visible.midY))
                Log.app.notice(
                    "Placement check no longer ignored: shelves -> \(coordinator.debugOpenShelves.count, privacy: .public) (\(before + 2, privacy: .public))"
                )

                (preferences.newShelfLocation, preferences.lastShelfPlace, preferences.ignoredApps) = saved
                coordinator.closeAll()
                Log.app.notice("Placement check done")
            }
        }
    }
#endif
