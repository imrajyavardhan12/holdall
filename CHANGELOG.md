# Changelog

All notable changes to Holdall are documented here. Versions before 0.4.0 were milestones, built from source only.

## [Unreleased]

## [0.4.1] - 2026-12-27

- A screenshot dragged straight from its floating preview stays on the shelf. macOS keeps only a temporary file of it,
  which could disappear, so Holdall now keeps a copy.

## [0.4.0] - 2026-12-25

This is the first version of Holdall you can download without building it yourself. During a drag, give the
pointer a quick shake. Leave your files on the shelf, switch apps, then drag them out when you're ready.

### Try it with a few photos

1. Drop the photos onto a shelf and double-click it to see the grid.
2. Press **⌘K** and choose **Resize to 50%** to make smaller copies.
3. Select the copies and use **⌘K → Images to PDF**. Select the PDF, press **Return** to rename it, then drag it into your message.

### What's new

- **Work with files in place.** Use **⌘F** to filter a shelf, sort its items, or move a selection to a new shelf.
  Paste with **⌘V**, copy with **⌘C**, and undo an accidental removal with **⌘Z**.
- **Rename a batch.** Preview names before replacing text, adding a prefix or suffix, or numbering files.
  Rename is limited to files Holdall created.
- **Prepare images and PDFs.** Resize, shrink or convert images, strip metadata, extract text, combine images
  into a PDF, merge PDFs or password-protect a copy. These actions leave the originals alone.
- **Keep a shelf handy.** Drop onto the menu bar icon or dock a collapsed shelf with **⌘←** or **⌘→**.
  The grid and list support VoiceOver, Increase Contrast and Reduce Transparency.
- **Check for Updates…** opens the latest GitHub release in your browser. Updates are manual.

### Saving and recovery

- Holdall prepares files for saving in the background so you can keep working during a large drop.
  Watched folders retry unreadable files and keep making progress through large batches.
- Quitting during a preview keeps the link. Holdall waits for Move, Rename and Trash to finish before saving
  file locations. If a save fails, you can retry, cancel or quit without all your changes.
- Reopening preserves distinct link files even when they point to the same page. If you show a pinned
  shelf again while it's saving, it stays open when the save finishes.
- A shelf with a file that can no longer be reached can be closed. Holdall asks first and keeps the other files.
- Files that can't be found when a recent shelf reopens, such as those on a disconnected drive, stay in Recent Shelves
  until they are back or you remove them.
- Quitting with more than 20 unpinned shelves open asks first, as Holdall keeps 20.
- If Holdall can't read its recent shelves, the menu says so and lets you start over.
- Photos shared from the Photos app through the Share menu keep their preview and can be dragged out again.
- Clearing Recent Shelves now asks for confirmation. The shelf returns to its original width when its list
  closes, and Copy Text handles large text files that begin with a byte-order mark.

### Known limitations

- If you choose **Quit Anyway** while a pinned shelf is still waiting to hide, it may appear again at the next launch.
- Finder may not offer **Put Back** for files moved to the Trash from Holdall, because macOS doesn't always record where
  they came from. Drag them out of the Trash instead.
- Dragging attachments out of Mail, and macOS 14, haven't been tested by hand.

## [v0.3] — More Ways In

- `holdall://` URL scheme for opening, showing, reopening shelves, and adding text/links; Copy Link for pinned shelves (ADR 0016).
- macOS Services menu integration ("Add to Holdall Shelf") (ADR 0017).
- Apple Shortcuts actions for creating shelves, adding files/links/text/images, showing pinned shelves, reopening, and closing all (ADR 0018).
- macOS Share Extension ("Holdall") (ADR 0019).
- Watched folders with filtering rules and built-in "Watch Screenshots…" preset (ADR 0020).
- Command palette (`⌘K`) and Actions menus for file copy/move to saved folders, Zip compression, Move to Trash, Copy Path, and Copy Text (ADR 0021).

## [v0.2] — Shelf Ergonomics

- Expandable in-place Item List (grid and list modes) with Quick Look, inline rename for Holdall-created items, folder browsing, and single-item drag-out (ADR 0006).
- Pin, rename, and color-code shelves; Recent and Pinned shelves in the menu bar (ADR 0010).
- Screen-edge docking with snapping, fling-to-dock, and multi-shelf stacking (ADR 0009).
- Global keyboard shortcuts, default shelf placement, ignored-apps list, notch drop target, automatic materialized-item cleanup, and native Settings window (ADR 0011–0015).

## [v0.1] — Core Loop

- Sandboxed, zero-permission macOS menu-bar app with shake-to-open and modifier-key drag triggers (ADR 0001–0003).
- Floating non-activating Liquid Glass shelves (macOS 26+) with blurred fallback on macOS 14–15.
- Support for files, file promises, inline images, text, and web links with rich previews, duplicate detection, and bookmark-based Recent Shelf restore (ADR 0004–0005, ADR 0007–0008, ADR 0014).
