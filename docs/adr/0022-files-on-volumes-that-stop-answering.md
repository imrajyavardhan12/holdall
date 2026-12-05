# 22. Files on volumes that stop answering

Status: accepted (2026-11-30)

## Context

A shelf can hold files from anywhere: a server share, an external disk, a cloud provider's folder (Google Drive,
Dropbox, iCloud Drive). When such a volume stops answering (the Wi-Fi drops, the laptop leaves the office, a provider
hangs), every read of a file there blocks until the system gives up, which for a server can take minutes.

Until now the shelf read its items' files on the main thread to draw them: the file's icon
(`NSWorkspace.icon(forFile:)`), when it last changed (the key of a cached preview), the kind of icon Holdall drew on
it (an extended attribute), and whether a list entry was a folder. One item on a volume that stopped answering froze
every shelf, the menu and the app, each time a shelf was drawn. Sizes and folder listings were already read off the
main thread (`BlockingIO`), but nothing kept a volume that stopped answering from taking every thread of a lane.

An earlier attempt (2026-11-27) moved preview reads onto a lane with a deadline and was backed out after three
reviews: a volume that stopped answering took the whole lane, so files elsewhere got no previews; a read past its
deadline was never tried again; cached previews waited for a read before showing.

Measured on 2026-11-30, macOS 27.2:

- **Quick Look's icons leave out icons set on files.** A `.webloc` with a custom icon came back as the generic
  document icon from `QLThumbnailGenerator` (`.icon`, 256 px); Holdall's link badges would be lost.
- **`NSWorkspace.icon(forFile:)` called off the main thread returns the custom icon**, and draws into a bitmap there.
  It is not marked main-thread only.

## Decision

- **The main thread never reads an item's file to draw it.** What shows at once is the last picture made for the file
  (`ThumbnailCache`, by path, size and screen), or the icon of the kind its name says (`NSWorkspace.icon(for:
  UTType)`, which asks the type database, not the file). An item without an extension, not yet known to be a file or
  a folder, shows as a folder: on a shelf, it usually is. The file's own picture replaces it once made.
- **Files are read through `VolumeReads`**, on a lane of their own (`BlockingIO.fileLooks`, 6 threads): what a shelf
  shows before a preview (`FileLook`: folder or not, Holdall's icon kind, when it last changed) and the file's icon.
  Quick Look reads files in its own process and is asked only once the file's look was read, so it holds no thread
  here.
- **Each volume's reads take turns** (`VolumeKey`: `/Volumes/<name>`, a server under `/Network/Servers` or `/net`, a
  provider under `~/Library/CloudStorage`, iCloud Drive, else the startup disk). One call at a time reads up to 32 of a
  volume's files in turn, files on screen before files near it. A volume that stops answering therefore holds one
  thread, and its other reads wait in line, holding none.
- **A read running longer than 3 s marks its volume unresponsive** (`VolumeHealth`). Its waiting reads are held back
  and tried again after 2 s, then twice as long each time, up to a minute, by a second call beside the one stuck: at
  most two threads per volume, ever. A stuck call that comes back with an answer means the volume is back, and its
  waiting reads go at once. A read that says the volume can't be reached (a timed-out or dropped connection, as
  opposed to a missing file) counts the same. Callers just wait for their answer, however long, or are cancelled;
  none retries on its own.
- **A cached picture is kept with when the file last changed** (content or attributes, since setting an icon changes
  only those). It shows at once while the file is read again, and is made again only if the file changed.
- **Whether a shelf item is a folder is learned with its picture**, not when its list entry is made. Opening an entry
  not yet known to be a folder reads that off the main thread and then opens it, unless the list moved on meanwhile.
  Entries inside a folder being listed learn it in the listing, already off the main thread.

## Consequences

- One item on a server that went away no longer freezes the app: its tile shows its kind's icon until the server
  answers, and the other items get their pictures. Checked by `-HoldallDebugHung YES` (in `make check-app`), which
  makes a folder's reads block as a server's do: the main thread stays under 100 ms, files elsewhere get pictures, at
  most two reads block, a folder not yet known to be one opens once its volume answers, and everything arrives within
  about 0.1 s of it answering.
- Opening the list can show a folder or a file icon for a moment, before the file's own icon (an app's, a link's
  badge) replaces it. On the startup disk that takes milliseconds.
- One more lane: the four `BlockingIO` lanes now total 40 threads of Dispatch's few dozen. Three volumes that
  stop answering at once take all six `fileLooks` threads, and pictures of files elsewhere wait until one answers.
- The check can only make reads through `VolumeReads` block: a read added on the main thread wouldn't hang in it.
  Such reads are kept out by `ThumbnailProvider`, the only place shelves get pictures from.

## Not covered

- **Sizes and dimensions in the list** (`ItemFacts`) are read on their own lane, without turns per volume: a volume
  that stops answering can hold all ten of its threads, and sizes elsewhere wait. Nothing freezes; the facts arrive
  late. Folder sizes can legitimately take longer than any timeout, so they need their own rule.
- **Opening, Quick Look, dragging out and file actions** on an item whose volume doesn't answer still ask the system,
  which may wait. Each is something the user just did to that item.
