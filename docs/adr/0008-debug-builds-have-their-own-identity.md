# 8. Debug builds have an identity of their own

Status: accepted (2026-10-23)

## Context

The app is used every day while it is developed on the same Mac. A sandboxed app's container, defaults and login
item belong to its bundle ID, so a Debug build with the installed copy's ID reads and writes that copy's shelves:
sample shelves land in its recent shelves, storage cleanup runs over its items, and the two copies' open shelves are
invisible to each other. Quitting the installed copy around every check would interrupt its use.

## Decision

- Debug builds are "Holdall Debug": bundle ID `io.github.imrajyavardhan12.Holdall.dev`, executable `HoldallDebug`.
  Release builds keep `io.github.imrajyavardhan12.Holdall`. Entitlements are the same in both.
- The module name stays `Holdall` in every configuration, so type names don't depend on the build.
- The installed copy is built by `make install` from the last commit, in a worktree of its own, after its tests pass.

## Consequences

- Each configuration has its own container, defaults, login item and log subsystem (the bundle ID). A Debug build
  starts with no shelves, and its cleanup can't reach the installed copy's items.
- Two copies with the same bundle ID can still run at once (two builds of one configuration); cleanup is skipped then.
- Both copies watch for shakes, so drag tests and `make run` quit the installed copy first.
- Changing the release bundle ID would move the installed copy's container and its shelves with it; the Debug ID can
  change freely. It did once, from `…Holdall.debug` (2026-11-10): a trial of team signing had locked that container
  against everything but the app, for good (ADR 0018), so snapshots written there could no longer be looked at.
