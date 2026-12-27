# Holdall

Open-source macOS drag-and-drop shelf app. Swift 6 + AppKit, sandboxed, macOS 14+, direct distribution.

## Commands

- `make lint` / `make format`: swift-format check / fix
- `make test`: Swift Testing suite for `Packages/HoldallKit`
- `make build`: regenerate the Xcode project from `project.yml` and build the Debug app; `make run` also relaunches it,
  quitting the installed copy first. `make release` builds Release
- `make install`: test and build the last commit (Release) into `~/Applications/Holdall.app`, the copy the user runs
  every day, signed with the keychain's Apple Development identity when there is exactly one (ADR 0018), and relaunch it.
  It backs up the data folder while that can be read, stops rather than drop a signature, and takes
  `HOLDALL_INSTALL_ADHOC=1` to install ad-hoc. Uncommitted changes are left out; install after committing, when the user
  asks
- Debug builds are "Holdall Debug" (`HoldallDebug`, bundle ID `io.github.imrajyavardhan12.Holdall.dev`): their own
  sandbox container, defaults and logs, so they never see the installed copy's shelves (ADR 0008)
- `make check-app`: build the Debug app and run its scripted checks one after another (snapshot, dock, pin, placement,
  notch, links, services, share, intents, restore, quit, late, promise, memory `many`, stalls, hung, watch, actions, ux; `CHECKS="pin links"` for some). It fails on
  an `UNEXPECTED` line, a crash, or a check that never logs its `… check done` line. It takes about five minutes, opens
  shelves on screen and beeps; don't click while `memory` runs
- `make dist`: package the last commit as a release (universal, ad-hoc signed disk image in `.build/dist`) and verify it;
  CI runs it on every pull request. `make release-prepare VERSION=x.y.z` sets the version and changelog. Releases follow
  `docs/RELEASING.md` (ADR 0025): a `v*` tag makes GitHub draft one. Never push a tag or publish without the user's word.
  Never open a packaged app here: it has the installed copy's bundle ID. Try one with a bundle ID of its own:
  `Scripts/release/package.sh HOLDALL_APP_ID=…Holdall.qa2 APP_URL_SCHEME=holdall-qa2`, then `Scripts/release/smoke.sh`
- `make qa-tools`: build the scripted-input tools into `.build/qa/`
- `make icon`: draw the app icon set again from `Scripts/icon/render.swift` into `App/Assets.xcassets` (ADR 0014).
  The script is the source; never edit the PNGs by hand
- Logs: `/usr/bin/log show --last 10m --predicate 'subsystem == "io.github.imrajyavardhan12.Holdall.dev"'` (drop
  `.dev` for the installed copy). Use the full path: in zsh, `log` is a shell builtin.

## Verify before you say done

- Package code: `make lint && make test`. App code: also `make build`; the package tests don't compile
  `App/Sources`. Quote the result line (`Test run with N tests … passed`, or the failures).
- App behaviour: `make check-app`, and quote its last line. A pass means nothing unexpected was logged: the dock, pin,
  placement and notch checks log what happened beside what should have without a verdict, so read those lines when
  the change is near them. The hooks below are what it runs, for running one alone.
- Bug fix: first add the failing Swift Testing case in `HoldallKit`.
- UI: launch a Debug build with `-HoldallDebugSnapshot YES`. It renders a sample shelf (resting, drop highlight,
  item grid, item list, folder) to PNGs in `~/Library/Containers/io.github.imrajyavardhan12.Holdall.dev/Data/tmp/Snapshots/`
  and logs rename, remove, Quick Look and scrolling checks. Look at the PNGs.
- A drop end to end: `open HoldallDebug.app --args -HoldallDebugDrop "<url or text>"`; `@drag` replays the last real
  drag, such as a browser's image drag.
- Drag, shake and docking behaviour: launch with `-HoldallDebugDragTest "x,y"` (two shelves with throwaway files;
  `DragTest layout:` log lines give each item's screen position), drive it with `.build/qa/holdall-qa-input` (needs
  Accessibility for the terminal) and `.build/qa/holdall-qa-dragsource`, then check the logs and the files on disk.
- Docking without real input: `-HoldallDebugDock YES` moves a shelf through its move handlers and logs `Dock check`
  lines (where it ended up, docked or not).
