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
- Items are tagged `userFile` (never deleted by Holdall) or `materialized` (owned by Holdall and eligible for cleanup).

## Consequences

- Drag-out is uniform: every item is an `NSURL` pasteboard writer.
- Materialized files accumulate until cleanup ships (v0.2): delete owned items that no open shelf or archived shelf
  references.
