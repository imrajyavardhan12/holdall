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

make -C "$src" lint test release
product="$src/.build/Release/Build/Products/Release/Holdall.app"
codesign --verify --strict "$product"
# Only the installed copy should carry the release bundle ID, or LaunchServices may open another one instead. The
# product is registered only when Xcode chose to, so not finding it is fine.
"$lsregister" -u "$product" 2>/dev/null || true

# Staged outside ~/Applications, which LaunchServices watches and would register the copy in.
staged="$repo/.build/install/Holdall.app"
rm -rf "$staged"
ditto "$product" "$staged"
mkdir -p "$(dirname "$app")"

"$repo/Scripts/quit-app.sh" "$id"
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
echo "Installed $(git -C "$repo" rev-parse --short HEAD) at $app."
