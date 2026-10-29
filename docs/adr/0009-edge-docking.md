# 9. Shelves dock to the left and right screen edges

Status: accepted (2026-10-25)

## Context

A shelf kept for a while floats over whatever the user works on. Moving it aside by hand leaves it in the way
somewhere else. Docking tucks it against a screen edge, out of the way but one point away, and a drag toward the edge
is the natural way to put it there.

## Decision

- A shelf moves with the pointer itself, in `ShelfController`, instead of handing the drag to the window server
  (`performDrag`): deciding where it lands needs every position and the pointer's velocity at release. It follows
  the pointer's movement, added up from each mouse event's own delta, not its position: at an edge with no display
  beyond it the pointer stops, but its movement keeps counting, so the shelf can be pushed past the edge. Positions
  and times both come from the events.
- On release (`EdgeDock.placement`, pure and tested in `ShelfCore`):
  - more than 40% of its width past the left or right edge of a display, it docks there;
  - past such an edge and moving toward it at 300 points per second or more (a throw), it docks there too;
  - otherwise, if part of it is off every display (or under the menu bar or the Dock), it is pulled back onto the
    display it is mostly on; otherwise it stays.
  Only an edge with no display beyond it, level with where the shelf would tuck in, docks, so shelves still move
  freely between displays. A docked shelf slid out and moved along its edge stays docked if let go of within 8 points
  of it. Holding Command on release leaves the shelf exactly where it is, undocked. A shelf showing its item list is
  only pulled back.
- While a move would dock, the shelf fades to 60%, so the user sees what letting go will do.
- A docked shelf leaves 16% of its width showing, inside the display's visible frame (clear of a Dock on that side).
  It slides out, fully on screen against its edge, 0.1 s after the user points at it or drags something over it, and
  back in 0.4 s after they stop, unless its item list is open (`DockReveal`). Just docked with the pointer over it,
  the pointer must leave before pointing slides it out, or it would come straight back.
- When displays change (`NSApplication.didChangeScreenParametersNotification`), a docked shelf stays docked to the
  same edge of the display its strip is on, or of the nearest one if that display is gone; if another display now lies
  beyond that edge, it slides out and undocks; with no display at all for a moment (a lid closing), it stays docked.
  An open item list closes first. Undocked shelves are pulled back on screen.
- Velocity comes from the pointer's positions over the last 0.1 s (`DragVelocity`), so a pause before letting go is
  no throw.

## Consequences

- Moving a shelf needs no permission: the shelf's own view receives the drag (ADR 0003).
- Docking is per shelf and isn't remembered: a restored shelf opens undocked.
- Known gaps: shelves docked at the same place overlap (no distribution along the edge); the top and bottom edges
  don't dock. Docking can be turned off in Settings (ADR 0012); otherwise Command on release keeps a shelf
  undocked.
- `-HoldallDebugDock YES` (Debug builds) moves a shelf through the same handlers with made-up pointer movement and
  logs each outcome, for checks without Accessibility for the terminal.
