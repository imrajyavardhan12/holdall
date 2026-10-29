# 15. A drop onto the notch opens a shelf

Status: accepted (2026-10-29)

## Context

On a Mac with a notch, the notch sits in the middle of the menu bar where nothing can be clicked. It is always in
the same place, at the top of the built-in display, and easy to reach with a drag. That makes it a natural drop
target that is always there, with no gesture to learn and nothing taking up room until it is needed.

## Decision

- **Finding the notch:** a display has a notch when its top inset (`NSScreen.safeAreaInsets.top`) is greater than
  zero. The notch is the gap between the menu-bar areas to its left and right (`auxiliaryTopLeftArea`,
  `auxiliaryTopRightArea`), as tall as that inset. It is worked out from the areas' widths and the display's frame,
  which is right whichever coordinates the areas come in (`NotchGeometry`, `ShelfCore`, tested). Displays without one
  (external displays, older Macs) get nothing. This needs no permission (ADR 0002, 0003).
- **One panel per notch** (`NotchDropTarget`), exactly over the notch:
  - It is borderless and non-activating, never key, above the menu bar (`.statusBar`), on every Space and over
    full-screen apps.
  - While no drag is over it, it draws a 1% black fill, which the notch hides. The window server sends a drag past
    pixels with no alpha at all, even with `ignoresMouseEvents` off, so a fully transparent panel never sees it.
  - Clicks there land on the panel and do nothing, as clicks on the notch always have.
- **The zone opens as a drag nears the notch, before the drag reaches the menu bar.** The zone hangs from the notch:
  300 points wide, 84 points below it, black with rounded lower corners and an accent outline, reading "Drop to Open
  a Shelf".
  - A drag that reaches the menu bar makes macOS show Mission Control, with its row of desktops to drop onto. This is
    the system's own behaviour, not the "Drag windows to top of screen" setting, and no app can turn it off. Measured:
    a drag dropped into the notch itself opened Mission Control every time, with or without Holdall's panel there; a
    drag dropped on the zone below the menu bar never did.
  - So the zone opens once a drag that carries content, from another app, rests a moment (0.3 s) in a strip just
    under the notch: the notch's width and 20 points to either side, 40 points down from the menu bar
    (`NotchApproach`, tested). Resting means staying within 6 points, which allows for a hand's drift; a drag that
    moves further starts the wait again, so one that keeps moving through the strip (faster than a hand drifts, about 20 points a second)
    never opens it. A resting
    pointer sends no events, so the panel ticks it with a timer. Once open, it
    stays open while the drag is over the zone (and 20 points round it). The drag-activation monitor already follows
    such drags for the shake, and now reports their positions and their end (`DragActivationMonitor`, tested).
  - Only a rest opens it, and only right under the notch: opening for any drag nearby would put the zone over the
    top of the window below and catch drops meant for it (a Safari tab, a toolbar), so the drop the user meant would
    not happen. The user chose this over opening for any nearby drag, and over opening only at the notch.
  - The zone also opens when a drag comes over the panel itself (a drag from a shelf, which the monitor doesn't see).
    It stays open while either is so, and closes once neither is.
- **A drop** is read as any drop is (`DroppedContent`): files, promises, images, links, text. It opens a new shelf
  centred 12 points below the zone (`ShelfCoordinator.openShelf(holding:at:)`, shared with the clipboard shortcut).
  Nothing opens when the drag held nothing a shelf takes. Each drop opens a shelf of its own.
- **A new shelf never opens exactly on another.** It steps aside 24 points at a time, diagonally down and to the
  right, or the first diagonal with room when it is against an edge. Two kinds of opening, two rules
  (`NewShelfPlacement`, tested for each):
  - At a fixed spot (the notch, the last place, ⌃⌥⌘N at the pointer), it steps aside as far as the display allows.
  - A shelf a drag opens (a shake, a held key) steps aside only while it stays under the pointer, so the drop lands on
    it (`underPointer`). Pulled on screen from over the Dock or the menu bar, it isn't under the pointer to begin with,
    and steps aside freely.
- **Shelves and the notch take a drop the same way:** a copy when the source allows it, never a move
  (`DroppedContent.dropOperation(allowedBySource:)`, tested).
- **The panels are made again only when a notch moves:** a display is added or removed, the lid closes, or the
  arrangement changes. The system also reports a change when only the menu bar changes, as it does when a drag
  starts in another app; a panel made again then would lose the drag over it.
- **Ignored apps (ADR 0013) don't apply:** a drop onto the notch is deliberate, like ⌃⌥⌘N.
- **Settings › General › "Drop onto the notch":** on by default; nothing happens on a Mac without a notch.

## Consequences

- Another app with its own window over the notch, at a higher level, would take the drag first.
- Dropped straight into the notch, Holdall still takes the drop, but Mission Control opens too: that is macOS.
- `-HoldallDebugNotch YES` logs each notch and renders the open zone to `notch-drop-zone.png`; with `open`, the zones
  stay open. A real drag from `holdall-qa-dragsource` to just below the menu bar is the end-to-end check;
  `holdall-qa-input dragvia` hovers there and returns, so whether the zone opens can be checked without dropping. The drag source's
  window now joins every Space, so it shows over a full-screen app too.
