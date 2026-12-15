# 20. Watched folders and the screenshot shelf

Status: accepted (2026-11-25)

## Context

The last two items of v0.3 are folder monitoring with rules and a screenshot shelf: files that arrive in a folder
appear on a shelf with no drag. They are one feature. A screenshot shelf is a watched folder pointed at where
screenshots are saved, with a rule that takes screenshots.

Holdall is sandboxed and asks for no Full Disk Access (ADR 0002), so it can watch only folders the user hands it.

Measured on 2026-11-25 with a throwaway sandboxed build under its own bundle ID, on macOS 27.2:

- **A folder the user handed over can be watched across launches.** A folder sent to the app (through the service,
  standing in for an open panel) was bookmarked for reading and writing. After a relaunch the bookmark resolved,
  access started, and a file-system event source on the folder reported entries appearing, disappearing and being
  renamed.
- **The events are about the folder, not its files.** A file that kept growing after it appeared sent no further
  events. A file being copied in was seen at 0 bytes, so the file has to be looked at again until it holds still. A
  file in a subfolder sent nothing.
- **A file found in the folder can be bookmarked on its own,** while the folder's access is held. After a relaunch,
  that bookmark resolved and the file could be read without the folder's access.
- **Screenshots are marked.** macOS writes the Spotlight attribute `kMDItemIsScreenCapture` (a property list `true`)
  on each screenshot it saves. It is an extended attribute, readable wherever the file is. A screenshot's name is in
  the user's language and its folder can be changed, so the mark is what tells one apart.
- Not measured: real downloads from Safari and other browsers, and a real screenshot as macOS writes it (this terminal
  can't take one). Browsers' partial names (`.download`, `.crdownload`, `.part`) are public behaviour. The checks write
  files the same ways, but the first real ones are a hand check.

## Decision

- **Consent is an open panel.** The user chooses each folder in Settings › Folders. Holdall keeps a security-scoped
  bookmark to it and nothing else, so there's no new entitlement and no Full Disk Access. "Watch Screenshots…" opens
  the panel on the Desktop, where macOS saves screenshots unless told otherwise. Holdall can't read that setting from
  the sandbox, so the user confirms the folder.
- **Only files that arrive while Holdall watches.** Whatever is in the folder when watching starts (at launch, when
  added, when turned back on) is left alone. A shelf mustn't fill with a thousand old downloads, and files that
  arrived while Holdall wasn't running are the user's to see in Finder.
- **A file is taken once it has held still**: the same size and date on two looks at least a second apart
  (`FolderWatch`, `ShelfCore`, tested). While one is arriving, the folder is looked at every second. Hidden files,
  Finder's custom icon file and partial downloads are never taken, and a finished download is taken under the name it
  is renamed to. Subfolders aren't watched. A file whose metadata couldn't be read stays pending. When only files
  unchanged for five seconds or more are pending, retry once a minute; new folder events still take priority.
- **Slow files don't restart the batch.** Previously a single 20-second deadline covered a listing and all the rule
  reads, so a slow batch could time out forever. Listings and individual reads now take turns by drive (`VolumeReads`,
  ADR 0022). A fresh listing checks the size and date again before delivery, at the end of the batch or about every
  five seconds while more files are coming. Each delivery uses the normal folder shelf, never a remembered shelf
  that may have been unpinned or cleared from Recent. While quit waits on saves, new deliveries wait too. On Cancel
  watching continues; on quit the files remain in the folder.
- **Rules** (`WatchRules`): name (is, is not, contains, doesn't contain, begins with, ends with, ignoring case),
  extension (one or several), kind (picture, PDF, video, audio, document, archive, text, folder, app, from the file's
  type), size (over, under), and whether it is a screenshot. All of them, or any of them. With no rules, every new
  file. A name rule with nothing typed in yet takes everything, rather than silently stopping the folder.
- **Each folder's files go to a pinned shelf of its own,** named after the folder ("Screenshots" for the preset),
  through the path a shortcut's "add to a pinned shelf" uses. The files are the originals, never copied or moved. A
  hidden shelf shows itself when files arrive. Once unpinned, the next file makes a new one. It is an ordinary pinned
  shelf: it can be renamed, coloured, docked and hidden (ADR 0010).
- **A folder keeps its access for as long as Holdall runs,** even after it is removed from the list. Files already on
  a shelf from it are reachable through that access until their own bookmarks are resolved at the next launch.
- **A folder that moves is followed** through its bookmark. One deleted, in the Trash, unmounted or no longer allowed
  is shown as "Can't find or open the folder", with "Choose Again…", and is tried again every minute.
- **At most 10 folders.** Each holds a file handle and is listed whenever it changes.
- **Saved format:** `WatchedFolders.json` under Application Support, version 1. A file that can't be read is left alone
  and nothing is watched (CLAUDE.md). Rules typed in Settings apply at once and are saved half a second later, and at
  quit.
- **File work is off the main thread** (`BlockingIO`): resolving, listing, reading a file's facts. A pinned shelf now
  saves only once the bookmarks for its new items have been made in the background. Three hundred files arriving at
  once had made the save bookmark them on the main thread, a 215 ms freeze; it is now 11 ms. This also applies to large
  drops onto any pinned shelf.

## Consequences

- Watching never writes, renames, moves or deletes anything in the folder.
- A file that is replaced under the same name between two looks isn't seen as new. Screenshots and downloads get new
  names, so this is rare.
- A folder being copied in is taken once its own date holds still, which can be before its contents finish copying.
  The shelf holds the folder itself, so it fills in as the copy finishes.
- A busy folder with "every new file" fills its shelf. Rules, turning the folder off, or unpinning the shelf are the
  user's controls.
- QA: `-HoldallDebugWatch YES` watches a folder in the app's own storage and covers each rule path, a slow write, a
  partial download renamed, a hidden file, a subfolder, turning off and on, 300 files at once (with the stall meter),
  300 from a slow drive, a drive that stops answering, a hidden and an unpinned shelf, a moved and a deleted folder.
  It is part of `make check-app`. `-HoldallDebugWatch relaunch`, run twice with a normal quit between, checks that
  watching and the shelf come back after a relaunch.
- Not decided here: watching subfolders, acting on files as they arrive (moving, renaming, v0.4's actions), and a
  notification instead of a shelf.
