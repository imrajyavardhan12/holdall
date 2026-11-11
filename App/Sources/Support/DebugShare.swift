#if DEBUG
    import AppKit
    import ShelfCore

    /// QA hook, Debug builds only: checks the share extension this build carries (ADR 0019), sends the service
    /// provider what the extension sends, on the extension's pasteboard, and then shares a file through the
    /// extension itself, as an app's Share menu does. Logs `Share check ok` or `UNEXPECTED` lines.
    ///
    ///     open HoldallDebug.app --args -HoldallDebugShare YES
    ///
    /// macOS lists a new share extension turned off. Until "Holdall Debug" is ticked in System Settings › General ›
    /// Login Items & Extensions › Sharing, the last step can't run, and says so with a `Share check skipped` line.
    enum DebugShare {
        static let argumentKey = "HoldallDebugShare"

        @MainActor
        static func performIfRequested(provider: ServiceProvider, coordinator: ShelfCoordinator) {
            guard UserDefaults.standard.bool(forKey: argumentKey) else { return }

            Task { @MainActor in
                let identifier = checkDeclaration()
                let before = Set(coordinator.debugOpenShelves.map(\.id))
                let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(
                    "ShareCheck-\(UUID().uuidString)")
                try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
                let file = scratch.appendingPathComponent("Share check.txt")
                try? Data("Sent through the Share menu".utf8).write(to: file)
                let pasteboard = NSPasteboard(name: ServiceProvider.sharePasteboard)

                @MainActor func send(_ what: String, expecting expected: String, _ fill: (NSPasteboard) -> Void) {
                    pasteboard.clearContents()
                    fill(pasteboard)
                    let outcome = provider.receive(pasteboard).description
                    // Emptied by the app: the system keeps a named pasteboard until someone does. A refusal leaves
                    // only its reason, for the extension to pass on.
                    let left = (pasteboard.types ?? []).map(\.rawValue).filter { !$0.hasPrefix("dyn.") }
                    let refusal = pasteboard.string(forType: ServiceProvider.shareRefusalType)
                    let wanted = expected == "refused" ? [ServiceProvider.shareRefusalType.rawValue] : []
                    let verdict =
                        outcome.hasPrefix(expected) && left == wanted && (refusal != nil) == (expected == "refused")
                        ? "ok" : "UNEXPECTED"
                    Log.app.notice(
                        "Share check \(verdict, privacy: .public) \(what, privacy: .public): \(outcome, privacy: .public), expected \(expected, privacy: .public); left on the pasteboard: [\(left.joined(separator: ","), privacy: .public)], reason \(refusal ?? "none", privacy: .public)"
                    )
                }

                send("nothing", expecting: "refused") { _ in }
                send("a file", expecting: "opened") { $0.writeObjects([file as NSURL]) }
                send("text", expecting: "opened") { $0.setString("Share check: text", forType: .string) }

                pasteboard.clearContents()

                await shareThroughTheExtension(identifier, file: file, coordinator: coordinator)

                let opened = coordinator.debugOpenShelves.filter { !before.contains($0.id) }
                for shelf in opened { shelf.close() }
                try? FileManager.default.removeItem(at: scratch)
                Log.app.notice("Share check done")
            }
        }

        /// The extension inside this build: it is there, named for this build, a share extension, and it names this
        /// app and the service this app declares. Returns its bundle ID.
        @MainActor
        private static func checkDeclaration() -> String {
            let appex = Bundle.main.builtInPlugInsURL?.appendingPathComponent("HoldallShare.appex")
            guard let appex, let bundle = Bundle(url: appex), let info = bundle.infoDictionary else {
                Log.app.error("Share check UNEXPECTED: no share extension in this build")
                return ""
            }
            let app = Bundle.main.bundleIdentifier ?? ""
            let services = Bundle.main.object(forInfoDictionaryKey: "NSServices") as? [[String: Any]] ?? []
            let service = (services.first?["NSMenuItem"] as? [String: String])?["default"] ?? "missing"
            let identifier = bundle.bundleIdentifier ?? ""
            let point = (info["NSExtension"] as? [String: Any])?["NSExtensionPointIdentifier"] as? String ?? ""
            let sent = info["HoldallServiceName"] as? String ?? ""
            let named = info["HoldallAppIdentifier"] as? String ?? ""
            let title = info["CFBundleDisplayName"] as? String ?? ""
            let checks = [
                ("its ID follows the app's", identifier == "\(app).Share", identifier),
                (
                    "its pasteboard is the one the app empties", identifier == ServiceProvider.sharePasteboard.rawValue,
                    identifier
                ),
                ("a share extension", point == "com.apple.share-services", point),
                ("named for this build", title == "Holdall Debug", title),
                ("names this app", named == app, named),
                ("sends the service this app declares", sent == service, sent),
            ]
            for (what, passed, value) in checks {
                Log.app.notice(
                    "Share check \(passed ? "ok" : "UNEXPECTED", privacy: .public) extension \(what, privacy: .public): \(value, privacy: .public)"
                )
            }
            return identifier
        }

        /// The whole way: the system starts the extension with a file, as a Share menu does, and a shelf holding the
        /// file itself opens.
        @MainActor
        private static func shareThroughTheExtension(_ identifier: String, file: URL, coordinator: ShelfCoordinator)
            async
        {
            guard let service = NSSharingService(named: NSSharingService.Name(identifier)) else {
                Log.app.notice(
                    "Share check skipped the extension itself: it is turned off (System Settings › General › Login Items & Extensions › Sharing)"
                )
                return
            }
            let before = Set(coordinator.debugOpenShelves.map(\.id))
            service.perform(withItems: [file as NSURL])
            var held = "no shelf"
            for _ in 0..<100 {
                try? await Task.sleep(for: .seconds(0.1))
                guard let shelf = coordinator.debugOpenShelves.first(where: { !before.contains($0.id) }) else {
                    continue
                }
                held = shelf.items.map { $0.origin == .userFile ? "the file itself" : $0.url.pathExtension }
                    .joined(separator: ",")
                break
            }
            Log.app.notice(
                "Share check \(held == "the file itself" ? "ok" : "UNEXPECTED", privacy: .public) through the extension: a shelf holding \(held, privacy: .public), expected the file itself"
            )
        }
    }
#endif
