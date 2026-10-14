#if DEBUG
    import AppKit

    /// QA hook, Debug builds only: opens a shelf and drops a link or text into it at launch, so the
    /// ingestion pipeline can be exercised end to end without simulating a mouse drag.
    ///
    ///     open Holdall.app --args -HoldallDebugDrop "https://example.com"
    enum DebugDrop {
        static let argumentKey = "HoldallDebugDrop"

        @MainActor
        static func performIfRequested(coordinator: ShelfCoordinator) {
            guard let value = UserDefaults.standard.string(forKey: argumentKey) else { return }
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
