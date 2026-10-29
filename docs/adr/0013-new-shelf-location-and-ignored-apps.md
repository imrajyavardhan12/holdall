# 13. Where new shelves open, and apps that never open one

Status: accepted (2026-10-29)

## Context

A shelf opened from the keyboard or the menu bar always opened under the pointer, wherever that happened to be.
Some people keep shelves in one spot. Others work in apps where dragging is the work itself (design tools, photo
editors, file managers): there, a shake or a held key opens shelves they never wanted.

## Decision

- **New shelves open "Under the pointer" (the default) or "Where you last left one"** (Settings › Shelves). This
  covers shelves that no drag opened: ⌃⌥⌘N, the clipboard shortcut, the menu bar, restored shelves and reopening
  the app. A shelf opened by a drag (a shake or a held key) always opens under the pointer, so the drop lands on it.
- **The last place** is the origin, with the item list closed, of the last shelf the user moved and let go of
  undocked. Docking doesn't count, and neither do moves Holdall makes itself, such as a display change pulling a
  shelf back. A new shelf opens there, pulled fully onto the display that shows its centre. When no display shows
  it any more, the shelf opens under the pointer instead. When a shelf is already there, the new one steps 24 points
  down and to the right, as often as needed while it stays on that display (`NewShelfPlacement`, `ShelfCore`,
  tested).
- **The last place is saved** as `{"version": 1, "x": …, "y": …}` under `lastShelfPlace`. Every move replaces it,
  and it holds nothing the user chose, so a value that can't be read counts as no place. Holdall uses the pointer
  until the next move writes it again. This is the one saved value that may be written over unread: it is state,
  not a setting.
- **Ignored apps** (Settings › General): dragging from one of them opens no shelf, by shake or by held key. ⌃⌥⌘N
  and the menu bar still open shelves anywhere. An app is added from the apps running now or chosen with an open
  panel, and is kept by bundle ID, compared without case, with its name for the list (`IgnoredApps`, `Activation`,
  tested). It is saved as `{"version": 1, "apps": [{"bundleID", "name"}]}` under `ignoredApps`, through
  `SettingStore`. Like the shortcuts (ADR 0012), a saved list that can't be read is set aside, never written over.
- **The app a drag comes from** is taken to be the app in front when the trigger fires
  (`NSWorkspace.frontmostApplication`), since pressing in an app to start a drag brings it to the front. This needs
  no permission (ADR 0002, 0003): asking the window server which app owns the window under the pointer would need
  Screen Recording for window names, and isn't needed.

## Consequences

- A drag that starts without bringing its app to the front (a non-activating panel of another app, the Dock) counts
  as coming from whichever app is in front. Ignoring an app only affects shelves its own drags would open.
- An app without a bundle ID (a bare command-line tool) can't be ignored.
- Choosing an app reads its `Info.plist` on the main thread. The user just picked it in an open panel, so its volume
  has answered.
- `SettingStore<Value>` replaces the shortcut-only store from ADR 0012, so every versioned setting gets the same
  protection.
- `-HoldallDebugPlacement YES` opens shelves through the same paths, ignores the app in front, and logs
  `Placement check` lines. The snapshot run shows two ignored apps in the General pane.
