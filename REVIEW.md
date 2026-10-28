# Reviewing Holdall

What a reviewer should look for here, most important first. `CLAUDE.md` has the project rules and checks; the ADRs in
`docs/adr/` say why things are the way they are.

## What failure looks like

1. **A user's file is lost.** Something deletes, moves or overwrites a file the user owns, or storage cleanup
   (`ItemStorage.removeUnreferencedItems`) deletes an item that an open, recent or pinned shelf still refers to.
2. **An item silently disappears.** A shelf, the recent shelves or the pinned shelves lose an item without the user
   removing it: a bookmark made after access ended, a save that drops what it couldn't resolve, a late delivery that
   lands nowhere.
3. **Saved state is damaged.** A persisted format changes without a version, a file that failed to load is written
   over, or memory and disk disagree after a failed write.
4. **A permission appears.** Anything that needs Accessibility, Input Monitoring, Screen Recording or Full Disk Access,
   or a new entitlement without an ADR (ADR 0002, 0003).
5. **The UI stalls.** File, volume or network work on the main thread that can block (an unmounted drive, a slow
   share, DNS); such calls go through `BlockingIO`.
6. **Concurrency is papered over.** `@unchecked Sendable` or `nonisolated(unsafe)` without a comment saying why it is
   safe; UI or AppKit code off the main actor.
7. **Logic lands in the app target untested.** Decisions belong in `HoldallKit` with Swift Testing cases.

## How to report

- Start with a count of findings, and say plainly when there is nothing to fix.
- Every finding gives a file and line, the defect in one sentence, and a concrete failure: the state or input that
  leads to the wrong outcome. A guess from a name is not evidence: read the code, or run something.
- Tag each finding **Important**, **Nit** or **Pre-existing** (a bug the change didn't introduce). At most three nits.
- Name the class of bug when one finding has siblings, so every instance gets fixed, not one line.
- Don't repeat a finding the author already answered unless the new code reopens it.

## Skip

- `Holdall.xcodeproj` (generated from `project.yml`), `.build/`, formatting (`make lint` enforces it).
- Debug-only QA hooks (`App/Sources/Support/Debug*.swift`) beyond whether they still compile and log what they claim.
