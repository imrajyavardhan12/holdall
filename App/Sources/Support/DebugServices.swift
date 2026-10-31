#if DEBUG
    import AppKit
    import ShelfCore

    /// QA hook, Debug builds only: checks the service this build declares, then sends the service provider what apps
    /// send (text, a link, a file, an image, nothing, a promise) through its `NSMessage`, as AppKit does, and logs
    /// `Service check ok` or `UNEXPECTED` lines (ADR 0017). Covers the rate limit. A real request goes through the
    /// system: `.build/qa/holdall-qa-input service "Add to Holdall Debug Shelf" <file or text>`.
    ///
    ///     open HoldallDebug.app --args -HoldallDebugServices YES
    enum DebugServices {
        static let argumentKey = "HoldallDebugServices"

        @MainActor
        static func performIfRequested(provider: ServiceProvider, coordinator: ShelfCoordinator) {
            guard UserDefaults.standard.bool(forKey: argumentKey) else { return }

            Task { @MainActor in
                checkDeclaration(of: provider)
                let before = Set(coordinator.debugOpenShelves.map(\.id))
                let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(
                    "ServiceCheck-\(UUID().uuidString)")
                try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
                let file = scratch.appendingPathComponent("Service check.txt")
                try? Data("Sent through Services".utf8).write(to: file)
                let promiseSource = PromiseSource()

                @MainActor func send(_ what: String, expecting expected: String, _ fill: (NSPasteboard) -> Void) {
                    let pasteboard = NSPasteboard(name: .init("HoldallServiceCheck-\(UUID().uuidString)"))
                    pasteboard.clearContents()
                    fill(pasteboard)
                    var error: NSString?
                    provider.addToShelf(pasteboard, userData: nil, error: &error)
                    pasteboard.releaseGlobally()
                    // A refusal is reported to the sender; a shelf opened isn't an error.
                    let reported = error.map { "error \"\($0)\"" } ?? "no error"
                    let verdict =
                        (expected.hasPrefix("refused") ? error != nil : error == nil) ? "ok" : "UNEXPECTED"
                    Log.app.notice(
                        "Service check \(verdict, privacy: .public) \(what, privacy: .public): \(reported, privacy: .public), expected \(expected, privacy: .public)"
                    )
                }

                // Refused before the rate limit: these never count against it.
                send("nothing", expecting: "refused") { _ in }
                send("whitespace", expecting: "refused") { $0.setString(" \n ", forType: .string) }
                send("a promise only", expecting: "refused") {
                    $0.writeObjects([NSFilePromiseProvider(fileType: "public.jpeg", delegate: promiseSource)])
                }

                // Five open a shelf, the sixth is refused.
                send("text", expecting: "opened") { $0.setString("Service check: text", forType: .string) }
                send("a link", expecting: "opened") { pasteboard in
                    pasteboard.writeObjects([URL(string: "https://example.com")! as NSURL])
                }
                send("a file", expecting: "opened") { $0.writeObjects([file as NSURL]) }
                send("an image", expecting: "opened") { pasteboard in
                    let image = NSImage(size: NSSize(width: 8, height: 8), flipped: false) { rect in
                        NSColor.systemGreen.setFill()
                        rect.fill()
                        return true
                    }
                    let png = image.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0) }?
                        .representation(using: .png, properties: [:])
                    pasteboard.setData(png, forType: .png)
                }
                send("a promise with text", expecting: "opened") { pasteboard in
                    pasteboard.writeObjects([NSFilePromiseProvider(fileType: "public.jpeg", delegate: promiseSource)])
                    pasteboard.setString("Service check: text beside a promise", forType: .string)
                }
                send("a sixth", expecting: "refused") { $0.setString("Service check: too many", forType: .string) }

                // The link's preview is fetched before it lands.
                try? await Task.sleep(for: .seconds(8))
                let opened = coordinator.debugOpenShelves.filter { !before.contains($0.id) }
                let held = opened.map { shelf in
                    shelf.items.map { item in
                        item.origin == .userFile ? "the file itself" : item.url.pathExtension
                    }.joined(separator: ",")
                }
                let expected = ["txt", "webloc", "the file itself", "png", "txt"]
                Log.app.notice(
                    "Service check \(held == expected ? "ok" : "UNEXPECTED", privacy: .public) shelves opened: \(opened.count, privacy: .public), holding [\(held.joined(separator: "; "), privacy: .public)]"
                )

                for shelf in opened { shelf.close() }
                try? FileManager.default.removeItem(at: scratch)
                Log.app.notice("Service check done")
            }
        }

        /// What `Info.plist` declares: the menu item names this build, the message reaches the provider, nothing comes
        /// back, and what is sent is what a drop takes (files, links, text, images).
        @MainActor
        private static func checkDeclaration(of provider: ServiceProvider) {
            let services = Bundle.main.object(forInfoDictionaryKey: "NSServices") as? [[String: Any]] ?? []
            guard services.count == 1, let service = services.first else {
                Log.app.error("Service check UNEXPECTED: \(services.count, privacy: .public) services declared")
                return
            }
            let name = (service["NSMenuItem"] as? [String: String])?["default"] ?? ""
            let message = service["NSMessage"] as? String ?? ""
            let selector = Selector("\(message):userData:error:")
            let returns = service["NSReturnTypes"] as? [String] ?? ["missing"]
            let fileTypes = service["NSSendFileTypes"] as? [String] ?? []
            let sendTypes = Set(service["NSSendTypes"] as? [String] ?? [])
            // A drop's types, but for files (sent as file types) and promises (never sent).
            let promiseTypes = Set(NSFilePromiseReceiver.readableDraggedTypes)
            let dropTypes = Set(DroppedContent.acceptedTypes.map(\.rawValue)).subtracting(promiseTypes)
                .subtracting([NSPasteboard.PasteboardType.fileURL.rawValue])

            let checks = [
                ("named for this build", name == "Add to Holdall Debug Shelf", name),
                ("message reaches the provider", provider.responds(to: selector), message),
                ("returns nothing", returns.isEmpty, returns.joined(separator: ",")),
                ("sends files and folders", fileTypes == ["public.item"], fileTypes.joined(separator: ",")),
                ("sends what a drop takes", sendTypes == dropTypes, sendTypes.sorted().joined(separator: ",")),
            ]
            for (what, passed, value) in checks {
                Log.app.notice(
                    "Service check \(passed ? "ok" : "UNEXPECTED", privacy: .public) declared \(what, privacy: .public): \(value, privacy: .public)"
                )
            }
        }
    }

    /// Promises a file it never writes: a service's pasteboard isn't a drag, so it is never asked to.
    private final class PromiseSource: NSObject, NSFilePromiseProviderDelegate {
        func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
            "Service check.jpg"
        }

        func filePromiseProvider(
            _ provider: NSFilePromiseProvider, writePromiseTo url: URL,
            completionHandler: @escaping ((any Error)?) -> Void
        ) {
            completionHandler(CocoaError(.featureUnsupported))
        }
    }
#endif
