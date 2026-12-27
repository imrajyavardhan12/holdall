# 4. Every shelf item is a file

Status: accepted (2026-10-14)

## Context

Drags carry many representations: file URLs, file promises, image data, web URLs, plain text. Destinations differ
in what they accept, and almost every app accepts a file.

## Decision

- A shelf item is always a file URL. Content that has no file is written to Holdall's own storage
  (`Application Support/Items/<uuid>/<name>`): text → `.txt` named after its first line, images → their native
  format, web links → `.webloc`, promises → received into a fresh item directory.
- Pictures that arrive as bytes are named by `ImageNaming`, so a shelf of browser drags isn't a row of "Image":
  the name the source suggests, else the picture's alt text when it describes something (placeholders such as
  "Image" are skipped), else the file name in its source address (as browsers name a saved picture), else
  "Image from <site>".
- When a drag carries several representations, decode **one** kind, preferring files > promises/images >
  web links > text, so a single gesture never produces surprising duplicates. The choice is a pure function
  (`DropPlan.choose`) tested against snapshots recorded from real drags.
- Promise vs. inline image: when a single image promise and inline bytes share a content type (Safari offers a
  JPEG promise *and* the JPEG bytes), use the inline bytes. They are the same file, arrive instantly, and don't
  depend on another app writing into our sandbox container. When the types differ (Photos promises a HEIC
  original but offers a TIFF preview), receive the promise and keep the inline image as a fallback, used if the
  promise fails or stalls for 8 s. Inline TIFF is the least preferred format because sources add it as a large
  re-encoded copy.
- Receiving a promise (amended 2026-10-31, `PromiseDelivery`, tested): one promise can deliver several files into one
  folder (a legacy promise is an array of files on one pasteboard item), and every one is kept, even past the count
  the promise names, which isn't reliable. The first answer ends the wait. A failure ends it only once every named
  file has failed, or at once when the promise names none. A file arriving after the fallback stood in for it is
  deleted alone, never its folder (that once deleted files already on the shelf), and only the first such file of a
  promise that named one at most: one picture can't stand in for several. One arriving after a wait that ended with nothing is
  kept, late. Every receiver of a drag writes into the same folder, as AppKit requires.
- AppKit calls a promise's reader on the operation queue it is given, not the main thread. The reader is
  `@Sendable` and only hops to the main actor: written as a main-actor closure, Swift 6 trapped as soon as a
  promise-only drop (Photos) answered.
- A dropped file in macOS's temporary folders is copied in, since it won't last (ADR 0026).
- Items are tagged `userFile` (never deleted by Holdall) or `materialized` (owned by Holdall and eligible for cleanup).

## Consequences

- Files Holdall creates carry the quarantine the sandbox gives them (ADR 0007).
- Drag-out is uniform: every item is an `NSURL` pasteboard writer.
- Materialized files are cleaned up (`ItemStorage.removeUnreferencedItems`, run by `ShelfCoordinator` 10 s after
  launch and 2 s after a shelf closes): an item directory is deleted once no open shelf and no archived shelf
  refers to it. Archived items count by the path recorded in their bookmark, which survives the file. A reference
  keeps an item directory when the directory's name (a UUID) appears anywhere in its path, so however a reference
  is spelled (through a linked folder, or recorded before the home folder was renamed) it protects its item, and
  matching needs no disk lookups on the user's own files. Safeguards:
  - only UUID-named directories directly under the storage root, never through a symbolic link;
  - nothing changed in the last 10 minutes, so a drop still arriving (a file promise) is never cut short;
  - no cleanup when the archive failed to load (what it holds is unknown) or when another copy of Holdall is
    running (its open shelves share the storage but are invisible). An archived item whose bookmark neither records
    a path nor resolves is left out: it can't be restored either, so it protects nothing.

  So an item lives as long as its shelf can be restored: the archive keeps the last 20 shelves. Known gap: a link
  or alias pointing straight at an item (made by hand, then dropped on a shelf) doesn't name its directory, so it
  doesn't keep the item; following every reference's links would mean disk lookups on all of the user's files.
