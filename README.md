# Holdall

A free, open-source drag-and-drop shelf for macOS.

Start dragging a file, give the pointer a quick shake, and a small floating shelf appears under it. Drop the file
there, go wherever you need it, and drag it back out. Shelves hold files, images, text and links.

> Status: early development (v0.1). Not yet packaged for download.

## Features (v0.1)

- **Shake to open.** Shake the pointer during any drag to get a shelf, with three sensitivity levels. Alternatively,
  hold a chosen modifier key while dragging.
- **No special permissions.** Holdall runs sandboxed and needs no Accessibility or Input Monitoring access.
- **Holds anything you can drag.** Files, file promises (Photos, Mail), images, text and web links. Content without
  a file of its own is saved as a real file, so you can drop it anywhere.
- **Real previews.** Photos, PDFs and documents show their content; links show the page's preview image and
  are named after the page title.
- **Liquid Glass.** See-through shelves on macOS 26 and later, with Glass and Clear styles.
- **Drag out to finish.** The shelf closes by itself when its items are moved out, and stays when they are copied.
- **Restore Last Shelf.** Closed shelves are remembered, even after files are moved or renamed.

See [docs/ROADMAP.md](docs/ROADMAP.md) for what comes next.

## Requirements

- macOS 14 Sonoma or later
- To build: Xcode 16 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)

## Building

```sh
make run     # generate the Xcode project, build, and launch
make test    # unit tests for the core packages
make lint    # formatting check (swift-format)
```

`make project` generates `Holdall.xcodeproj` from `project.yml`. The project file is generated and not checked in.

## Project layout

```
App/                      macOS app target (AppKit): menu bar item, shelf windows, wiring
Packages/HoldallKit/
  ShakeDetection/         pure, deterministic shake gesture recognizer
  ShelfCore/              shelf items, pasteboard decoding, item storage, recent-shelf archive
  Activation/             global drag observation that triggers shelves
docs/                     roadmap and architecture decision records
```

## License

[MIT](LICENSE)
