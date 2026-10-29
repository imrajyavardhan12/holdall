# 14. The app icon and the menu-bar glyph are drawn in code

Status: accepted (2026-10-29)

## Context

Holdall had no icon of its own (an empty placeholder in Finder and the Dock), and its menu-bar item borrowed a system
symbol. An open-source project needs artwork anyone can change, rebuild and review in a diff, without a design tool
or a binary file only one person can edit. The artwork must also be Holdall's own, drawn from first principles.

## Decision

- **The motif** is the shelf's own: a small fanned pile of cards. The front card stands straight and shows a picture
  above two lines of text; the cards behind it tilt in alternate directions. It sits on warm amber, lighter at the top.
  The user chose the motif and the colour.
- **The app icon is drawn by a script**, `Scripts/icon/render.swift` (CoreGraphics, no dependencies), into the asset
  catalog's icon set (`App/Assets.xcassets/AppIcon.appiconset`) with `make icon`. The script is the source: the PNGs
  are its output and are committed, so a build needs nothing but Xcode.
  - Every size is drawn from the paths, not scaled down from the largest.
  - Below 64 pixels the front card's picture and lines are left out, and the fan opens wider, so the pile still
    reads as a pile.
  - The body follows Apple's macOS icon grid: 824 points of a 1024 canvas, with a superellipse outline and a soft
    shadow.
- **The classic icon set, not a layered Icon Composer document.** Apple documents the asset catalog's icon set, not
  the `.icon` format, so a script can only write the former. On macOS 27 the system shows this set at the same size
  and in the same shape as Apple's own apps, with no "legacy" frame. A layered Liquid Glass version can be added
  later in Icon Composer from the same drawing.
- **The menu-bar glyph** is drawn at run time (`MenuBarIcon`) as a template image, so the menu bar tints it like system
  glyphs. It is two cards, the back one tilted, in 18 points. While no shelf is open the cards are outlined; while any
  shelf is open the front card is filled. The coordinator reports the switch (`onOpenShelvesChange`), not each shelf.
- **It is always shown.** A setting to hide it was considered and dropped: with no menu-bar item, Settings would have
  had to open some other way.

## Consequences

- A Debug build and the installed copy share the icon; they are told apart by name (ADR 0008).
- Finder and the Dock may keep showing a cached placeholder for a copy registered before it had an icon, until Launch
  Services sees it again (`lsregister -f`, or a new install).
- `-HoldallDebugSnapshot YES` also writes `menu-bar-icon.png`: both glyph states on a light and a dark menu bar.
