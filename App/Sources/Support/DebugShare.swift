#if DEBUG
    import AppKit
    import ShelfCore

    /// QA hook, Debug builds only: checks the share extension this build carries (ADR 0019), sends the service
    /// provider what the extension sends, on a pasteboard like the extension's, and then shares a file through the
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

                @MainActor func send(_ what: String, expecting expected: String, _ fill: (NSPasteboard) -> Void) {
                    let pasteboard = ServiceProvider.shares.make()
                    defer { pasteboard.releaseGlobally() }
                    pasteboard.clearContents()
                    fill(pasteboard)
                    let outcome = provider.receive(pasteboard).description
                    // Let go of by the app: the system keeps a named pasteboard until someone does. A refusal leaves
                    // only its reason, for the extension to pass on.
                    let left = (pasteboard.types ?? []).map(\.rawValue).filter { !$0.hasPrefix("dyn.") }
                    let refusal = pasteboard.string(forType: ServiceProvider.shares.refusalType)
                    let wanted = expected == "refused" ? [ServiceProvider.shares.refusalType.rawValue] : []
                    let verdict =
                        outcome.hasPrefix(expected) && left == wanted && (refusal != nil) == (expected == "refused")
                        ? "ok" : "UNEXPECTED"
                    Log.app.notice(
                        "Share check \(verdict, privacy: .public) \(what, privacy: .public): \(outcome, privacy: .public), expected \(expected, privacy: .public); left on the pasteboard: [\(left.joined(separator: ","), privacy: .public)], reason \(refusal ?? "none", privacy: .public)"
                    )
                }

                send("nothing", expecting: "refused") { _ in }
                send("a file", expecting: "opened") { $0.writeObjects([file as NSURL]) }
                send("a copied file", expecting: "opened") {
                    _ = SharedFile.write([SharedFile(name: "Copied.txt", data: Data("Copied".utf8))], to: $0)
                }
                send("text", expecting: "opened") { $0.setString("Share check: text", forType: .string) }

                await shareThroughTheExtension(identifier, in: scratch, coordinator: coordinator)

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
                    "the app knows its pasteboards by this ID", identifier == ServiceProvider.shareExtension, identifier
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

        /// The whole way: the system starts the extension with a file, as a Share menu does, twice at once. The files are
        /// in a temporary folder in this app's container, as a photo Photos shares is in Photos', so each opens a shelf
        /// holding a copy of its own.
        @MainActor
        private static func shareThroughTheExtension(
            _ identifier: String, in scratch: URL, coordinator: ShelfCoordinator
        )
            async
        {
            let services = [1, 2].compactMap { _ in NSSharingService(named: NSSharingService.Name(identifier)) }
            guard services.count == 2 else {
                Log.app.notice(
                    "Share check skipped the extension itself: it is turned off (System Settings › General › Login Items & Extensions › Sharing)"
                )
                return
            }
            let before = Set(coordinator.debugOpenShelves.map(\.id))
            let sent = ["First", "Second"].map { Data("\($0), through the Share menu".utf8) }
            for (index, service) in services.enumerated() {
                let file = scratch.appendingPathComponent("Share \(index).txt")
                try? sent[index].write(to: file)
                service.perform(withItems: [file as NSURL])
            }
            var held: [ShelfItem] = []
            for _ in 0..<100 where held.count < sent.count {
                try? await Task.sleep(for: .seconds(0.1))
                held = coordinator.debugOpenShelves.filter { !before.contains($0.id) }.flatMap(\.items)
            }
            let copies = held.filter { $0.origin != .userFile }.compactMap { try? Data(contentsOf: $0.url) }
            let isRight = held.count == sent.count && Set(copies) == Set(sent)
            Log.app.notice(
                "Share check \(isRight ? "ok" : "UNEXPECTED", privacy: .public) two shares at once through the extension: \(held.count, privacy: .public) item(s), \(Set(copies).intersection(sent).count, privacy: .public) of them the right copy, expected 2"
            )
        }
    }
#endif
