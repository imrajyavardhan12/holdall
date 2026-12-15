# 25. Releases without a Developer ID

Status: accepted (2026-12-15). Replaces ADR 0002's last decision (Developer ID, notarization, Sparkle) until there is a
paid Apple Developer membership; the sandbox and everything else there stand.

## Context

Holdall is ready for people who won't build it themselves. Developer ID and notarization need a paid membership, which
the project doesn't have. Without them macOS blocks a downloaded app until the user allows it in System Settings, and
Homebrew's own cask list won't take it.

Measured on 2026-12-15 on macOS 27.2 with packaged builds under a trial bundle ID:

- **Updates keep shelves.** Every ad-hoc build has a different identity. A shelf saved by 0.4.0, holding a file outside
  the sandbox, reopened in 0.4.1 after the file had been renamed. With the file deleted it didn't, as it shouldn't.
- **`xcodebuild build` leaves the builder's folders in the app**: 111 entries naming object files. `archive` strips them.
- **`make release` builds for this Mac's processor only**, so it can't be what is shipped.

Not measured: the trip through System Settings itself, on any macOS version (Apple documents it); an update on a Mac that
got both copies by download; macOS 14.

## Decision

- **Ship ad-hoc signed, and say so.** The release notes, the README and a text file in the disk image give the steps
  through System Settings. They never suggest turning Gatekeeper off or removing the quarantine flag by command.
- **Not the Apple Development certificate.** Gatekeeper refuses it all the same, it expires within a year, and it puts
  a person's name in every copy. `Scripts/release/verify.sh` fails a build signed with anything but ad-hoc.
- **GitHub vouches for the download instead.** The release workflow attests which commit and workflow built the files,
  and anyone can check it (`gh attestation verify`). Checksums alone prove nothing to someone who doesn't trust the page
  they came from. Attestations need a public repository.
- **Only CI builds what is published**, from a tag on `main` that matches `project.yml`. A maintainer's Mac is not part
  of it, and no secret is either: the workflow uses only GitHub's own short-lived token, in the job that writes the draft.
- **A person publishes.** The workflow stops at a draft. `make dist` runs the same packaging and checks locally, and CI
  runs it on every pull request, so the path can't break unnoticed between releases.
- **The disk image is tried before it is drafted**: launched on macOS 26 and 15, Apple silicon and Intel. GitHub retired
  its macOS 14 machines in November 2026, so that one needs a person.
- **No automatic updates yet.** Sparkle in a sandboxed app needs exceptions to the sandbox, and the hardened runtime
  loads only frameworks signed by Apple or the app's own team. An ad-hoc signed app has no team, so it would have to
  give up that check as well. "Check for Updates…" opens the newest release in the browser; Holdall contacts nothing.

## Consequences

- The first launch, and the first after each update, takes a trip to System Settings. That will turn some people away.
- Shortcuts actions don't work in the download: macOS runs them only for apps signed by a team (ADR 0018). They do in a
  copy built with `make install` on a Mac with an Apple Development identity.
- Nobody is told about an update, a security fix included, unless they look or watch the repository.
- With a membership, `docs/RELEASING.md` lists what changes. That code isn't written, because nothing here could test it.
