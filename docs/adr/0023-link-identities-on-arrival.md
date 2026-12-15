# 23. Identify link files on arrival

Status: accepted

## Context

A shelf keeps one file per link address (ADR 0006). Comparing a drop used to open each link file on the
main thread, so a single slow volume could block every shelf, even when restoring from bookmarks.

## Decision

Keep the normalized address key on the in-memory `ShelfItem`. Holdall already knows it when creating a
link. For existing files, read it on the worker receiving a promise, restoring a shelf or handling Shortcuts.
A file drop containing links uses the same pending delivery as a preview, keeping the batch in order. Compare
against the shelf **at delivery**, not a snapshot from before the read.

## Consequences

Moving, renaming and undoing a removal keep the key. The archive format is unchanged: reopening rereads
the file, so the key isn't a second source of truth. If a file drop doesn't answer in three seconds, keep
the files by path rather than losing them. Reopening keeps distinct paths even if they turn out to have
the same address. This is a restore, not another drop. Undo likewise keeps files that coexisted before
removal, but doesn't add a second copy of an address dropped again since.
