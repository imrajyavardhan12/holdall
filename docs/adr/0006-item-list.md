# 6. Item list: expand in place, rename only owned files

Status: accepted (2026-10-14)

## Context

The pile shows at most four items and a count. Users need to see everything on a shelf, preview it, tidy it up
(rename, remove) and find it on disk. Two questions have lasting consequences: where the list lives, and which
files Holdall may change.

## Decision

- **Expand in place.** A hover button on the shelf grows the same panel from its top edge into a grid or list
  (`ItemListView`). Collapsing returns to the pile at the original spot (`PanelGeometry.collapsed`), even when
  opening had to push the list to stay on screen. One window means one glass surface, one drop target and one
  position to remember; a second panel attached to the shelf would need its own positioning, focus and lifetime
  rules. The grid/list choice is remembered across shelves.
- **Collapse on outside click** is a setting, on by default. It uses the same permission-free mouse monitors as
  drag detection (ADR 0003). A left press counts only once it is released in place (`ClickRecognizer`, within
  4 points): every drag from another app, or from another shelf, onto the open list starts with a press there,
  and collapsing on that press made such drops impossible. Right and middle presses collapse at once. The local
  monitor reacts only to clicks on another shelf, so context menus never collapse the list. Quick Look draws image
  and document previews in another process, so clicks on them reach the global monitor; it ignores any click
  whose frontmost window (asked of the window server) is Holdall's.
- **Quick Look works from the keyboard while Holdall stays in the background.** Its panel is made non-activating,
  like the shelf: a regular panel can't become key in an inactive app, which left the keyboard with no window.
  Keys the panel doesn't use (arrows, Space, Escape) go to the list, so arrows move the preview through the
  items, and the list takes the keyboard back when the preview closes.
- **Rename only files Holdall created** (`materialized`, ADR 0004). The user's own files are never renamed.
  - It would be surprising: putting a file on a shelf shouldn't change it where it lives.
  - It isn't possible in the sandbox (ADR 0002): a dropped file grants access to the file, not to its folder,
    and renaming needs write access to the folder.

  Owned files sit alone in their own directory, so a new name can't collide with another item.
  `FileRename.resolvedName` keeps the original extension, refuses names that start with a period or contain
  `/` or `:`, and enforces the 255-byte limit.
- **A shelf holds each item once.** Dropping a file that is already on it, or a link to the same address
  (`LinkIdentity`: scheme and host case and default ports don't matter; path, query and fragment do), adds
  nothing: the list selects the existing item, or the pile says "Already on Shelf". A link still loading counts.
- **Remove means "remove from shelf".** The user's file is never deleted. A copy Holdall made (dropped text, a
  picture, a link) is deleted later by storage cleanup, once no open or restorable shelf holds it (ADR 0004).
  Dragging items out with a move (or to the Trash) removes them from the shelf, as dragging out of the pile does,
  and a shelf whose last item was moved closes.
- **Folders can be opened and browsed, read-only.** Their contents can be previewed, opened, revealed, copied and
  dragged out, but not renamed or removed. Access comes from the dropped folder's sandbox extension (or its
  security-scoped bookmark for restored shelves), which covers its contents.
- **Each item shows what identifies it** (`ItemFacts`): a link its site (its address in the list), an image its
  pixel size and file size, a folder how many items it holds, anything else its size. Link files are shown
  without `.webloc`, whatever Finder's extension setting, and are renamed without it.
- **Facts are read off the main thread** (`ItemFacts.read`), on a bounded queue of their own (`BlockingIO`) so that
  items on a volume that stops responding can't stall the rest of the app. Each list hands out a few reads at a time,
  rows on screen first (`LoadOrder`), so open lists take turns: eight, of which rows off screen get six. A row
  scrolled into view starts reading at once rather than after slow reads (a large folder's size) for rows scrolled
  past: while those still run, the list may go up to ten. The queue runs ten, so one list never waits in it behind
  its own reads, though it can behind other lists'.
  A read stuck in a system call keeps its thread until the call returns, so a volume that stops responding can still
  stall facts. Each read is cancelled when the list stops showing the entry (a folder scan stops at its next item),
  thumbnails never wait for facts, and folder sizes don't follow symbolic links.

## Consequences

- Renaming a user file is disabled in the menu, and the list explains why when the user tries anyway.
- A later "rename user files" feature would need the user to grant the folder (an open panel) and an ADR amendment.
- Pinned and named shelves (v0.2) can reuse the list's header for the shelf name.
