# Holdall

![Holdall, a drag-and-drop shelf for Mac](docs/media/banner.jpg)

Start dragging a file, give the pointer a quick shake, and a small floating shelf appears under it. Drop the file
there, go wherever you need it, and drag it back out. Shelves hold files, images, text and links.

Holdall is free and open source, and needs no special permissions.

![Shaking a dragged picture opens a shelf. Two more pictures are dropped on it, then four files are dragged out at once.](docs/media/shake-drop-drag.webp)

## Install

1. Download the `.dmg` from [Releases](https://github.com/imrajyavardhan12/holdall/releases/latest), open it, and drag
   Holdall onto Applications. It runs on Apple silicon and Intel. Or, with [Homebrew](https://brew.sh):

   ```sh
   brew install --cask imrajyavardhan12/tap/holdall
   ```

2. Open Holdall. The first time, and after each update, macOS says it could not verify it: Holdall isn't notarized by
   Apple, which needs a paid developer account. Click **Done**, open **System Settings › Privacy & Security**, scroll
   down, and click **Open Anyway** next to Holdall.
3. Drag any file, shake the pointer, and drop the file on the shelf that appears.

Every release is built by GitHub from this repository, and you can check that yours was: see [SECURITY.md](SECURITY.md).
Holdall doesn't update itself; **Check for Updates…** in its menu opens the newest release, and `brew upgrade` installs
it if you used Homebrew. Shortcuts actions don't work in the download yet, only in a copy you build and sign yourself
(`make install`).

## Features

| Look inside | Do something with it | Keep it |
| --- | --- | --- |
| ![An open shelf showing six pictures in a grid](docs/media/look-inside.jpg) | ![The command palette on a shelf, offering to resize pictures](docs/media/actions.jpg) | ![A pinned shelf holding ten items](docs/media/pin.jpg) |
| Double-click a shelf to see, sort and filter what it holds. | Press `⌘K` to resize, convert, rename, zip or make a PDF. | Pin a shelf, or tuck it away at the edge of the screen. |

**Getting things onto a shelf**

- **Shake to open.** Shake the pointer during any drag to get a shelf, with three sensitivity levels. Alternatively,
  hold a chosen modifier key while dragging. Apps you choose can be left out.
- **Drop onto the notch.** On a MacBook with a notch, rest a drag just under it to open a shelf there.
- **Drop onto the menu bar icon.** Opens a shelf with what you dropped.
- **Keyboard shortcuts.** New shelf, new shelf from the clipboard, reopen the last shelf, close all shelves; each can
  be changed or turned off.
- **Services menu.** "Add to Holdall Shelf" for selected files, text, links and pictures in other apps.
- **Share menu.** "Holdall" in other apps' Share menus opens a shelf with what was shared. Turn it on once in System
  Settings › General › Login Items & Extensions › Sharing.
- **Watched folders.** New files in a folder you choose appear on a shelf of their own, filtered by name, extension,
  kind or size. "Watch Screenshots…" puts new screenshots on a shelf as you take them.
- **Shortcuts actions.** New shelf, add files or links, show a pinned shelf, reopen the last one, close all. Not in the
  download yet ([Install](#install)).
- **`holdall://` links.** Open, reopen and show shelves, and add text and web links, from scripts and other apps.
  Links can only add and show, never read or remove.

**What a shelf does**

- **Holds anything you can drag.** Files, file promises (such as from Photos), images, text and web links. Content without
  a file of its own is saved as a real file, so you can drop it anywhere.
- **Real previews.** Photos, PDFs and documents show their content. Links are named after the page title and
  show its preview image when the page has a good one, or the site's icon on the link otherwise.
- **Sensible names.** Pictures dragged from a browser are named after their description or source file, not
  "Image".
- **Item list.** Open a shelf into a grid or list of everything on it: filter instantly (`⌘F`), sort, Quick Look,
  rename, undo removals (`⌘Z`), move items to a new shelf, show in Finder, browse dropped folders, and drag single
  items out.
- **Actions.** ⌘K on a shelf opens a command palette for the selected items: copy paths or text, compress (zip),
  batch rename Holdall-created items with live preview, resize/shrink/convert/strip metadata/OCR images, combine
  images to PDF, merge or password-protect PDFs, move to a new shelf, move to the Trash, or copy/move to saved folders.
- **No duplicates.** Dropping a file or link that is already on the shelf points to it instead of adding it
  twice.
- **Drag out to finish.** The shelf closes by itself when its items are moved out, and stays when they are copied.
- **Pin, name and color.** A pinned shelf stays until you unpin it, hidden or showing, and comes back after a
  restart where it was.
- **Dock at the edge.** Push a shelf past the left or right edge of the screen and it tucks in, sliding out when
  pointed at.
- **Recent shelves.** Closed shelves are remembered, even after files are moved or renamed. Holdall's own
  copies of dropped text, pictures and links are deleted once no remembered shelf holds them; your files are
  never touched.

**How it behaves**

- **No special permissions.** Holdall runs sandboxed and needs no Accessibility, Input Monitoring or Screen
  Recording access.
- **Liquid Glass.** See-through shelves on macOS 26 and later, with Glass and Clear styles; a blurred surface on
  macOS 14 and 15.
- **Stays out of the way.** A menu bar app with no Dock icon; shelves float over every Space and full-screen apps
  without taking the keyboard from the app you are in.

See [CHANGELOG.md](CHANGELOG.md) for recent changes and known limitations, and [docs/ROADMAP.md](docs/ROADMAP.md) for
what comes next.

## Keyboard Shortcuts

**Global** (customizable in Settings)

| Shortcut | Action |
| --- | --- |
| `⌃⌥⌘N` | New shelf |
| `⌃⌥⌘V` | New shelf from clipboard |
| `⌃⌥⌘R` | Reopen last shelf |
| `⌃⌥⌘W` | Close all shelves |

**On a shelf**

| Shortcut | Action |
| --- | --- |
| `⌘K` | Open command palette (actions) |
| `⌘F` | Filter items in shelf |
| `⌘V` | Paste clipboard content onto shelf |
| `⌘Z` | Undo last item removal |
| `⌘C` | Copy all items (collapsed) or selected items (expanded) |
| `⌘←` / `⌘→` | Dock collapsed shelf to left / right screen edge (or undock) |
| `Space` | Quick Look |
| `Return` | Expand collapsed shelf, or rename selected item in list |
| `⌘O` / `⌘↓` | Open selected item or browse folder |
| `⌘R` | Show selected item in Finder |
| `⌘[` / `⌘↑` | Go back from a browsed folder |
| `⌘A` | Select all items in list |
| `Delete` | Remove selected items from shelf |
| `Esc` | Layered back: stop action → close Quick Look → close filter → clear selection → exit folder → collapse / close |

## Requirements

- macOS 14 Sonoma or later
- To build: Xcode 26 or later (the macOS 26 SDK, for Liquid Glass) and
  [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)

## Building

```sh
make run     # generate the Xcode project, build, and launch
make test    # unit tests for the core packages
make lint    # formatting check (swift-format)
make check-app  # build the Debug app and run its scripted checks (about five minutes; shelves open on screen)
make qa-tools  # input driver and drag source for scripted QA (see CLAUDE.md)
```

`make project` generates `Holdall.xcodeproj` from `project.yml`. The project file is generated and not checked in.

## Project layout

```
App/                      macOS app target (AppKit): menu bar item, shelf windows, wiring
App/ShareExtension/       the Share menu extension, embedded in the app
Packages/HoldallKit/
  ShakeDetection/         pure, deterministic shake gesture recognizer
  ShelfCore/              shelf items, pasteboard decoding, item storage, recent-shelf archive
  Activation/             global drag observation that triggers shelves
Scripts/                  install, signing and icon scripts
Scripts/release/          packages, verifies and tries a release (docs/RELEASING.md)
Scripts/qa/               the scripted checks' runner, and tools for driving QA with real mouse and keyboard input
docs/                     roadmap, architecture decision records and the pictures on this page
```

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) for local setup, architecture guidelines, and pull request checks.

## License

[MIT](LICENSE)

The pictures on this page include Hokusai's *Under the Wave off Kanagawa* from
[The Met](https://www.metmuseum.org/art/collection/search/45434) (public domain) and the Moon from
[NASA's Scientific Visualization Studio](https://svs.gsfc.nasa.gov/5001/).
