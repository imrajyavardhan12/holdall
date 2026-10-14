# 1. AppKit app with logic in local Swift packages

Status: accepted (2026-10-14)

## Context

A shelf is a borderless floating window that must act as a drag destination and a drag source at the same time,
never steal focus, and appear over full-screen apps. SwiftUI's drag-and-drop and window APIs do not give that
control on macOS 14. Most of the logic (gesture recognition, pasteboard decoding, persistence) has nothing to do
with UI and should be testable without launching the app.

## Decision

- The app target uses **AppKit** for shelves, the menu-bar item, and window management. SwiftUI is allowed later
  for settings and onboarding screens.
- Non-UI logic lives in the local package `Packages/HoldallKit`, split into small targets with one job each:
  `ShakeDetection` (pure), `ShelfCore`, `Activation`. Each is tested with `swift test`.
- The Xcode project is generated from `project.yml` by **XcodeGen** and not committed, so it can't drift or
  produce merge conflicts.
- Swift 6 language mode with complete strict concurrency; warnings are errors.

## Consequences

- Package tests run in seconds without Xcode's test host. App-level behavior (windows, real drags) needs manual QA.
- Contributors need XcodeGen installed (`brew install xcodegen`).
