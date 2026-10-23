# 7. Files Holdall writes stay quarantined

Status: accepted (2026-10-22)

## Context

Holdall turns dropped text, pictures and links into files of its own (ADR 0004). On macOS 27, the sandbox (ADR 0002)
marks every file a sandboxed app writes with `com.apple.quarantine`; on Holdall's files it reads `0086;…;Holdall;`.
An earlier check (2026-10-16) found no such flag, so this is either new or was missed then.

Quarantine makes Gatekeeper check a file before it is opened. If opening a link file or a text file Holdall made
showed a "downloaded from the Internet" prompt every time, the shelf would be a nuisance to use.

## Decision

- **Leave the quarantine in place.** It is accurate for content from the web (a dropped link or picture), and
  removing it would hide where that content came from.
- **Write only documents.** Holdall makes text, picture and `.webloc` files, never anything that runs, and macOS
  opens such documents without a prompt. Checked on 2026-10-22 by opening copies of a `.webloc` and a `.txt` with
  Holdall's quarantine value: the system's quarantine check ran and let both through, with no dialog on screen.

## Consequences

- The debug snapshot logs the quarantine agent of the files it creates (`Quarantine of files Holdall made`), so a
  change in what the system does shows up in a routine check.
- Not checked yet: a downloaded, notarized release build; a link file AirDropped to another Mac; files that arrive
  by file promise, which the app they come from writes; and copies dragged out of a shelf.
- A future feature that writes something that runs (a script, an app) would meet Gatekeeper and needs its own
  decision.
