# 10. Pinned and named shelves

Status: accepted (2026-10-27)

## Context

A shelf lasts until it is closed; closing it sends it to Recent, which keeps the last 20. Some shelves are kept on
purpose, as a standing place to collect things for a while (invoices for the month, files to upload). They need to
survive closing and quitting, be told apart, and be found again.

## Decision

- Any shelf can be **named** and **colored** from its menu (right-click): the name captions the pile and titles the
  item list, the color tints the surface (`ShelfLabel`, `ShelfColor`). Renaming edits the caption, or the list's
  title, in place. Recent shelves keep their label; it is an optional field, so older files still load and older
  versions ignore it.
- Any shelf can be **pinned** from the same menu. A pinned shelf is saved in `PinnedShelves.json` (versioned, like
  the recent shelves, and never written over when it failed to load): its items as bookmarks, its label, where it
  was (its origin with the list closed, and the edge it was docked to), and whether it is showing. Every change is
  saved at once, so it survives a crash as it was.
- **Closing a pinned shelf hides it.** It stays pinned, and comes back from the menu bar's Pinned Shelves, where it was,
  docked again if it was. Getting rid of one takes Unpin first, so a stray click on × can't throw away a shelf set up
  on purpose. Pinned shelves showing when Holdall quits show again at launch.
- A pinned shelf **stays when its items are moved away** (dragged out and moved, or trashed), empty, ready for the
  next ones; an unpinned shelf closes then, as before. An empty shelf can be pinned.
- **Pinned items are never dropped silently.** Each saved item keeps its shelf item's identity, so saving it again
  keeps its bookmark (a file reachable only through it may not be bookmarkable afresh) and follows a rename. An item
  out of reach when the shelf shows stays pinned, where it was: under the sandbox a file that can't be reached may as
  well be refused, or on a drive that isn't connected, as deleted. The shelf's menu then offers to forget those items.
  Showing a shelf never mounts a drive (that could wait on the network), and replaces stale bookmarks while the files
  are within reach.
- Items arriving after a shelf closed (a file promise, a link preview) join it as it is now: the showing one, the
  hidden pinned one, or, for a shelf that isn't pinned, its entry in Recent (archived then if it closed empty). A
  closed shelf never saves itself again, which would overwrite what happened since. It stays in memory until what
  was arriving for it has landed, bounded by the promise and preview deadlines. (Amended 2026-10-31: before, a closed
  shelf was released at once, and what arrived for it later was lost, as an external review reproduced.)
- The menu bar lists the pinned shelves (checked while showing) and the last 10 recent shelves, each by its name or
  what is on it, and reopens any of them, not only the most recent.
- **Storage cleanup counts pinned shelves' items**, showing or hidden, and is skipped altogether while the recent
  or the pinned shelves are unknown because their file failed to load (`ItemStorage.cleanupReferences`).

## Consequences

- If the pinned shelves fail to load (a file from a later version), pinning is unavailable for the session and the
  file is left as it was; storage cleanup waits.
- A new pinned item whose file can't be bookmarked is left out when the shelf is saved, and logged. So is a late item
  that can't be bookmarked, or whose Recent entry can't be saved.
- Unpinning a shelf makes it an ordinary one: closing it then sends it to Recent.
- `-HoldallDebugPin YES` (Debug builds) takes a shelf through pinning, naming, docking, hiding, showing, quitting and
  unpinning, and logs what the pinned shelves hold at each step.
