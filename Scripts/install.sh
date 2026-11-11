#!/bin/bash
# Checks and builds HEAD, then installs it as the copy in daily use, ~/Applications/Holdall.app (ADR 0008). Run it
# through `make install`.
#
# HEAD is built in a worktree of its own, so work in progress never reaches the installed copy, and with HEAD's own
# Makefile, so how a commit is checked and built comes from that commit. The worktree is kept between installs:
# checking out the next commit changes only the files it touches, so builds are incremental.
set -euo pipefail

repo=$(git rev-parse --show-toplevel)
src="$repo/.build/install/src"
app="$HOME/Applications/Holdall.app"
id=io.github.imrajyavardhan12.Holdall
head=$(git -C "$repo" rev-parse HEAD)
lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

if ! git -C "$repo" diff --quiet HEAD || [ -n "$(git -C "$repo" ls-files --others --exclude-standard)" ]; then
	echo "Installing $(git -C "$repo" rev-parse --short HEAD); uncommitted changes are left out."
fi

# Reuses the directory only when git confirms it is that worktree: in a plain directory git would find the main
# checkout above it, and a forced checkout there would discard its uncommitted changes.
git -C "$repo" worktree prune
if [ -f "$src/.git" ] && [ "$(git -C "$src" rev-parse --show-toplevel 2>/dev/null)" = "$src" ]; then
	if ! { git -C "$src" checkout --quiet --force --detach "$head" && git -C "$src" clean -fdq; }; then
		echo "Couldn't update the install worktree: remove $src and run again." >&2
		exit 1
	fi
else
	rm -rf "$src"
	git -C "$repo" worktree prune
	git -C "$repo" worktree add --quiet --detach "$src" "$head"
fi

# Signed with a team when this Mac has the identity, for Shortcuts actions; ad-hoc otherwise (ADR 0018).
team=$("$repo/Scripts/signing-team.sh")
# An ad-hoc build over a signed one would stop every Shortcuts action, with only a log line to say why: only on request.
installed_team=$(codesign -dv "$app" 2>&1 | sed -n 's/^TeamIdentifier=//p' || true)
if [ -n "${HOLDALL_INSTALL_ADHOC:-}" ]; then
	team=""
elif [ -z "$team" ] && [ -n "$installed_team" ] && [ "$installed_team" != "not set" ]; then
	echo "The installed Holdall is signed for team $installed_team, but this Mac doesn't have exactly one valid" >&2
	echo "Apple Development identity (security find-identity -v -p codesigning). Nothing was installed." >&2
	echo "To install without Shortcuts actions anyway: HOLDALL_INSTALL_ADHOC=1 make install" >&2
	exit 1
fi
make -C "$src" lint test release SIGNING_TEAM="$team"
product="$src/.build/Release/Build/Products/Release/Holdall.app"
codesign --verify --deep --strict "$product"
# What was built, not what was asked for: an older commit's Makefile doesn't pass the team on.
built_team=$(codesign -dv "$product" 2>&1 | sed -n 's/^TeamIdentifier=//p' || true)
if [ "$built_team" = "not set" ]; then built_team=""; fi
if [ "$built_team" != "$team" ]; then
	echo "Asked for team '$team' but this commit built '$built_team'. Nothing was installed." >&2
	echo "To install it as it built, if that is ad-hoc: HOLDALL_INSTALL_ADHOC=1 make install" >&2
	exit 1
fi
# The share extension inside it (ADR 0019) is signed as the app is, and sandboxed: macOS won't run one that isn't.
# An older commit has none.
share="$product/Contents/PlugIns/HoldallShare.appex"
if [ -d "$share" ]; then
	share_team=$(codesign -dv "$share" 2>&1 | sed -n 's/^TeamIdentifier=//p' || true)
	if [ "$share_team" = "not set" ]; then share_team=""; fi
	if [ "$share_team" != "$built_team" ]; then
		echo "The app built for team '$built_team' but its share extension for '$share_team'. Nothing was installed." >&2
		exit 1
	fi
	sandboxed=$(codesign -d --entitlements - --xml "$share" 2>/dev/null |
		plutil -extract 'com\.apple\.security\.app-sandbox' raw - 2>/dev/null || true)
	if [ "$sandboxed" != "true" ]; then
		echo "The share extension isn't sandboxed, so macOS wouldn't run it. Nothing was installed." >&2
		exit 1
	fi
fi
# Only the installed copy should carry the release bundle ID, or LaunchServices may open another one instead. The
# product is registered only when Xcode chose to, so not finding it is fine.
"$lsregister" -u "$product" 2>/dev/null || true

# Staged outside ~/Applications, which LaunchServices watches and would register the copy in.
staged="$repo/.build/install/Holdall.app"
rm -rf "$staged"
ditto "$product" "$staged"
mkdir -p "$(dirname "$app")"

"$repo/Scripts/quit-app.sh" "$id"

# While the app's data folder can still be copied (ADR 0018), with the app quit so its shelves are saved.
if [ -n "$team" ] && ! "$repo/Scripts/backup-before-signing.sh" "$id"; then
	if [ -e "$app" ]; then open "$app"; fi
	echo "Couldn't back up Holdall's data, so nothing was installed: ditto's message above names the file." >&2
	exit 1
fi

# Swaps the new app in; if that fails, puts back the one this run moved aside.
moved_aside=false
if [ -e "$app" ]; then
	rm -rf "$app.old"
	mv "$app" "$app.old"
	moved_aside=true
fi
if ! mv "$staged" "$app"; then
	if $moved_aside; then
		mv "$app.old" "$app"
		open "$app"
	fi
	echo "Couldn't move the new app into place; the old one is back." >&2
	exit 1
fi
rm -rf "$app.old"
open "$app"
if [ -n "$built_team" ]; then signature="signed for team $built_team"; else signature="ad-hoc signed"; fi
echo "Installed $(git -C "$repo" rev-parse --short HEAD) at $app, $signature."
# macOS lists a new share extension turned off; "+" in pluginkit's list means the user turned it on.
if [ -d "$app/Contents/PlugIns/HoldallShare.appex" ] && ! pluginkit -m -i "$id.Share" 2>/dev/null | grep -q "^+"; then
	echo "To see Holdall in Share menus, turn it on once: System Settings › General › Login Items & Extensions › Sharing."
fi
