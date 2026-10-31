# 17. "Add to Holdall Shelf" in the Services menu

Status: accepted (2026-10-31)

## Context

To put something on a shelf today, the user drags it, copies it and presses ⌃⌥⌘V, or sends a `holdall://` link
(ADR 0016), which can't carry files. Every Mac app also has a Services menu: right-click a selection, or open the app
menu › Services. A service can carry what is selected, files included, without dragging and without the clipboard.

Measured on 2026-10-31 with a throwaway build: a file sent to the sandboxed Debug app through Services could be read
and bookmarked, while a file beside it that wasn't sent could not. So the system grants access to exactly what was
sent, as it does for a drop (ADR 0002). Text arrived as plain text.

## Decision

- **One service, "Add to Holdall Shelf"** ("Add to Holdall Debug Shelf" in Debug builds, so the two can be told
  apart), declared in `Info.plist` (`NSServices`). It opens a new shelf holding what was sent, where Settings says new
  shelves open (ADR 0013), as ⌃⌥⌘V does with the clipboard.
- **It takes what a drop takes:** files and folders (`NSSendFileTypes`: `public.item`), and text, web links and images
  (`NSSendTypes`). The service's pasteboard is read exactly as a drop's is (`DroppedContent.read`: files, images, links,
  text, in that order), so a selection lands on a shelf as it would if it had been dragged there. File promises on it
  are left out: promises are made for drags, and nothing would answer one sent through a service, so what else the
  pasteboard holds is read instead. (Whether a promise copied to the clipboard is ever answered, for ⌃⌥⌘V, is still
  open.)
- **Not through `ShelfCommand`.** ADR 0016 expected Services to produce link commands, but those exclude files
  deliberately, because a link carries no consent. A service's pasteboard does, so it is a drop arriving another way,
  and goes where drops go (`ShelfCoordinator.openShelf(holding:at:)`). App Intents will still use `ShelfCommand`.
- **Any app can call a service, not only the user through the menu** (`NSPerformService`). What it can send is only what
  it can already read, and nothing comes back, so it gains nothing. To keep a misbehaving app from burying the screen
  in shelves, at most 5 services in any 10 seconds open a shelf (`LinkRateLimiter`, as for links); the rest are logged.
  A person choosing a menu item never comes near that.
- **Nothing is returned** (`NSReturnTypes` is empty): the service never puts anything back into the app that sent it.
- **No Holdall setting.** macOS already lets the user turn any service off (System Settings › Keyboard › Keyboard
  Shortcuts › Services) and give it a shortcut there.
- Ignored apps (ADR 0013) don't apply: choosing a menu item is deliberate, like ⌃⌥⌘N.

## Consequences

- From Finder, the item adds the selected files. From a text app, the selected text. From Safari, a selected link or
  text.
- Measured with the Debug build: a file and a folder sent from outside the container landed on a shelf with no sandbox
  denial, and Holdall did not come to the front (the app in front stayed there). Shelves are non-activating panels, as
  for links.
- Whether a newly installed service shows in menus before the user turns it on is up to macOS. It declares an empty
  `NSRequiredContext`, which lets it start on, and no override was recorded; if a Mac shows it off, the user turns it
  on once in System Settings.
- `NSPerformService` returns once the request is on its way (about 40 ms), before the service has read the pasteboard.
  A caller that releases its pasteboard straight away sends nothing, and the service refuses it as empty.
- `-HoldallDebugServices YES` checks the declaration and sends the provider text, a link, a file, an image, nothing and
  promises, through to the rate limit. `holdall-qa-input service "<name>" <files or text>` (built by `make qa-tools`)
  sends the service from outside the app, as another app would, for end-to-end checks.
