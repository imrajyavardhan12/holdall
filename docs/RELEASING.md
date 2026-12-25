# Releasing Holdall

`project.yml` holds the version, `CHANGELOG.md` the notes. A tag makes GitHub build, check and draft a release; a
person publishes it. Why it works this way: [ADR 0025](adr/0025-releases-without-a-developer-id.md).

## Each release

1. **Prepare**, on a branch from an up-to-date `main`:

   ```sh
   make release-prepare VERSION=0.4.0
   git diff
   git commit -am "Release 0.4.0"
   make lint test dist check-app
   ```

   The first command sets the version, raises the build number and dates the changelog's Unreleased section, which
   becomes the release notes: edit it for people who use Holdall before committing.

2. **Merge** it into `main` through a pull request, once CI passes.

3. **Tag** the merged commit:

   ```sh
   git switch main && git pull
   git tag -a v0.4.0 -m "Holdall 0.4.0"
   git push origin v0.4.0
   ```

   The Release workflow checks that the tag matches the version and is on `main`, then lints, tests, packages, verifies,
   launches the disk image on three kinds of Mac, and drafts the release.

4. **Try the draft.** Download its `.dmg` in a browser, so that macOS treats it as a user's download, on a Mac or user
   account without your daily copy:

   - the steps in the release notes get it open
   - a shake while dragging a file opens a shelf, and the file drags back out
   - quit and reopen: pinned and recent shelves are there
   - over the previous release: its shelves are still there
   - on macOS 14, when you have one: GitHub can't test it

5. **Publish** the draft on GitHub. Nobody can see it before that.

6. **Update the Homebrew cask.** In [homebrew-tap](https://github.com/imrajyavardhan12/homebrew-tap), set `version` and
   `sha256` in `Casks/holdall.rb`, the latter from the release's `SHA256SUMS`, and push. Then
   `brew audit --cask --online imrajyavardhan12/tap/holdall` checks the download against it.

The copy you use every day can stay on `make install`, which also has Shortcuts actions.

## When something goes wrong

- **The workflow failed:** re-run it if GitHub was at fault; it replaces its own draft. For a fault in Holdall, delete
  the tag (`git push origin :v0.4.0 && git tag -d v0.4.0`), fix it on `main`, and tag again. Only before publishing.
- **A published release is bad:** never replace its files. Release the next patch version. If it can harm files, also
  mark it as a pre-release at once, so that "Check for Updates…" and the latest-release link go back to the one before.

## Trying the pipeline

- `make dist` packages the last commit into `.build/dist` and verifies it. Don't open that app on a Mac with Holdall
  installed: it has the same bundle ID, and so the same shelves.
- Run the Release workflow by hand (Actions › Release › Run workflow) for everything but the draft. GitHub shows the
  button once the workflow is on `main`.

## Before the first release

Once, in the repository's settings (done on 2026-12-24):

- [x] Make the repository public. Downloads and attestations need it, and it can't really be undone.
- [x] Settings › General › Releases: turn on release immutability, so published files can't be swapped.
- [x] Settings › Rules: protect `main` (pull request, passing CI) and `v*` tags.
- [x] Settings › Security: turn on private vulnerability reporting, which `SECURITY.md` points to.

## With an Apple Developer membership

Then, in this order, each tried on a draft before it is published:

1. Create a Developer ID Application certificate. Put it and a notary API key in a GitHub environment that only `v*`
   tags can use and that asks for approval.
2. In `Scripts/release/package.sh`, sign with it and a secure timestamp, submit the disk image with `notarytool`, and
   staple the ticket. In `verify.sh`, expect that authority instead of `adhoc`, and add `spctl` and `stapler validate`.
3. Check that an existing copy's shelves survive the change of signature (ADR 0018), starting from a backup.
4. Remove the System Settings steps from the README, `Scripts/release/install-notes.md` and the disk image.
5. Decide on Sparkle in an ADR, with the sandbox exceptions it needs, and offer the cask to
   Homebrew's own list.
