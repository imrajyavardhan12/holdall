# 12. A settings window, with recordable shortcuts and a docking switch

Status: accepted (2026-10-28)

## Context

Settings lived in the menu-bar menu: submenus for the shake gesture, the held key and the shelf background, and
checkmarks for the rest. That doesn't scale. It can't record a shortcut (ADR 0011 left that for this window) or
explain a choice, and each new setting made the menu longer than the shelves it opens. ADR 0009 also left a gap:
docking couldn't be turned off.

## Decision

- **One settings window**, opened from the menu bar's "Settings…" (⌘, while the menu is open). There's a single
  instance, made the first time it opens and kept after. Its toolbar has three panes: General (launch at login, shake
  to open, open while holding), Shelves (background, docking, closing the item list, link previews) and Shortcuts.
  The menu keeps only the shelf commands, Settings…, About and Quit.
- **SwiftUI for the panes, AppKit for the window**, as ADR 0001 allows: grouped `Form`s in `NSHostingController`s
  under an `NSTabViewController` with the toolbar style, so the window sizes itself to each pane. The shortcut
  recorder is an AppKit button (`ShortcutRecorderButton`), since it has to see ⌘ and ⌃ combinations before key
  equivalents take them.
- **Holdall stays a menu-bar app.** Opening the window activates Holdall (`NSApp.activate()`), since a window of an
  inactive app can't take key presses, and it opens on the current Space, over a full-screen app too. Shelves keep
  working as before: they are non-activating panels at the floating level, above this window. ⌘W closes the window
  through the window itself. A main menu would also have brought ⌘W and ⌘Q to shelves.
- **Recording a shortcut:** click it, then press the keys. Escape cancels, Delete on its own clears it, and an ✕ beside
  it clears it too. Restore Defaults gives every action its default again. A recording is refused, with the reason
  shown under the action, when the key has no name here (Escape, Tab, the keypad), when it has neither ⌘ nor ⌃
  (`isRegistrable`, ADR 0011), when it is a key that types (a letter, a digit, Space, an arrow) with fewer than two of
  ⌃ ⌥ ⌘, and when another action has it. The two-modifier rule exists because a global shortcut is held
  exclusively: ⌘C, ⇧⌘N or ⌃A would be taken from every app. Function keys need only ⌘ or ⌃. A shortcut another app
  holds is still saved, and the window says it's in use. Holdall tries for it again whenever a setting changes or
  the window opens.
- **Holdall's own shortcuts while recording:** they reach the app as hot key events, not key presses, so a press
  of one goes to the recorder as its keys rather than running its command.
- **Saved format:** `ShortcutBindings` (`Activation`, tested) saves, under the `keyboardShortcuts` default,
  `{"version": 1, "shortcuts": {action: {keyCode, modifiers}}, "cleared": [action]}`. Only the actions whose shortcut
  differs from the default are saved, by name, so a later version can add actions and change defaults the user
  never changed. Entries for actions this version doesn't know are kept when it saves, and Restore Defaults leaves
  them alone, since this version doesn't show them. A saved value that can't be read (damaged data, data from a
  later version, or not data at all) leaves the defaults in use, and the window says so. It is never written over:
  the first change copies it to `keyboardShortcuts.unreadable` first, replacing anything copied there before
  (`SettingStore`, tested; ADR 0013 made it generic).
- **Docking can be turned off** (Shelves pane, on by default). Turned off, a docked shelf slides out against its
  edge and stays there undocked, and no shelf docks until it is turned on again. A pinned shelf saved docked
  shows slid out, undocked, while it is off.

## Consequences

- ADR 0009's gap "no setting to turn docking off" and ADR 0011's fixed shortcuts are closed.
- The settings window adds no entitlement or permission. Launch at login is still `SMAppService`, and the pane reads
  its state again whenever the window becomes key, so an approval given in System Settings shows.
- Key names are still the US layout's (ADR 0011).
- `-HoldallDebugSnapshot YES` also renders each pane, light and dark, to `settings-<pane>-<light|dark>.png`.
  `-HoldallDebugSettings YES` records shortcuts by sending the window key events and logs `Settings check` lines.
  `-HoldallDebugDock YES` now also turns docking off and on.
