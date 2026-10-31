#if DEBUG
    import AppKit
    import ShelfCore

    /// QA hook, Debug builds only: closes shelves while a link's preview is still being fetched for them, and logs
    /// `Late check` lines: where the link ended up once it arrived (ADR 0010), and whether the closed shelf was then
    /// freed. Fetches example.com and example.org.
    ///
    ///     open HoldallDebug.app --args -HoldallDebugLate YES
    enum DebugLate {
        static let argumentKey = "HoldallDebugLate"

        @MainActor
        static func performIfRequested(coordinator: ShelfCoordinator) {
            guard UserDefaults.standard.bool(forKey: argumentKey), let screen = NSScreen.main else { return }
            let visible = screen.visibleFrame
            let center = CGPoint(x: visible.midX, y: visible.midY)

            Task { @MainActor in
                @MainActor func check(_ step: String, _ passed: Bool, _ detail: String) {
                    Log.app.notice(
                        "Late check \(passed ? "ok" : "UNEXPECTED", privacy: .public) \(step, privacy: .public): \(detail, privacy: .public)"
                    )
                }
                guard let link = URL(string: "https://example.com/"), let other = URL(string: "https://example.org/")
                else { return }

                // An empty shelf closes before its link arrives: it wasn't kept, so the link keeps it in Recent.
                var empty: ShelfController? = coordinator.openShelf(at: center)
                empty?.label = ShelfLabel(name: "Late Check")
                empty?.ingest(.webLinks([link]))
                let emptyID = empty?.id
                empty?.close()
                weak let emptyFreed = empty
                empty = nil

                // A shelf with text on it closes (into Recent) before its link arrives: the link joins it there.
                var holding: ShelfController? = coordinator.openShelf(at: center)
                holding?.ingest(.text("Late check: text"))
                holding?.ingest(.webLinks([other]))
                let holdingID = holding?.id
                holding?.close()
                holding = nil

                // A pinned shelf is hidden before its link arrives: the link joins it, still hidden.
                var pinned: ShelfController? = coordinator.openShelf(at: center)
                guard let pinnedID = pinned?.id else { return }
                pinned?.onPinChange?(pinned!, true)
                pinned?.ingest(.webLinks([link]))
                pinned?.close()
                pinned = nil

                // Link previews take up to 6 s for the page and 6 s for its image.
                try? await Task.sleep(for: .seconds(14))
                let recent = coordinator.recentShelves
                let emptyEntry = recent.first { $0.id == emptyID }
                check(
                    "empty shelf closed early", emptyEntry?.items.count == 1 && emptyEntry?.label?.name == "Late Check",
                    "in Recent=\(emptyEntry != nil) items=\(emptyEntry?.items.count ?? 0) name=\(emptyEntry?.label?.name ?? "-")"
                )
                let holdingEntry = recent.first { $0.id == holdingID }
                check(
                    "shelf with text closed early", holdingEntry?.items.count == 2,
                    "items=\(holdingEntry?.items.count ?? 0)")
                let pinnedEntry = coordinator.pinnedShelves?.first { $0.shelf.id == pinnedID }
                check(
                    "pinned shelf hidden early", pinnedEntry?.shelf.items.count == 1 && pinnedEntry?.isOpen == false,
                    "items=\(pinnedEntry?.shelf.items.count ?? 0) showing=\(pinnedEntry?.isOpen ?? false)")
                check("closed shelf freed once its link arrived", emptyFreed == nil, "freed=\(emptyFreed == nil)")

                // Unpinned again, so the check leaves nothing pinned behind.
                coordinator.showPinned(id: pinnedID)
                try? await Task.sleep(for: .seconds(0.5))
                if let shown = coordinator.debugOpenShelves.first(where: { $0.id == pinnedID }) {
                    shown.onPinChange?(shown, false)
                    shown.close()
                }
                Log.app.notice("Late check done")
            }
        }
    }
#endif
