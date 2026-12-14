# 21. Actions and the command palette

Status: accepted (2026-11-25)

## Context

v0.4 is about doing things with what a shelf holds: file, image and PDF actions, user scripts, chains. They need one
way to be offered and run, so this first part builds that, with the file actions: copy path, copy text, compress, move
to the Trash, and copy or move to a folder.

Holdall is sandboxed (ADR 0002). It can touch a file only through access the user gave: a drop, an open panel, a
bookmark made from either. Acting on the user's files is new; until now Holdall only read them.

Measured on 2026-11-25 with a throwaway sandboxed build under its own bundle ID, on macOS 27.2. Files were handed to
it through its service, which grants access as a drop does:

- **A dropped file can be moved to the Trash,** even though its folder isn't writable to Holdall: a plain file, one
  without write permission, and a folder. It lands in the user's Trash, where Finder can put it back.
- **After a relaunch, it depends on the bookmark.** A file bookmarked for reading and writing could be trashed and
  moved. One that could only be bookmarked for reading (`BookmarkPolicy`'s fallback) was refused (Cocoa error 513).
- **A file of Holdall's own** (in its container) goes to the user's Trash too, not one inside the container.
- **A dropped file can be moved or copied into a folder chosen in an open panel**, and the result bookmarked for
  reading and writing.
- **Everything the sandbox writes there is quarantined, moves included.** A copied file, a moved file, a moved folder
  (the folder itself, not what's inside) and every file inside a copied folder came out with
  `com.apple.quarantine` (`0082;…;<app>;`), and Holdall can't remove it. For documents that's harmless (ADR 0007).
  For programs it isn't: a copied command-line tool, run from Terminal, was stopped by Gatekeeper with "Apple could
  not verify … is free of malware". The same tool inside a *moved* folder ran.
- **`/usr/bin/ditto` works from the sandbox**: the child process can read what the app was given. `ditto -c -k
  --sequesterRsrc --keepParent` (the format Finder's Compress makes) zipped 1 file in 0.03 s, a folder of 1,000 files
  with non-ASCII names in 0.4 s, and 300 MB of random data in 4.3 s. Ending it took 0.06 s and left a partial file.
- **`NSFileCoordinator`'s `.forUploading` zips a folder faster but can't be stopped part-way**, and hands a single
  file back unzipped.

## Decision

- **One action model** in `ShelfCore`: each action has a title, search words and rules for which items it applies
  to, judged from facts that need no disk (owned by Holdall, on the shelf or inside an opened folder, kind by name). An
  action that doesn't apply is hidden; one refused for every item shows dimmed, with why. What can only be known on
  disk (a program, a file Holdall can only read) is checked when the action runs, item by item, and the result says
  what was skipped and why.
- **The command palette** (⌘K on a shelf) searches the actions for the selection, or for every item when nothing is
  selected. The same actions are in an Actions submenu of the item menu and the shelf menu.
- **Compress uses `ditto`**, as measured: Finder's format, and it can be stopped. Several items are first cloned
  into a temporary folder (instant on the same APFS volume), so the archive holds them side by side, as Finder's
  `Archive.zip` does. The archive is made in Holdall's storage and added to the shelf. Stopped or failed, nothing is
  left behind.
- **Move to Trash** asks nothing, as in Finder: it's recoverable. Items that went leave the shelf; the rest stay, and
  the shelf says why.
- **Copy and move go to folders the user chose**, through an open panel the first time; each is remembered as a
  security-scoped bookmark (up to 10, the least recently used forgotten first) and offered by name after that. Access
  to one is held while Holdall runs, as for watched folders (ADR 0020). Settings › Folders lists them, to forget one.
- **Nothing is overwritten.** A name that's taken gets a number, as Finder does (`Report 2.pdf`). A copy is written
  under a hidden name of its own (`.Holdall copy <UUID>`) and then renamed with `RENAME_EXCL`, which fails rather than
  replace a file another app put there meanwhile; so a failed copy's leftovers are certainly Holdall's to remove. If
  Holdall stops during a copy, that hidden file can remain in the folder.
- **Programs aren't copied or moved.** Because of the quarantine: apps and other bundles that run, Mach-O files, and
  `.command` and `.tool` files are skipped (copied or moved), and so is a folder holding any of them when copied, or
  moved to another volume: there a move is a copy and a delete, so every file is written anew. Within a volume a move
  is a rename, which marks only the folder. The message says to use Finder. A moved item stays on its shelf, pointing at where it
  went; one moved out of Holdall's storage is the user's from then on. When its new place can't be bookmarked (its
  drive went away), the old bookmark is saved with where the file went (`movedTo`): it follows a move within a volume,
  and after one to another volume, where the old file is gone, the item stays in Recent or on its pinned shelf as out of
  reach rather than vanish. A stale bookmark that resolves
  back to the old path may have found a replacement, even one with an identical creation date. Leave it unavailable.
  For a file put back in Finder, accept a non-stale result there only on a volume supporting persistent file IDs.
  The optional field follows `id` and `label`: older builds ignore it. Undo keeps the item's last usable bookmark
  with the removed item until the removal is undone or evicted, even if the file is no longer reachable.
  A move increments an in-memory location revision: a late bookmark for a file that has gone away and back to the
  same path no longer counts. On repeated moves, the live shelf can have a newer fallback than the saved pin.

## Consequences

- Copied and moved documents carry Holdall's quarantine mark. Opening them shows no prompt (ADR 0007), but `xattr`
  shows it, and a later app that cares about it may.
- A zip Holdall makes is quarantined, so what's unzipped from it is too: an app sent that way is checked by Gatekeeper
  where it's opened, as if downloaded.
- Read-only pinned items (after a relaunch) can't be trashed or moved; the action says so for those items.
- The scripted check can't fill the user's Trash every time it runs: it replaces the Trash with a folder of its own.
  Moving real files to the Trash was measured above and is a hand check after install.
- Later actions (images, PDFs, scripts) are new cases of the same model, reusing the palette, the per-item results,
  and the storage of made files.
