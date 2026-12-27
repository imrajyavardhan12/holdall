# 26. Keeping files that won't last

Status: accepted (2026-12-27)

## Context

A dropped file goes on a shelf as itself, and Holdall never copies it (ADR 0004). A screenshot dragged from the
preview that floats after taking it is offered as a file too, but one in macOS's temporary folder
(`/var/folders/…/T/TemporaryItems/NSIRD_screencaptureui_…`), and dragging it means macOS doesn't save it anywhere
else. macOS empties that folder at a restart, and of files left unused. The shelf, pinned or not, then held a file
that was gone, and it had been the only one. Any app that drags out a file it has just made can do the same.

Shortcuts had this problem first: files in its temporary storage are copied in (ADR 0018).

## Decision

- **A dropped file in `/var/folders` is copied into Holdall's storage,** and the copy goes on the shelf, tagged
  `materialized` like anything else Holdall made: it can be renamed, and is cleaned up once no shelf holds it. The
  rule (`DroppedFiles.isTemporary`) goes by path alone, so it never waits on a drive. The original is left alone.
- **One place decides.** Drops, paste, Services, sharing and watched folders all take files in through `DropIngestor`,
  which calls `DroppedFiles.take`. Shortcuts uses the same rule and adds its own folders and `/tmp`.
- **Not `/tmp` for a drop.** People put files there on purpose and expect to work on that very file. A shortcut's step
  does it without being asked.
- **Not the drag's file promise,** though the preview offers one: a drag that offers a file and a promise is taken as
  the file (ADR 0004), and changing the order for every app to help one would be the larger risk.
- **Copying comes first and off the main thread,** before other files in the drop are looked at, since the file may go
  at any moment. Quitting waits for it, as for any file drop. On the startup disk a copy is a clone: quick at any
  size, and taking no more room until either changes.
- **A symbolic link, or a file in a linked folder, goes on as itself.** The link may lead to the user's own folder,
  which mustn't be swapped for a copy, or to a server that doesn't answer, which would hold up the drop.
- **A file that can't be copied goes on as itself,** as before, and the log says so.

## Consequences

- What is on the shelf is a separate file: changes made to the original later don't show in it.
- Dropping the same temporary file twice makes two items. Duplicates are found by path, and each copy has its own.
- Files already on shelves by their temporary path aren't rescued.
- A sandboxed app's own temporary folder (`~/Library/Containers/<app>/Data/tmp`) isn't covered: no app has been seen
  dragging files out of one.
- macOS marks a screenshot so that only apps it was dropped on by hand can read it (`com.apple.macl`). A script can't
  stand in for that, so a real screenshot is tried by hand (it was, on macOS 27.3).
- `-HoldallDebugUX YES` drops a file from the app's cache folder, the part of `/var/folders` a sandboxed app is given,
  deletes the original, and reads it from the shelf.
