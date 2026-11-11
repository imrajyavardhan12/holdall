# 19. "Holdall" in the Share menu

Status: accepted (2026-11-11)

## Context

Links (ADR 0016), the Services menu (ADR 0017) and Shortcuts actions (ADR 0018) put things on a shelf without a drag.
The Share menu is the way in that most apps show most plainly: Safari's Share button, Photos, Preview, Finder's
toolbar. An app joins it with a share extension: a small program inside the app, started by the system, in a sandbox
of its own. It is Holdall's first second program, so how it hands what was shared to the app decides what it costs in
entitlements, signing and checks.

Measured on 2026-11-11 with a throwaway build under its own bundle ID, sharing from an unsandboxed test tool
(`NSSharingService`), on macOS 27:

- **An ad-hoc signature is enough.** The system registered and ran the extension from a build with no team, unlike App
  Intents (ADR 0018).
- **It is listed turned off.** A share reached it only once it was turned on (System Settings › General › Login Items &
  Extensions › Sharing, or `pluginkit -e use`).
- **A pasteboard carries the files across.** The extension wrote the shared file's address to a pasteboard and called
  the app's service (`NSPerformService`, allowed in an extension). The app read the file where it was, and couldn't
  read a file beside it that wasn't shared: the access a share gives, handed on, as for a drop or a service (ADR 0002,
  0017). No copy and no shared folder.
- **That access is for reading.** The app couldn't write the file, and the system refused it a bookmark that asks to
  read and write ("Could not open() the item"). A bookmark made for reading only worked, and after the app was quit
  and started again it resolved and gave access. The same refusal met a file the user can't write (`/etc/hosts`) sent
  through the plain service, so shelves holding such files were never saved to Recent before this.
- **The service never arrives while the app isn't running.** The system started the app, ended the extension 80 ms
  later, and nothing was delivered. When the extension opened the app itself first and then sent, it arrived (about
  280 ms in all).
- A shared file registers as plain text (its contents), a file address and an address, in no fixed order. The same
  request is answered with an address, bytes or a string depending on who shares.

Not measured yet: what Finder, Safari, Photos, Preview and Notes send, whether their files are the originals or
temporary copies, and whether anything shows on screen during a share. Those need the Share menus of real apps.

## Decision

- **A share is a drop arriving another way.** The extension shows nothing and decides nothing. It loads what was
  shared, puts it on a pasteboard and sends that to the app's "Add to Holdall Shelf" service, which reads it as a drop
  (`DroppedContent.read`) and opens a new shelf where Settings says (ADR 0013, 0017). The app needed no new way in.
- **No App Group, no new entitlement.** The extension's only entitlement is the sandbox, which every extension must
  have. An App Group would have meant a new entitlement, a team signature for every build that tests it (and so a
  locked container, ADR 0018), copies in place of originals, and cleaning up shares the app never collected.
- **One kind of thing per share**, as a drop gives a shelf: the files if there are any, else the first picture, else
  web links (`http` and `https` only), else text. Each item is asked for as a file first, then an address, a picture,
  text, taking the first that gives something a shelf takes (`ShareOffer` in `ShelfCore`, tested).
- **The extension opens the app first** when it isn't running, behind whatever is in front, waits until it has
  finished launching (ten seconds at most), then sends, trying again for five seconds if the service isn't taken.
- **One pasteboard, named after the extension, emptied by the app** once it has read it. The system keeps a named
  pasteboard until someone empties it, and the extension may be ended as soon as it reports done, so the reader does
  it. Two shares within the same instant could cross; a person sharing can't do that.
- **A share is limited as any service is** (5 in 10 seconds, ADR 0017). Any app can send a pasteboard by that name,
  so the name can't be what lifts the limit, and a person choosing Share doesn't come near it.
- **Files Holdall can only read are bookmarked for reading** (`BookmarkPolicy.bookmark(for:)`): the usual bookmark is
  tried first, then a read-only one. A shelf shows, hands on and finds a file again with that. This also fixes shelves
  of files the user can't write, however they arrived.
- **Names follow the build** (ADR 0008): "Holdall" with bundle ID `<app ID>.Share`, "Holdall Debug" in Debug builds.
  The app's ID, name and link scheme are project settings (`HOLDALL_APP_ID`), so both programs take them from one place.
- **No choices in the share.** It always opens a new shelf. Adding to a pinned shelf would need the extension to read
  the app's shelves, which is the App Group again.
- **A share that didn't land says so** to the app that shared (`cancelRequest`): nothing a shelf takes, the app
  couldn't be opened, it didn't answer, or it refused (too many at once). `NSPerformService` reports a refused
  request as sent, so the app leaves its reason on the pasteboard and the extension reads it there. In every share
  measured the service had been read by the time the call returned; if it ever hasn't, the reason is only in the log.
- **Plain text and named picture types only.** An item asked for a type it didn't register gives nothing, so text is
  asked for by the plain text type the item registered; rich text or a web page alone isn't taken. A picture
  registered only as "some picture" is named by how its bytes begin (PNG, JPEG, GIF, TIFF), or left out.

## Consequences

- The user turns the extension on once in System Settings; `make install` says so while it is off.
- Shared files are the originals when the sharing app shares originals, read-only. Dragging one out of a shelf to move
  it is then up to where it is dropped, as for any file Holdall can't write.
- A share of files and something else keeps only the files, and a share of several pictures as bytes keeps the first.
- `make install` checks that the extension inside the app is signed for the same team as the app, and sandboxed, and
  stops otherwise. Signing is by the same `xcodebuild` settings as the app (ADR 0018).
- `make build` asks the system to rescan services (`pbs -update`). macOS kept sending "Add to Holdall Debug Shelf" to
  the bundle ID that first declared it after Debug builds changed theirs, which the in-app service check can't see.
- QA: `-HoldallDebugShare YES` checks the extension's declaration against the app's, sends the provider what the
  extension sends, and shares a file through the extension itself with `NSSharingService`, which needs it turned on
  and logs a `skipped` line otherwise. It is part of `make check-app`.
- Not decided here: a pinned shelf chosen in the share, keeping every kind in a mixed share, and sharing out of
  Holdall.
