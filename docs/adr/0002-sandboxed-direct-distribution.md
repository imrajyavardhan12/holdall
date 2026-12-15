# 2. Sandboxed app, distributed directly (not the Mac App Store)

Status: accepted (2026-10-14). How releases are signed and updated: ADR 0025, until there is a paid membership

## Context

Holdall ships as a direct download only. Outside the Mac App Store the App Sandbox is optional, but turning it on
later is very hard: every file access path has to be reworked around security-scoped bookmarks.

## Decision

- Ship **sandboxed from day one**, with the smallest entitlement set:
  `app-sandbox`, `files.user-selected.read-write`, `files.bookmarks.app-scope`. Add `network.client` only when
  sharing features arrive.
- Files that users drop are tracked with **security-scoped bookmarks**, so shelves can be restored in later sessions.
- Releases are signed with a **Developer ID** certificate, **notarized**, packaged as a DMG, and updated with
  **Sparkle**. Debug builds are ad-hoc signed; `make install` signs with a team when the Mac has the identity (ADR 0018).

## Consequences

- Users never grant Accessibility, Input Monitoring or Full Disk Access. That is a core product promise.
- Features that need wider file access (watched folders, screenshot folder) must ask the user to pick the folder once.
- Running user scripts must use `NSUserUnixTask` and the per-app Application Scripts folder.
- Notarized releases need a paid Apple Developer Program membership.
