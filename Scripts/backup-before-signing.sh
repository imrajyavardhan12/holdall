#!/bin/bash
# Copies the data of the app with bundle ID $1 aside, for `make install`, while that can still be done. The first
# team-signed start locks an app's data folder against everything else, for good (ADR 0018). So this looks at the folder,
# not at any signature, says what it did in every case, and fails if a copy can't be completed, leaving nothing behind.
# A copy goes under a `.partial` name until it is whole, and one whole copy is enough.
set -euo pipefail

container="$HOME/Library/Containers/$1"
library="$container/Data/Library"
root="$HOME/Library/Application Support/Holdall Backups"

[ -e "$container" ] || exit 0

for earlier in "$root"/before-signing-*; do
	if [ -d "$earlier" ] && [[ "$earlier" != *.partial ]]; then
		echo "Holdall's data was backed up earlier: $earlier."
		exit 0
	fi
done

if ! ls "$library" >/dev/null 2>&1; then
	echo "No backup of Holdall's data: its folder can't be read. A signed copy has already locked it, or this shell isn't allowed in."
	exit 0
fi

folders=()
for folder in "Application Support" Preferences; do
	if [ -d "$library/$folder" ]; then folders+=("$folder"); fi
done
if [ "${#folders[@]}" = 0 ]; then
	echo "No backup of Holdall's data: there is nothing in its folder yet."
	exit 0
fi

backup="$root/before-signing-$(date +%Y%m%d-%H%M%S)"
# An earlier failure's leftovers, and this one's if it fails: on a full disk they would be what's filling it.
rm -rf "$root"/before-signing-*.partial
trap 'rm -rf "$backup.partial"' EXIT
mkdir -p "$backup.partial"
for folder in "${folders[@]}"; do
	ditto "$library/$folder" "$backup.partial/$folder"
done
mv "$backup.partial" "$backup"
trap - EXIT
echo "Backed up Holdall's data to $backup."
