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
- Wait for mixed file drops to finish identification (ADR 0023), then for their bookmarks while retaining access to
  the items. Pin before close when both were requested. An open pin saves the other items, label and placement even
  when a new file has no bookmark. Keep the unsaved item visible and report the failure. Closing or hiding still needs
  a complete save, or the user's word (added 2026-12-19): a file that is gone for good kept its shelf open for good.
  When files still can't be saved after another try, ask once for all the shelves being closed, whatever asked to
  close them. Keep Open changes nothing. Close Anyway saves everything else and closes; the files stay on the shelf
  until that save succeeded. The question says when Holdall has the only copy, which cleanup then deletes
  (`CloseQuestion`). A store that can't be written still refuses, without a question. Showing a shelf again while its
  hide waits for bookmarks, an action or that question cancels the hide, not the save. A refused hide leaves the open save pending.
  The next explicit save retries missing bookmarks and old ones standing in for moved items.
- A file that doesn't answer is the only one left without a bookmark (`BookmarkMaker`). Files used to be
  bookmarked a hundred to a call: one on a dead share lost its whole call, Retry sent the same call again
  and held another thread, and Quit Anyway dropped files that were fine. Each volume's files now take
  turns, as reads for pictures do (`VolumeReads`, ADR 0022), and each file's bookmark reaches its shelf as it
  is made. Asking again for a file still being read waits for that read, so saving again costs no more
  threads. A shelf that closes cancels the reads it no longer needs.
- All shelves share each volume's turns, so a file can wait behind another shelf's large drop. That is not
  giving up: a file is given up on 20 seconds after its own read started, or after its volume last finished
  one.
- Files on the startup disk are bookmarked on a lane of their own, with a turn of their own for Holdall's
  storage. Those can be the only copy of what was dropped, and cleanup deletes them once no shelf refers to
  them, so reads stuck elsewhere must not keep them from being saved, whether they are on an open shelf or
  arrive after it closed.
- Move, batch rename and Trash must report their results before quit decides which items and bookmarks to
  save. If an action takes too long, offer Wait or Cancel Quit, not Quit Anyway: the files are still changing.
- Quitting waits 20 seconds for all this, then asks, as a slow share can take minutes for a large shelf and
  a logout waits too. Retry waits again. Quit Anyway waits one more second,
  for what became ready while the question was on screen, and keeps what there is. What to do next is
  decided in `QuitFlow`.
- Nothing is stopped or given up before the app is sure to quit, as a second question can still be answered
  with Cancel. Quit Anyway therefore leaves files being read alone: late ones still reach their shelf
  after a Cancel. A bookmark that arrives for a pinned shelf is a change to save like any other, whatever
  asked for it: no path has to remember to. A shelf waiting to be pinned
  when Holdall quits is pinned with what is ready.
- An open pinned shelf that waits for a file is saved every 5 seconds with what it has, so a slow drive
  doesn't put its other changes at risk.
- Quit uses AppKit's deferred termination reply when bookmarks are in flight. Save pins as open,
  then save the regular shelves to Recent in one atomic write. Don't close any windows before a
  successful save or explicit confirmation. Retry prepares missing bookmarks again. Cancel leaves
  the shelves open. Quit Anyway saves what it can. Accepting one problem (a missing file or an
  unwritable store) never suppresses a warning about the other. When Recent didn't load, shelves aren't
  kept there at all, at quit as on close: nothing to retry, so no question.
- On quit, cancel any remaining link preview fetches, not their deliveries. The normal plain-link fallback runs
  even for shelves already closed. Wait for delivery and bookmarking, not a network timeout (ADR 0005).
- Files waiting for a hidden pin to open count as arrivals even when no shelves are open. Quit waits for the
  handoff and the receiving shelf's bookmarks, or asks before giving up. If the pin can't open, a regular shelf
  takes the files (ADR 0018). When Recent is unavailable too, cancel the pending quit to keep that shelf open.
- A pinned shelf saved at quit still reopens on launch. The menu schedules
  termination on the next run-loop turn: calling `terminate` inside a main-queue task enters AppKit's
  termination loop without releasing that queue, so bookmark completions cannot deliver the reply.
- Reopening a recent shelf takes only what opened out of Recent (changed 2026-12-22; until then only moved files
  waited, and a file on a disconnected drive was forgotten). What doesn't open stays in its place with a separate ID,
  so closing the open part cannot overwrite it. Holdall doesn't try to tell deleted files from ones that are away: a
  first version did, by path, drive and drive ID, and still forgot files moved to a folder that may not be opened. The
  system's own error says nothing either: in the sandbox a deleted file gives "not in the correct format", and a
  refused folder "no such file". A leftover entry can be removed in the menu, and makes way for newer shelves.
  Until then a shelf that opened in part takes two of the 20 places once it closes, which can push out the oldest one.
- Reopening the last shelf, by the user or a link, passes over one with nothing to open for the shelf under it. It can
  still be asked for by name. The shortcut mounts drives for such a shelf only once until the next launch, or a server
  that is off would hold up every press; asking by name always tries.
- Recent keeps 20 shelves. Quitting with more open would lose the ones opened first, and cleanup what only they held,
  so it asks (added 2026-12-22). Consent covers that number of shelves, not more.
- When Recent can't be read, the menu says so and offers to start over (added 2026-12-22): one bad entry would
  otherwise turn Recent off for good, saying "No Recent Shelves". The unreadable file is set aside, never deleted.
  Holdall's own copies that only its shelves held go in the next cleanup, and the question says so.
- Files arriving after a close are bookmarked off the main thread. Check where the shelf is **after**
  that read: it can have reopened in the meantime. As before, late items with no usable bookmark
  are reported by count, never by path.

## Consequences

A hide still waiting for bookmarks is not a completed hide. If the user chooses Quit Anyway before it
finishes, the pin can show again at next launch. This doesn't change which items were saved.

The versioned JSON files in Holdall's own Application Support folder are still written synchronously
and atomically. They stay ordered with reopening, cleanup, and failures. This is not a deadline for
local storage and does not interrupt a file action in progress. A stuck system call keeps its thread until the volume
answers: at most two for each volume. While two files of one volume are stuck, its other files wait too.
The bookmark lanes have five threads and three; three unresponsive volumes can take all five, and files on
other external volumes then wait, but never those on the startup disk. `BlockingIO.fileSystem`, which no longer
makes bookmarks ahead, gave up two of its twelve for them.

`DebugStalls` measures immediate close as well as a warm save. `DebugHung` holds back a bookmark
and checks that close and quit wait without stalling and that the item actually reaches Recent. It then
drops a hung file beside others, checks that quitting asks in time and keeps them, and delivers a late file while every `fileSystem` thread is
stuck: only the hung file may be missing. `DebugQuit` goes through the combinations of files still being read,
failed saves and answers that could lose one.
