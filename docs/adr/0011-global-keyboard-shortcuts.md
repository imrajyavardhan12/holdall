# 11. Global keyboard shortcuts through Carbon hot keys

Status: accepted (2026-10-28)

## Context

Opening a shelf takes a drag (a shake, or a held key) or the menu bar. Some things are quicker from the keyboard,
from anywhere: a new shelf, a shelf holding what was just copied, the shelf closed a moment ago, clearing them all
away. Watching every key press for them would need Input Monitoring or Accessibility, which no feature may need
(ADR 0002, 0003).

## Decision

- Shortcuts are registered with the Carbon hot key API (`RegisterEventHotKey`, `HotKeyCenter`). The system delivers
  only the registered combinations, so nothing else typed is seen, and it asks no permission. Each is registered
  exclusively; one another app holds already is refused, and the menu says so in that item's tooltip.
- Four actions, on by default, with fixed shortcuts: ⌃⌥⌘N new shelf, ⌃⌥⌘V new shelf from the clipboard, ⌃⌥⌘R
  restore the last shelf, ⌃⌥⌘W close all shelves. Three modifiers keep clear of the shortcuts apps and the system
  use. The menu shows each beside its item, and Keyboard Shortcuts turns them all off. Choosing other shortcuts
  comes with the settings window.
- A shortcut must include ⌘ or ⌃ (`KeyboardShortcut.isRegistrable`): since macOS 15, ⌥ alone or with ⇧ isn't
  delivered, and ⇧ alone would take ordinary typing.
- A shelf from the clipboard is filled before it shows: when the clipboard holds nothing a shelf takes, nothing opens
  and the Mac beeps. Its content is read as a drop is (`DroppedContent`).

## Consequences

- Reading the clipboard is a user's own action here, but on recent macOS versions the system may still ask whether
  Holdall may paste from the app the content came from. That is the system's clipboard privacy prompt, not a
  permission Holdall requests; declining it only stops that shelf from filling.
- Keys are virtual key codes, the key's place on the keyboard: on a layout other than US the letters shown may
  differ from the key's label.
- A Debug build running beside the installed copy finds the shortcuts taken (ADR 0008), and logs it.
