#!/bin/bash
# Builds the last commit as a release: a universal app in a disk image, its debug symbols, and their checksums, in
# .build/dist. Ad-hoc signed, not notarized (ADR 0025). Arguments go to xcodebuild, such as a bundle ID for a trial.
set -euo pipefail

cd "$(git rev-parse --show-toplevel)"
# What is released is a commit anyone can check out, never this folder's leftovers.
if [ -n "$(git status --porcelain)" ]; then
	echo "Commit or stash your changes first: a release is built from a commit." >&2
	exit 1
fi

version=$(sed -n 's/^ *MARKETING_VERSION: "\(.*\)"$/\1/p' project.yml)
dist=.build/dist
work=.build/package
rm -rf "$dist" "$work"
mkdir -p "$dist" "$work/image"

# `archive` strips the symbols, and with them the paths of the Mac that built it. A fresh folder: nothing stale ships.
xcodegen generate --quiet
xcodebuild -project Holdall.xcodeproj -scheme Holdall -configuration Release -quiet \
	-destination "generic/platform=macOS" -derivedDataPath "$work/DerivedData" -archivePath "$work/Holdall.xcarchive" \
	archive ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO "$@"

ditto "$work/Holdall.xcarchive/Products/Applications/Holdall.app" "$work/image/Holdall.app"
ln -s /Applications "$work/image/Applications"
cp "Scripts/release/If Holdall won't open.txt" "$work/image/"

image="$dist/Holdall-$version.dmg"
# hdiutil now and then finds its own volume busy, most often on CI.
for attempt in 1 2 3; do
	if hdiutil create -quiet -volname "Holdall $version" -srcfolder "$work/image" -fs HFS+ -format UDZO -ov "$image"; then
		break
	fi
	[ "$attempt" -lt 3 ] || exit 1
	sleep 5
done

ditto -c -k "$work/Holdall.xcarchive/dSYMs" "$dist/Holdall-$version-dSYMs.zip"
(cd "$dist" && shasum -a 256 Holdall-* >SHA256SUMS)
echo "Packaged $(git rev-parse --short HEAD) as $image"
