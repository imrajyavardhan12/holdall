# 24. Save shelves without reading items' volumes on the main thread

Status: accepted

## Context

Making bookmarks ahead was enough for automatic saves, but pinning or closing immediately after a
drop still made the missing ones synchronously. Dropping 1,000 files and closing in the same turn
stalled the UI for 830 ms. Even a single network file can take minutes.

## Decision

- The app uses the prepared-only path through both stores. A save uses the current bookmark and
  Finder name, or the last usable bookmark and a name from the URL after a move (ADR 0021). It never
  retries an item read on the main thread, even to reconcile unavailable pins.
- Wait for mixed file drops to finish identification (ADR 0023), then for the existing background
  bookmark batches while retaining access to the items. Pin before close
  when both were requested. An open pin saves the other items, label and placement even when a new
  file has no bookmark. Keep the unsaved item visible and report the failure. Closing or hiding still
  needs a complete save. A refused hide leaves the open save pending. The next explicit save retries
  missing bookmarks and old ones standing in for moved items.
- Quit uses AppKit's deferred termination reply when bookmarks are in flight. Save pins as open,
  then save the regular shelves to Recent in one atomic write. Don't close any windows before a
  successful save or explicit confirmation. Retry prepares missing bookmarks again. Cancel leaves
  the shelves open. Quit Anyway saves what it can. Accepting one problem (a missing file or an
  unwritable store) never suppresses a warning about the other.
- A pinned shelf saved at quit still reopens on launch. The menu schedules
  termination on the next run-loop turn: calling `terminate` inside a main-queue task enters AppKit's
  termination loop without releasing that queue, so bookmark completions cannot deliver the reply.
- Reopening Recent doesn't consume an unresolved move fallback. If only part of a shelf opens, leave
  the unresolved moves in its place with a separate ID, so closing the open part cannot overwrite them.
  The existing rule for ordinary missing files is unchanged.
- Files arriving after a close are bookmarked off the main thread. Check where the shelf is **after**
  that read: it can have reopened in the meantime. As before, late items with no usable bookmark
  are reported by count, never by path.

## Consequences

The versioned JSON files in Holdall's own Application Support folder are still written synchronously
and atomically. They stay ordered with reopening, cleanup, and failures. This is not a deadline for
local storage or for a file action already in progress. The 20-second deadline is per bookmark batch;
a timed-out system call can keep a worker until the volume answers.

`DebugStalls` measures immediate close as well as a warm save. `DebugHung` holds back a bookmark batch
and checks that close and quit wait without stalling and that the item actually reaches Recent.
