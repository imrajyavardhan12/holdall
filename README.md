# Holdall

A free, open-source drag-and-drop shelf for macOS.

Start dragging a file, give the pointer a quick shake, and a small floating shelf appears under it. Drop the file
there, go wherever you need it, and drag it back out. Shelves hold files, images, text and links.

> Status: early development. Not yet packaged for download: build it from source (below).

## Features

**Getting things onto a shelf**

- **Shake to open.** Shake the pointer during any drag to get a shelf, with three sensitivity levels. Alternatively,
  hold a chosen modifier key while dragging. Apps you choose can be left out.
- **Drop onto the notch.** On a MacBook with a notch, rest a drag just under it to open a shelf there.
- **Keyboard shortcuts.** New shelf, new shelf from the clipboard, reopen the last shelf, close all shelves; each can
  be changed or turned off.
- **Services menu.** "Add to Holdall Shelf" for selected files, text, links and pictures in other apps.
- **Share menu.** "Holdall" in other apps' Share menus opens a shelf with what was shared. Turn it on once in System
  Settings › General › Login Items & Extensions › Sharing.
- **Watched folders.** New files in a folder you choose appear on a shelf of their own, filtered by name, extension,
  kind or size. "Watch Screenshots…" puts new screenshots on a shelf as you take them.
- **Actions.** ⌘K on a shelf opens a command palette for the selected items: copy their paths or text, compress
  them, move them to the Trash, or copy or move them to a folder, which is offered by name after the first time.
- **Shortcuts actions.** New shelf, add files or links, show a pinned shelf, reopen the last one, close all.
- **`holdall://` links.** Open, reopen and show shelves, and add text and web links, from scripts and other apps.
  Links can only add and show, never read or remove.

**What a shelf does**

- **Holds anything you can drag.** Files, file promises (Photos, Mail), images, text and web links. Content without
  a file of its own is saved as a real file, so you can drop it anywhere.
- **Real previews.** Photos, PDFs and documents show their content. Links are named after the page title and
  show its preview image when the page has a good one, or the site's icon on the link otherwise.
- **Sensible names.** Pictures dragged from a browser are named after their description or source file, not
  "Image".
- **Item list.** Open a shelf into a grid or list of everything on it: Quick Look, rename, remove, show in
  Finder, browse dropped folders, and drag single items out.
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

See [docs/ROADMAP.md](docs/ROADMAP.md) for what comes next.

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
Scripts/qa/               the scripted checks' runner, and tools for driving QA with real mouse and keyboard input
docs/                     roadmap and architecture decision records
```

## License

[MIT](LICENSE)
