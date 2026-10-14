# 3. Detect drags without Accessibility permission

Status: accepted (2026-10-14)

## Context

A shelf should appear while the user is dragging in *another* app. Event taps (`CGEventTap`) and keyboard monitors
need Accessibility or Input Monitoring permission. Global monitors for **mouse** events
(`NSEvent.addGlobalMonitorForEvents`) do not, even in the sandbox.

## Decision

- Observe `leftMouseDown`, `leftMouseDragged` and `leftMouseUp` with global monitors.
- Tell a content drag from a plain mouse drag by comparing `NSPasteboard(name: .drag).changeCount` at mouse-down
  with its value during the drag. Drag sources write to that pasteboard; text selection and window resizing don't.
- Feed horizontal pointer positions to `ShakeDetector`: a run of direction reversals, each after a minimum stroke
  length, with no pause longer than 0.2 s, inside a rolling 1 s window. Three presets trade false positives against
  effort.
- A held modifier key is an alternative trigger and opens the shelf at once.

## Consequences

- Works with zero permission prompts.
- Global monitors cannot see keyboard events, so keyboard-only triggers need registered hot keys (Carbon
  `RegisterEventHotKey`, permission-free) — planned for v0.2.
- Drags that start inside Holdall's own windows are invisible to global monitors, which is the desired behavior.
