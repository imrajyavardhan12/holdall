# Holdall

Open-source macOS drag-and-drop shelf app. Swift 6 + AppKit, sandboxed, macOS 14+, direct distribution.

## Commands

- `make test`: unit tests for `Packages/HoldallKit` (run after every change to package code)
- `make build`: regenerate the Xcode project from `project.yml` and build the app
- `make run`: build and relaunch the app
- `make lint` / `make format`: swift-format check / fix (config in `.swift-format`)
- Debug builds accept `open Holdall.app --args -HoldallDebugDrop "<url or text>"` to exercise a drop end to end
  (`@drag` replays whatever the last real drag carried, such as a browser's image drag),
  and `-HoldallDebugSnapshot YES` to render a sample shelf (resting, drop highlight, item grid, item list,
  folder; it fetches live links, including a short and a repeated one) to PNGs in
  `~/Library/Containers/io.github.imrajyavardhan12.Holdall/Data/tmp/Snapshots/` and log rename, remove and
  Quick Look checks. Review UI changes this way.
- Scripted QA with real input: `make qa-tools`, then launch with `-HoldallDebugDragTest "x,y"` (two test shelves
  with throwaway files, lists open; `DragTest layout:` log lines give every item's screen position). Drive them with
  `.build/qa/holdall-qa-input` (drags, clicks, keys; the terminal needs Accessibility) and
  `.build/qa/holdall-qa-dragsource` (a drag from another app). macOS may list them under Background App
  Activity. Check results in the logs and on disk.
- Before any debug run, quit the user's running Holdall normally (`osascript -e 'quit app "Holdall"'`) so their
  open shelves are archived; force-quit (`pkill -9 -x Holdall`) only debug instances, whose shelves must not be.
- Logs: `/usr/bin/log show --last 10m --predicate 'subsystem == "io.github.imrajyavardhan12.Holdall"'`
  (use the full path: in zsh, `log` is a shell builtin).

Never edit or commit `Holdall.xcodeproj`; change `project.yml` and run `make project`.

## Proving a change works

- Package code: `make lint && make test`. App code: also `make build`, since the package tests don't compile
  `App/Sources`. Quote the result line (`Test run with N tests … passed`, or the failures), not "tests pass".
- Bug fix: add the failing Swift Testing case in `HoldallKit` first, then fix it.
- UI: render it with `-HoldallDebugSnapshot YES` and look at the PNGs before saying it looks right.
- Drag, shake, docking and Quick Look behaviour: drive it with the scripted QA tools above and check the
  `DragTest layout:` log lines and the files on disk, not only the code path.

## Layout

- `App/Sources`: AppKit app target. `AppDelegate` wires everything; `Shelf/` holds the shelf window
  (`ShelfPanel`), its view and glass `ShelfBackdrop`, `ShelfController` (one shelf), `ShelfCoordinator`
  (all shelves plus the archive), `DropIngestor` (content to items), `ThumbnailProvider`, `LinkPreviewFetcher`,
  `LinkIcon`.
  `Shelf/ItemList/` is the expanded state: `ItemListView` (header, footer, actions, Quick Look) hosting an
  `ItemGridBrowser` or `ItemTableBrowser` through the `ItemBrowser` protocol.
- `Packages/HoldallKit/Sources/ShakeDetection`: pure gesture logic. No AppKit, no clocks; timestamps are inputs.
- `Packages/HoldallKit/Sources/ShelfCore`: `ShelfItem`, `DropPlan` (pure choice of representation),
  `DroppedContent` (pasteboard reading), `ItemStorage`, `LinkMetadataParser`, `RecentShelfArchive`,
  `NetworkPolicy`, `LinkArtwork` (which picture a link gets), `LinkFiles` (link identity, redirect destination),
  `ImageNaming` (names for pictures dropped as bytes), `StorageCleanup` (deleting unreferenced Holdall items),
  `ItemFacts`, `FileRename`, `FolderContents`, `PanelGeometry`, security-scope helpers.
- `Packages/HoldallKit/Sources/Activation`: `DragActivationMonitor` (global mouse monitors and drag-pasteboard check).
- `docs/adr/`: architecture decisions. Read them before changing sandboxing, drag detection, or the item model.
  Add a new ADR for any decision of similar weight.
- `docs/ROADMAP.md`: milestones. Tick items off as they ship.

## Rules

- No feature may require Accessibility, Input Monitoring, Screen Recording or Full Disk Access (ADR 0002, 0003).
- Keep the entitlement set minimal; justify any new entitlement in an ADR.
- Put logic in `HoldallKit` with tests; keep the app target thin. New package code needs Swift Testing coverage.
- UI and AppKit types are `@MainActor`. Do not silence concurrency diagnostics with `@unchecked Sendable` or
  `nonisolated(unsafe)` unless an ADR or comment explains why it is safe.
- Persisted formats are versioned. Never overwrite a file that failed to load.
- Clean-room: implement behavior from first principles and public Apple documentation only. Do not copy code,
  strings, assets, or identifiers from other apps.
