# 16. `holdall://` links

Status: accepted (2026-10-30)

## Context

Everything that opens or fills a shelf today starts with the user's hands on Holdall itself: a drag, the notch, a
shortcut, the menu bar. Launchers (Raycast, Alfred), Shortcuts' "Open URL", scripts in Terminal and links in notes can
only start an app through a link. A URL scheme lets them open a shelf, show a pinned one, or put text and web links on
one.

A link can come from anywhere: any app can open one, and so can any web page (browsers usually ask first, other apps
needn't). Every link is untrusted input.

The Services menu item and App Intents for Shortcuts come next in v0.3 and need the same commands. They should share
one model rather than three.

## Decision

- **The scheme is `holdall`.** It is declared in `Info.plist` (`CFBundleURLTypes`) through a build setting,
  `APP_URL_SCHEME`. Debug builds use `holdall-debug`: they are a separate app (ADR 0008), and two apps claiming one
  scheme leave the choice of which one opens to Launch Services. The app reads its scheme from its own `Info.plist`
  and accepts no other.
- **Links arrive** through `NSApplicationDelegate.application(_:open:)`. A link sent while Holdall isn't running
  launches it; the link is handled once launching has finished.
- **What a link means is decided in `HoldallKit`**, not in the app. `ShelfLink.parse` (`ShelfCore`, tested) turns a
  URL into a `ShelfCommand` or a refusal with a reason. `ShelfCommand` is the shared vocabulary that Services and App
  Intents will also produce. The app target only carries a command out.
- **The commands.** The command is the URL's host, written as `holdall://command?parameter=value`. Query values are
  percent-decoded: a space is `%20`, and `+` means a plus sign.

  | Link | Does |
  |---|---|
  | `holdall://new` | Opens an empty shelf where Settings says new shelves open, as ⌃⌥⌘N does. |
  | `holdall://reopen` | Reopens the most recently closed shelf, if nothing on it would be lost (below). |
  | `holdall://show?name=Invoices` or `?id=<UUID>` | Shows a pinned shelf, or brings it to the front (ADR 0010). |
  | `holdall://add?text=…` | Puts the text on a new shelf, as a text item (ADR 0004). |
  | `holdall://add?url=https://…` | Puts a web link on a new shelf; `url` may be repeated, one item each. |
  | `…add?…&id=<UUID>` | Puts it on that pinned shelf instead, showing the shelf. Only by id: see below. |

  - `add` takes either text or links, not both, just as a drop is one kind of content.
  - `show` finds a pinned shelf by `id` first, then by name, compared as the shelf's own name is tidied
    (`ShelfLabel`) and ignoring case. Names needn't be unique: when several pinned shelves share a name, the one
    pinned first is used. A pinned shelf's menu gets **Copy Link**, which copies `holdall://show?id=…`. That link
    keeps working after a rename.
  - **`add` reaches a pinned shelf only by its `id`.** It is the one command that puts something where the user
    already trusts what they find: a pinned shelf named "Invoices" is easy to guess, and a page could slip a misleading
    link onto it. The id is a random UUID that only Copy Link gives out, so it works like a key. `add` with `shelf=`
    or `name=` is refused rather than ignored, which would open a new shelf instead of the one meant. The command
    itself carries only an id (`ShelfCommand.add(_:toPinned:)`), so Services and App Intents can't reach a shelf by
    name either. (Decided after
    the first version, which also took names, shipped on 2026-10-30, before anyone had links to break.)
  - Content for a hidden pinned shelf waits until the shelf has shown, so it lands on the shelf as it is then.
    If the shelf can't show (its files don't answer in time) or is unpinned meanwhile, the content is dropped and
    logged.
  - A link naming no pinned shelf is refused; nothing opens in its place.
- **A link can only add and show. It can't read, remove or close anything.** A web page could fire any link, so:
  - No command returns anything to its sender: no shelf contents, names or IDs, and no `x-callback-url`.
  - No command closes, clears, unpins or removes anything. "Close all shelves" stays a shortcut and a menu item.
  - Ignored apps (ADR 0013) don't apply: they are about drags, and a link is a deliberate command.
