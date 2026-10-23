#if DEBUG
    import AppKit

    /// QA hook, Debug builds only: opens a shelf and drops a link or text into it at launch, so the
    /// ingestion pipeline can be exercised end to end without simulating a mouse drag.
    ///
    ///     open HoldallDebug.app --args -HoldallDebugDrop "https://example.com"
    ///
    /// `@drag` drops whatever the last real drag carried (the system drag pasteboard keeps it), so a
    /// browser's drag can be replayed exactly.
    enum DebugDrop {
        static let argumentKey = "HoldallDebugDrop"

        @MainActor
        static func performIfRequested(coordinator: ShelfCoordinator) {
            guard let value = UserDefaults.standard.string(forKey: argumentKey) else { return }
            if value == "@drag" {
                let accepted = coordinator.openShelf().ingest(from: NSPasteboard(name: .drag))
                Log.app.notice("Debug drop of the last drag accepted: \(accepted, privacy: .public)")
                return
            }
            let pasteboard = NSPasteboard(name: .init("Holdall.DebugDrop"))
            pasteboard.clearContents()
            if let url = URL(string: value), ["http", "https"].contains(url.scheme?.lowercased()) {
                pasteboard.writeObjects([url as NSURL])
            } else {
                pasteboard.setString(value, forType: .string)
            }
            let accepted = coordinator.openShelf().ingest(from: pasteboard)
            Log.app.notice("Debug drop accepted: \(accepted, privacy: .public)")
        }
    }
#endif
