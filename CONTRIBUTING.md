# Contributing to Holdall

Thanks for helping make Holdall better. This guide covers local setup, architecture conventions, and what every pull request is expected to uphold.

## Requirements

- macOS 14 Sonoma or later
- Xcode 26 or later (macOS 26 SDK)
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)

## Local Workflow

```sh
make lint        # Check Swift formatting (strict)
make format      # Auto-format all Swift files
make test        # Run HoldallKit unit tests (Swift Testing)
make build       # Generate Holdall.xcodeproj and build Debug
make release     # Build Release (ad-hoc by default)
make dist        # Package the last commit as a release would be, and verify it
make run         # Build and launch HoldallDebug.app
make check-app   # Run scripted QA against the Debug app (CHECKS="actions ux" for a subset)
```

`Holdall.xcodeproj` is generated from [project.yml](project.yml) by XcodeGen and is never committed. Always edit `project.yml` rather than editing the generated project directly.

## Architecture & Engineering Rules

Holdall follows a strict split between pure, unit-tested logic and a thin AppKit layer:

- **`Packages/HoldallKit`** (`ShakeDetection`, `ShelfCore`, `Activation`): Pure value types, planners, state machines, file/image/PDF actions, and persistence. New behavior belongs here first, with Swift Testing unit tests.
- **`App/Sources`**: Thin `@MainActor` AppKit windows, views, and coordinator wiring.

Every change must uphold these core invariants (see [REVIEW.md](REVIEW.md) and [docs/adr/](docs/adr/)):

1. **Zero special permissions.** Holdall runs in the App Sandbox and must never require Accessibility, Input Monitoring, Screen Recording, or Full Disk Access. Any new entitlement requires an ADR in `docs/adr/`.
2. **Never harm user files.** User-owned files are never silently overwritten, modified, or renamed in place (ADR 0006). Non-destructive transforms write new copies into Holdall's storage.
3. **Never block the main thread on disk or network I/O.** Operations that can stall on an unresponsive network drive or volume must run off the main thread through `BlockingIO` (ADR 0022).
4. **Privacy-safe logging.** Never log user filenames, paths, URLs, passwords, or text contents — log only counts and `error.logCode`.
5. **Versioned persistence.** Saved formats carry a schema version; unreadable data from a newer version is preserved rather than overwritten.
6. **Clean-room only.** Contributions must be original work. Do not copy code or assets from other apps.

## Before Opening a Pull Request

- [ ] `make format && make lint` passes with zero warnings.
- [ ] `make test` passes (and new logic in `HoldallKit` has Swift Testing coverage).
- [ ] `make build` and `make release` succeed without warnings.
- [ ] User-facing changes are verified interactively or via `make check-app`.
- [ ] User-facing changes are listed under `Unreleased` in `CHANGELOG.md`, which becomes the release notes.
- [ ] Architectural changes include or update an ADR in `docs/adr/`.

Releases are described in [docs/RELEASING.md](docs/RELEASING.md).