- Settings: the snapshot run also renders each settings pane, light and dark (`settings-*.png`).
  `-HoldallDebugSettings YES` records shortcuts by sending the window key events, and logs `Settings check` lines
  (what was refused, saved and registered). It restores the settings it changed. With `layout` instead of `YES` it
  only logs where each recorder is, for real clicks from `holdall-qa-input`.
- Notch: `-HoldallDebugNotch YES` logs each notch drop target and renders the open zone (`notch-drop-zone.png`); `open`
  keeps the zones open. End to end: drag from `.build/qa/holdall-qa-dragsource` into the notch.
- New shelf location and ignored apps: `-HoldallDebugPlacement YES` opens shelves through the coordinator and the
  drag trigger handler, ignores the app in front, and logs `Placement check` lines.
- Pinning: `-HoldallDebugPin YES` takes a shelf through pin, name, dock, hide, show, quit and unpin, and logs
  `Pin check` lines (what the pinned shelves hold at each step).
- Links: `-HoldallDebugLinks YES` sends good and bad `holdall-debug://` links (including Copy Link through a pinned
  shelf's menu, restoring the clipboard) and logs `Link check ok` or `UNEXPECTED` lines. End to end:
  `open "holdall-debug://add?text=Hello"`.
- Services: `-HoldallDebugServices YES` checks the `NSServices` declaration and sends the service provider text, a
  link, a file, an image, nothing and promises, up to its rate limit, and logs `Service check ok` or `UNEXPECTED`
  lines. End to end, as another app would: `.build/qa/holdall-qa-input service "Add to Holdall Debug Shelf" <files or
  text>`.
- Share menu: `-HoldallDebugShare YES` checks the share extension's declaration against the app's, sends the service
  provider what the extension sends, then shares a file through the extension itself, and logs `Share check ok` or
  `UNEXPECTED` lines (ADR 0019). macOS lists a share extension turned off: until "Holdall Debug" is ticked in System
  Settings › General › Login Items & Extensions › Sharing, the last step logs `Share check skipped`. The extension
  (`App/ShareExtension`, process `HoldallShare`) logs `Share …` lines under the app's subsystem.
- Shortcuts actions: `-HoldallDebugIntents YES` runs each action's `perform` in the app, needing no team, and logs `Intent
  check ok` or `UNEXPECTED` lines. End to end needs a team: `make qa-signed` builds `.build/QASigned/.../HoldallDebug.app`
  under its own bundle ID, and `Scripts/qa/shortcuts.py <bundle ID> .build/qa/shortcuts` writes shortcuts for it (the user
  imports them once), run with `shortcuts run "Holdall QA New" </dev/null` (with no `-i` it waits on standard input).
  A team signature locks a sandbox container against
  everything but its app, for good (ADR 0018), so Debug builds stay ad-hoc, and the installed copy's container can't be
  read once installed: use its logs.
- Reopening recent shelves: `-HoldallDebugRestore YES` reopens them as ⌃⌥⌘R and the menu do (the installed copy holds
  the real shortcut) and logs `Restore check` lines. It beeps three times: a shelf whose file is gone, and two saves
  it makes fail by making its own Application Support folder read-only for a moment.
- Quitting: `-HoldallDebugQuit YES` quits with files still being read, saves that fail and each answer to the alert, in
  the combinations that could lose a file, and logs `Quit check ok` or `UNEXPECTED` lines (ADR 0024). Scratch stores and
  scripted answers: it never ends the app. Add a combination there before changing how quitting saves (`QuitFlow`).
- Late deliveries: `-HoldallDebugLate YES` closes shelves (empty, holding text, pinned) while a link's preview is
  still being fetched, and logs `Late check` lines: where the link ended up, and that the closed shelf was freed.
- File promises: `-HoldallDebugPromise YES` drops scripted promises (two files from one, a failure then a file, a
  file after its fallback) that answer from a background queue, as AppKit does, and logs `Promise check` lines. A
  crash here means a promise callback is main-actor isolated.
- Memory: `-HoldallDebugMemory "empty,text,files,previews" -HoldallDebugMemoryCycles 400` opens and closes shelves that many
  times and logs `Memory check` lines: memory in use against its budget, its growth over the second half of the
  cycles, and how many closed shelves are still alive. The footprint is logged but not judged: it peaks around cycle 40
  and settles lower, since it counts freed memory the system hasn't taken back.
  `many` keeps one shelf of 1,000 pictures open, collapsed, then with its list open and scrolled through, and checks
  that previews follow what is shown (`PreviewKeeping`). An open list collapses at a click elsewhere, so don't click
  while it runs (about a minute).
- Stalls: `-HoldallDebugStalls YES` takes one shelf of 1,000 pictures through dropping, listing, pinning, moving,
  hiding, showing, closing and reopening, and logs `Stall check` lines: the longest the main thread went without
  answering in each step, against 100 ms. File work that can block belongs off the main thread (`BlockingIO`); a
  shelf's bookmarks and names are made ahead as items arrive (`ShelfController.bookmarksMadeAhead`).
- Volumes that stop answering: `-HoldallDebugHung YES` makes a folder's reads block, as a server's do when it goes
  away, with that folder's files and others on one shelf, and logs `Hung check ok` or `UNEXPECTED` lines: the main
  thread keeps answering, files elsewhere get pictures, at most two reads block, and everything arrives once it
  answers (ADR 0022); then that a save leaves out only the file that hangs (ADR 0024). Shelves never read an item's
  file on the main thread to draw it: pictures and looks come through `ThumbnailProvider` (`VolumeReads`).
- Watched folders: `-HoldallDebugWatch YES` watches a folder in the app's own storage, writes files into it the ways
  apps do (matching and not, slowly, a partial download renamed, a screenshot, 300 at once with the stall meter, 300
  from a slow drive, a drive that stops answering), turns it off and on, hides and unpins its shelf, moves and deletes
  the folder, and logs `Watch check ok` or `UNEXPECTED` lines (ADR 0020). `-HoldallDebugWatch relaunch`, launched
  twice with a normal quit between, checks that watching and the folder's shelf come back. Real folders need the
  user's open panel: Settings › Folders.
- Actions and the palette: `-HoldallDebugActions YES` puts files from a scratch folder on a shelf, saves a folder there
  as a destination, and runs every file, image and PDF action through the shelf's runner and palette (⌘K, typing, Return,
  Compress, copy/move/Trash, Strip Metadata, Convert Image, Extract Text OCR, Images to PDF, Merge PDFs), and logs
  `Actions check ok` or `UNEXPECTED` lines (ADR 0021): the clipboard (put back afterwards), the archive's contents, a
  stopped Compress leaving nothing, copies and moves with name clashes, a tool skipped, and produced image/PDF outputs.
  Move to Trash goes to a folder of the check's own (`ActionRunner.trash`), never the user's Trash. The snapshot run
  renders the palette (`palette-*.png`).
- Shelf UX: `-HoldallDebugUX YES` checks welcome-window suppression during debug launches, undo removal (⌘Z), clipboard
  paste (⌘V), list sorting, inline filter (⌘F), that the shelf is cut to its rounded shape (snapshots don't draw the
  glass, so they can't show it), menu-bar icon drop/menu rebuild, and that a file dropped from macOS's temporary folder
  outlives it (ADR 0026), logging `UX check ok` or `UNEXPECTED` lines.
- Snapshot, drop, dock-check, pin-check, link, service, share, watch, actions, hung, restore, late, promise, memory and intent runs leave the installed copy running.
  `make run`, and drag and shake tests, need it quit: it would open shelves for the same shakes. For tests, quit it
  normally (`make quit-installed`) so its shelves are archived, and relaunch it afterwards
  (`open ~/Applications/Holdall.app`). Force-quit only debug instances, by their own name: `pkill -9 -x HoldallDebug`.

## Rules

- Logic goes in `HoldallKit` with tests; the app target stays thin. `ShakeDetection` is pure: no AppKit, no
  clocks, timestamps are inputs.
- No feature may require Accessibility, Input Monitoring, Screen Recording or Full Disk Access (ADR 0002, 0003).
  Justify any new entitlement in an ADR.
- Read `docs/adr/` before changing sandboxing, drag detection or the item model; record decisions of that weight
  as a new ADR. Tick `docs/ROADMAP.md` items off as they ship.
- Never edit or commit `Holdall.xcodeproj`: change `project.yml` and run `make project`.
- Logs never name the user's files, folders, pages or text: log ids, counts and `error.logCode` (domain and code),
  never `localizedDescription`, which names the file. Holdall's own error types that carry no names may log their
  `errorDescription`.
- UI and AppKit types are `@MainActor`. Don't silence concurrency diagnostics with `@unchecked Sendable` or
  `nonisolated(unsafe)` without a comment or ADR explaining why it's safe.
- Persisted formats are versioned. Never overwrite a file that failed to load.
- Clean-room: work from first principles and public Apple documentation only. Never copy code, strings, assets or
  identifiers from other apps.