- **No file paths.** `add` accepts no `file:` URLs and no path parameter.
  - Holdall is sandboxed (ADR 0002). Naming a path in a link gives Holdall no access to the file: a drag, the Open
    panel, Services and the share extension carry that access, a link doesn't. So almost every path would fail.
  - Where one could work (a file inside Holdall's own container, or under a bookmark it holds), a link from a web page
    would reach files the user never offered. That is the wrong way round.
  - Files arrive the ways that carry the user's consent: a drag, and later in v0.3 Services and the share extension.
- **Strict parsing, bounded input** (`ShelfLink`, each limit tested):
  - The scheme must be the app's own (schemes ignore case, as Launch Services compares them); the command must be one
    of the four, written in any case. A user, password or port is refused, and the path must be empty or `/`.
  - An escape that doesn't decode to text (bytes that aren't UTF-8) is refused. A malformed one (`%ZZ`, a lone `%`)
    never arrives: Foundation reads the stray `%` as a percent sign, or makes no URL of it at all.
  - A parameter given twice where only one is allowed (`text`, `name`, `id`) is refused, rather than
    picking one. Parameters this version doesn't know are ignored, so links written for a later version still do
    what this one can.
  - `text` is at most 100,000 characters after decoding, and not empty or only whitespace once trimmed. `url` is
    at most 20 links, each at most 2,048 bytes, `http` or `https` with a host, the same rule a drop uses
    (`DroppedContent`). `id` must be a UUID.
  - A link longer than 1 MB is refused before it is parsed. That fits 100,000 characters of Latin text, percent-encoded;
    text in other scripts or emoji (up to 12 bytes a character, encoded) meets this limit first.
- **At most 5 commands in any 10 seconds** are carried out (`LinkRateLimiter`, pure, timestamps are inputs, tested).
  The rest are dropped and logged. A page or script that fires links in a loop can't bury the screen in shelves; a
  person typing or clicking links never comes near the limit. A link refused before it does anything (one that
  doesn't parse, names no pinned shelf, or finds nothing to reopen) doesn't count, so a mistyped link can't hold up
  the next one.
- **Refusals are logged, without a sound.** A refused link beeps nothing, since a flood of bad links shouldn't make
  the Mac beep. Neither does a pinned shelf a link asked for that can't show in time. The log says which command arrived and why it was refused, in public. Text, names and addresses are
  logged as private.
- **A link's `reopen` never removes anything.** ⌃⌥⌘R and the menu take the shelf out of Recent as it opens, and
  mount a drive for it; what can't be reached is left behind. A link isn't the user at the keyboard, so its reopen
  resolves the shelf off the main thread, without mounting a drive (`RecentShelfArchive.resolve`, tested), and opens
  it only when every item is within reach (`RestoredShelf.isComplete`). Otherwise the shelf stays in Recent as it
  was, and the log says why. One holding only moved files that are out of reach is passed over (ADR 0024).
- **Links to web pages fetch previews as dropped links do** (ADR 0005), with the same `NetworkPolicy`: no local
  network, no cookies. A link can make Holdall fetch a public page, which any web page can already do.
- **Settings › General › "Accept holdall:// links"**, on by default. Turned off, every link is refused and logged.
  The scheme stays registered, since `Info.plist` can't change at runtime.

## Consequences

- Raycast, Alfred, Shortcuts and Terminal (`open "holdall://add?text=hello"`) can drive Holdall without a permission
  or an entitlement.
- A link doesn't take focus. Measured with `open` from Terminal, both while Holdall ran and when the link launched it:
  the app in front stayed in front, and the shelf showed over it (shelves are non-activating panels).
- A link can launch Holdall when it isn't running, including a link on a web page the user clicks and lets open.
- Commands and parameters are now a public interface. Removing or changing one breaks people's links, so new ones are
  added and old ones keep working.
- `-HoldallDebugLinks YES` (Debug builds) sends the Debug app a set of good and bad links and logs `Link check`
  lines: what each was parsed to, refused or carried out.
