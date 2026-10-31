#if DEBUG
    import AppKit
    import ShelfCore

    /// QA hook, Debug builds only: sends the link receiver good and bad `holdall-debug://` links and logs `Link check`
    /// lines: what became of each, and what the shelves hold after (ADR 0016). Covers refusals, adding to a hidden
    /// pinned shelf, the rate limit and the setting. Real links go through Launch Services:
    /// `open "holdall-debug://add?text=Hello"`.
    ///
    ///     open HoldallDebug.app --args -HoldallDebugLinks YES
    enum DebugLinks {
        static let argumentKey = "HoldallDebugLinks"
        private static let shelfName = "Link Check"

        @MainActor
        static func performIfRequested(receiver: LinkReceiver, coordinator: ShelfCoordinator, preferences: Preferences)
        {
            guard UserDefaults.standard.bool(forKey: argumentKey), let scheme = LinkReceiver.scheme,
                let screen = NSScreen.main
            else { return }
            let visible = screen.visibleFrame

            Task { @MainActor in
                // A pinned shelf left by an earlier check would muddle this one.
                for (shelf, _) in coordinator.pinnedShelves ?? [] where shelf.label.name == shelfName {
                    coordinator.showPinned(id: shelf.id)
                }
                try? await Task.sleep(for: .seconds(0.5))
                for shelf in coordinator.debugOpenShelves where shelf.label.name == shelfName {
                    shelf.onPinChange?(shelf, false)
                    shelf.close()
                }
                let before = Set(coordinator.debugOpenShelves.map(\.id))

                // A pinned shelf, hidden, for links to add to.
                let pinned = coordinator.openShelf(at: CGPoint(x: visible.midX, y: visible.midY))
                pinned.onPinChange?(pinned, true)
                pinned.label = ShelfLabel(name: shelfName, color: .green)
                try? await Task.sleep(for: .seconds(0.3))
                pinned.close()
                try? await Task.sleep(for: .seconds(0.3))

                @MainActor func send(_ link: String, expecting expected: String) {
                    guard let url = URL(string: link) else {
                        Log.app.error("Link check: not a URL: \(link, privacy: .public)")
                        return
                    }
                    let outcome = receiver.receive(url).description
                    let verdict = outcome.hasPrefix(expected) ? "ok" : "UNEXPECTED"
                    Log.app.notice(
                        "Link check \(verdict, privacy: .public) \(link.prefix(120), privacy: .public): \(outcome, privacy: .public)"
                    )
                }

                @MainActor func report(_ step: String) {
                    let opened = coordinator.debugOpenShelves.filter { !before.contains($0.id) }
                    let shelves = opened.map { shelf in
                        "\(shelf.label.name ?? "unnamed")\(shelf.isPinned ? "/pinned" : "") items=\(shelf.items.count)"
                    }
                    Log.app.notice(
                        "Link check state \(step, privacy: .public): \(opened.count, privacy: .public) shelf(s) opened [\(shelves.joined(separator: "; "), privacy: .public)]"
                    )
                }

                // Refused before the rate limit: these never count against it.
                send("https://example.com", expecting: "refused: not this app's scheme")
                send("\(scheme)://close", expecting: "refused: unknown command")
                send("\(scheme)://add?text=a&text=b", expecting: "refused: parameter text given more than once")
                send("\(scheme)://add?url=file:///etc/hosts", expecting: "refused: not a web link")
                send("\(scheme)://add/Users/Shared/file.txt", expecting: "refused: malformed link")
                send("\(scheme)://add?text=a&url=https://example.com", expecting: "refused: both text and links")
                send(
                    "\(scheme)://add?text=x&shelf=link%20check",
                    expecting: "refused: adding to a pinned shelf takes its id")
                report("after refusals (0 opened)")

                // Five carried out, as far as the rate limit goes. Naming a shelf that isn't there doesn't count.
                send("\(scheme)://new", expecting: "carried out new")
                send("\(scheme)://add?text=Link%20check%3A%20new%20shelf", expecting: "carried out add text")
                send(
                    "\(scheme)://add?text=Link%20check%3A%20waited%20for%20the%20shelf&id=\(pinned.id.uuidString)",
                    expecting: "carried out add text to a pinned shelf")
                send("\(scheme)://show?name=No%20Such%20Shelf", expecting: "refused: show: no such pinned shelf")
                send("\(scheme)://show?id=\(pinned.id.uuidString)", expecting: "carried out show")
                send("\(scheme)://new", expecting: "carried out new")
                send("\(scheme)://new", expecting: "refused: new: more than 5 links")
                try? await Task.sleep(for: .seconds(1))
                report("after five (new, text, Link Check/pinned items=1, new)")

                try? await Task.sleep(for: .seconds(LinkRateLimiter().window))
                let wasAccepting = preferences.acceptsLinks
                preferences.acceptsLinks = false
                send("\(scheme)://new", expecting: "refused: links are turned off")
                preferences.acceptsLinks = wasAccepting
                send(
                    "\(scheme)://add?url=https://example.com&url=https://example.org&id=\(pinned.id.uuidString)",
                    expecting: "carried out add 2 link(s) to a pinned shelf")
                // Links fetch their previews first (up to 6 s each, ADR 0005).
                try? await Task.sleep(for: .seconds(8))
                report("after the window (Link Check/pinned items=3)")

                // Reopening: a shelf whose items are all within reach comes back; one with an item gone stays in Recent,
                // untouched, since a link may never remove anything.
                if let text = coordinator.debugOpenShelves.first(where: {
                    !before.contains($0.id) && !$0.isPinned && $0.items.count == 1
                }) {
                    text.close()
                    send("\(scheme)://reopen", expecting: "carried out reopen")
                    try? await Task.sleep(for: .seconds(1))
                    let reopened = coordinator.debugOpenShelves.contains { $0.id == text.id }
                    let stillRecent = coordinator.recentShelves.contains { $0.id == text.id }
                    Log.app.notice(
                        "Link check \(reopened && !stillRecent ? "ok" : "UNEXPECTED", privacy: .public) reopen of a whole shelf: reopened=\(reopened, privacy: .public) still in Recent=\(stillRecent, privacy: .public)"
                    )
                }
                let file = FileManager.default.temporaryDirectory.appendingPathComponent("Link check.txt")
                try? Data("Link check\n".utf8).write(to: file)
                let partial = coordinator.openShelf(at: CGPoint(x: visible.midX, y: visible.midY))
                let pasteboard = NSPasteboard(name: .init("Holdall.DebugLinks"))
                pasteboard.clearContents()
                pasteboard.writeObjects([file as NSURL])
                partial.ingest(from: pasteboard)
                try? await Task.sleep(for: .seconds(0.5))
                partial.close()
                try? FileManager.default.removeItem(at: file)
                send("\(scheme)://reopen", expecting: "carried out reopen")
                try? await Task.sleep(for: .seconds(1))
                let reopened = coordinator.debugOpenShelves.contains { $0.id == partial.id }
                let kept = coordinator.recentShelves.first { $0.id == partial.id }
                Log.app.notice(
                    "Link check \(!reopened && kept?.items.count == 1 ? "ok" : "UNEXPECTED", privacy: .public) reopen of a shelf with its file gone: reopened=\(reopened, privacy: .public) kept in Recent with items=\(kept?.items.count ?? 0, privacy: .public)"
                )

                // Copy Link from the pinned shelf's own menu, then the copied link sent back. The clipboard is put back
                // as it was.
                await checkCopyLink(of: pinned, coordinator: coordinator, scheme: scheme, send: send)

                for shelf in coordinator.debugOpenShelves where !before.contains(shelf.id) {
                    if shelf.isPinned { shelf.onPinChange?(shelf, false) }
                    shelf.close()
                }
                Log.app.notice("Link check done")
            }
        }

        @MainActor
        private static func checkCopyLink(
            of shelf: ShelfController, coordinator: ShelfCoordinator, scheme: String, send: (String, String) -> Void
        ) async {
            guard let view = shelf.debugShelfView, let menu = shelf.shelfViewMenu(view) else {
                Log.app.error("Link check UNEXPECTED: the pinned shelf has no menu")
                return
            }
            let titles = menu.items.map(\.title).filter { !$0.isEmpty }.joined(separator: " | ")
            Log.app.notice("Link check pinned shelf's menu: \(titles, privacy: .public)")
            guard let copyLink = menu.items.first(where: { $0.title == "Copy Link" }), let action = copyLink.action
            else {
                Log.app.error("Link check UNEXPECTED: no Copy Link in the pinned shelf's menu")
                return
            }

            let clipboard = NSPasteboard.general
            let saved = (clipboard.pasteboardItems ?? []).map { item in
                item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
            }
            NSApp.sendAction(action, to: copyLink.target, from: copyLink)
            let copied = clipboard.string(forType: .string) ?? ""
            let asURL = clipboard.string(forType: .URL) ?? ""
            clipboard.clearContents()
            clipboard.writeObjects(
                saved.map { types in
                    let item = NSPasteboardItem()
                    for (type, data) in types { item.setData(data, forType: type) }
                    return item
                })

            let expected = ShelfLink.showing(shelf.id, scheme: scheme).absoluteString
            Log.app.notice(
                "Link check \(copied == expected && asURL == expected ? "ok" : "UNEXPECTED", privacy: .public) Copy Link copied \(copied, privacy: .public) (as a URL: \(asURL == expected, privacy: .public)); clipboard put back with \(saved.count, privacy: .public) item(s)"
            )
            shelf.close()
            try? await Task.sleep(for: .seconds(0.3))
            send(copied, "carried out show")
            try? await Task.sleep(for: .seconds(1))
            Log.app.notice(
                "Link check \(coordinator.debugOpenShelves.contains { $0.id == shelf.id } ? "ok" : "UNEXPECTED", privacy: .public) the copied link showed the hidden shelf again"
            )
        }
    }
#endif
