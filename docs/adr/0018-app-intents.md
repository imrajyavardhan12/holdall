# 18. Shortcuts actions (App Intents), and signing the installed copy with a team

Status: accepted (2026-11-04)

## Context

Shortcuts (and Spotlight, Siri and automations built on it) can run actions that apps declare with App Intents. Holdall
has none yet, so a shortcut can only reach it through `holdall://` links (ADR 0016), which carry no files.

Measured on 2026-11-03 with a throwaway build and two shortcuts run by `shortcuts run`:

- **App Intents need a Team ID.** The Shortcuts service (`linkd`) refused the ad-hoc signed Debug app ("Unable to get
  teamId"), and every run failed with "couldn't communicate with the app". Local builds, the installed copy included,
  are ad-hoc signed (ADR 0002). Signed with the "Apple Development" identity in the keychain, the same build worked.
- **Intents run inside Holdall**, on the main thread, after launching has finished, also when Shortcuts had to launch
  it (under a second). Holdall did not come to the front. Launched that way, its windows didn't reach the screen (below).
- **Files arrive as the originals, security-scoped.** An intent's file parameter carries the file's own path (prefixed
  `/.nofollow`). It can't be read until access is started; then the file, a folder or a 200 MB file can be read with no
  copy. A security-scoped bookmark made then still resolves, with access, once that access has ended. Text sent as a
  file is a temporary `text.txt` in Shortcuts' own storage.

Measured on 2026-11-04 with test copies under their own bundle IDs (Debug configuration, without `get-task-allow`), what
signing does to a sandbox container, the app's data folder:

| Step | The app | Its shelves | Other programs, the terminal included |
|---|---|---|---|
| Ad-hoc | runs | fine | can read the folder |
| Re-signed with the team, opened normally | runs, no dialog | all kept, a bookmark to an outside file included | **refused** ("Operation not permitted") |
| New binary, same team, started in the background by a link | runs, under 2 s | kept | refused |
| Back to ad-hoc | runs | kept | **still refused**; the mark on the folder can't be removed |
| Brand-new folder, team-signed from the start | runs | | **refused from the first launch** |

So the app's own data is safe through every step, and outside access is lost for good the first time a team-signed build
opens the folder. macOS marks the folder (`com.apple.macl`) and the kernel refuses other programs. Any properly signed
build does this, so the first real release would have it whatever is decided here.

Also seen once, in the first trial: a team-signed build's first ever start, launched in the background by Shortcuts, was
refused its existing folder ("user declined consent"). That didn't happen when it was first opened normally.

Not measured: Release configuration, a Developer ID signature, a login item across the change, a renewed certificate, and
what Spotlight and Siri send when they run an action (a reopen event from them still opens a shelf).

## Decision

### Actions

All run without opening a window of Holdall's own, and none needs a setting.

| Action | Does |
|---|---|
| New Shelf | Opens an empty shelf where Settings says new shelves open, as ⌃⌥⌘N does. |
| Add to Shelf | Puts files, folders, text and pictures on a new shelf, or on a pinned shelf chosen in the action. |
| Add Links to Shelf | Puts web links on a new shelf, or on a pinned shelf chosen in the action. |
| Show Pinned Shelf | Shows a pinned shelf, or brings it to the front. |
| Reopen Last Shelf | Reopens the most recently closed shelf, as ⌃⌥⌘R does. |
| Close All Shelves | As ⌃⌥⌘W: shelves go to Recent, pinned ones are hidden. |

- **Pinned shelves are an entity** (`AppEntity`): Shortcuts lists them by name and keeps their id, so a renamed shelf
  stays chosen. Unlike a link (ADR 0016), an action may add to a pinned shelf found by name: the user picks it in their
  own shortcut, a web page can't.
- **Files are consented here.** The user chose what a shortcut passes, as with a drop or a service (ADR 0017), and the
  system grants access to exactly that. So Add to Shelf does what a drop does: a file or folder outside Shortcuts'
  storage goes on the shelf as itself (a `userFile`), and the shelf holds its access as it does for a restored shelf
  (`SecurityScopedAccess`); its bookmark is made while access is held, so it reopens from Recent. Anything else (text,
  a picture or file that exists only in Shortcuts' temporary storage, or no path at all) is written to Holdall's
  storage, as dropped text and pictures are (ADR 0004). Which happens, and the path without its `/.nofollow`, is
  decided in `ShelfCore` and tested.
- **Web links are an action of their own.** A link passed to Add to Shelf's files never arrived in testing: Shortcuts
  tries to turn it into a file. Add Links to Shelf takes the address itself and goes where dropped links go, with their
  titles and previews (ADR 0005). Only `http` and `https`, as with a drop.
- **The commands are the ones links use where they overlap** (`ShelfCommand`: new, reopen, show, add text and links),
  and carried out the same way, with one difference: the person running a shortcut is there, so a refusal is an
  error Shortcuts shows ("No pinned shelf called Taxes"), not a silent log line. Reopen behaves as ⌃⌥⌘R (it may mount
  a drive), not as a link's reopen.
- **Close All is the one action that closes.** Links never close anything (ADR 0016) because any page can send one;
  an action runs only from the user's own shortcut, and closing is undone from Recent.
- **No rate limit.** A shortcut that loops does what its author wrote; other apps can't run an action, only a shortcut
  the user made.
- **App Shortcuts:** New Shelf and Reopen Last Shelf are offered to Spotlight and Siri with no setup ("New shelf in
  Holdall"), as `AppShortcutsProvider` phrases.
- An action that arrives before launching has finished waits for it, as links do.
- **Holdall undoes how Shortcuts launches it.** Shortcuts starts an app hidden, with the `prohibited` policy: the action
  runs and its shelf exists, but no window reaches the screen, the menu bar icon included, until it quits. So at launch it
  asks for the `accessory` policy, what `LSUIElement` gives any other launch, and unhides itself without taking focus.
- **An action that does part of its job says so.** What could be added is added, then the action fails with a message
  naming what wasn't ("couldn't read 2 of the items"). A hidden pinned shelf can fail to show after the action has
  returned. The Mac beeps, and files already received, including materialized text and pictures, go on a regular
  shelf with their access intact. Links still require the chosen pin (ADR 0016).
- **A reopen event from Shortcuts doesn't open a shelf** (`ReopenEvent`). Shortcuts' runner sends one on its way to an
  action, which opened an empty shelf beside whatever the action did. In about a third of 20 runs the runner couldn't be
  named yet, as `open` from the command line can't, so an unnamed sender waits 250 ms: for a name, or for an action to
  start, measured about 70 ms behind its event. Over 30 runs that left no extra shelf, and `open` still opens one.

### Signing

- **`make install` signs with the keychain's "Apple Development" identity** when there is exactly one, taking its team
  from the certificate. Nothing personal is committed: `project.yml` stays ad-hoc, which is what CI and anyone without an
  identity get. Their builds work as before, without Shortcuts actions; the app logs once at launch that it has no team.
- **It won't silently drop the signature.** If the installed copy has a team and this Mac has no single valid identity (an
  expired certificate, or two during a renewal), `make install` stops and says so. It also reads the team of what was
  built, and stops if that isn't what it asked for. `HOLDALL_INSTALL_ADHOC=1 make install` installs ad-hoc on request,
  which is also the way back if a signature misbehaves.
- **Debug builds stay ad-hoc**, so their folder stays readable for the snapshot and other QA checks. They run each action's
  `perform` in-process (below), which needs no team.
- **The Debug folder the trial already locked is replaced:** the user deletes it in Finder, or Debug builds move to a new
  bundle ID (ADR 0008) if Finder can't.
- **End-to-end Shortcuts checks use a signed test copy with a bundle ID of its own** (`make qa-signed`). Its folder is
  locked from the start, but there is nothing in it to inspect: logs still work.
- Releases are still signed with Developer ID (ADR 0002), which has a team.

## Consequences

- The installed copy moves from ad-hoc to the team signature at the next `make install`. Its first start is `open`, the
  path that worked. Before that, `make install` copies its data folder once to `~/Library/Application Support/Holdall
  Backups`, if it can still be read, and always says what happened; a copy that fails stops the install, under a
  `.partial` name that is then removed. If the new signature misbehaves, installing ad-hoc gets the app back with its shelves.
- From then on the terminal can't read the installed copy's folder, and neither can a script or an agent working from it.
  Logs and the app itself are unaffected. Giving the terminal Full Disk Access may allow reads; that isn't tested and is
  the user's choice, and no feature depends on it (ADR 0002).
- `codesign` asks for the keychain's permission to use the signing key; "Always Allow" stops it asking at every install.
- macOS asks once per shortcut before it first runs an action ("Allow"), and a shortcut run without anyone there waits on
  that. While the display sleeps a closing shelf finishes its fade only when it wakes, so a shelf closed by an overnight
  automation goes away then. `shortcuts run` with no `-i` waits on standard input if it is open, so scripts give it
  `</dev/null`: that, not Holdall or the system, was what stalled runs during testing.
- The installed login item is checked by hand after the first signed install, and turned on again if macOS dropped it.
- The Apple Development certificate on this Mac expires on February 22, 2027. Renewing it keeps the team, so the folder
  should stay usable; that isn't tested. Moving to Developer ID later may ask about the folder once more.
- QA: `-HoldallDebugIntents YES` runs each action's `perform` in the app, with files, folders, text, a pinned shelf by
  id and by name, and refusals, and logs `Intent check` lines. End to end, `Scripts/qa/shortcuts.py` writes signed
  shortcuts that call each action; the user imports them once, then `shortcuts run "Holdall QA …"` drives them.
- Not decided here: a share extension (v0.3, later), and returning the shelf as a result for later actions.
