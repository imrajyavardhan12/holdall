#!/bin/bash
# Checks a disk image the way a user gets it, against what this commit says it should be: $1, or the one `make dist` made.
# Every promise a release makes about itself belongs here. HOLDALL_EXPECTED_ID is for trial builds.
set -euo pipefail

cd "$(git rev-parse --show-toplevel)"
setting() { sed -n "s/^ *$1: \"\(.*\)\"\$/\1/p" project.yml; }
version=$(setting MARKETING_VERSION)
image=${1:-.build/dist/Holdall-$version.dmg}
id=${HOLDALL_EXPECTED_ID:-io.github.imrajyavardhan12.Holdall}

work=$(mktemp -d)
mount="$work/mount"
cleanup() {
	hdiutil detach -quiet "$mount" 2>/dev/null || true
	rm -rf "$work"
}
trap cleanup EXIT
failed=false
check() { # what, found, expected
	if [ "$2" = "$3" ]; then
		echo "ok      $1"
	else
		echo "FAILED  $1: \"$2\", not \"$3\""
		failed=true
	fi
}

(cd "$(dirname "$image")" && shasum -a 256 --check --quiet SHA256SUMS)
hdiutil attach -quiet -nobrowse -readonly -mountpoint "$mount" "$image"
app="$mount/Holdall.app"
share="$app/Contents/PlugIns/HoldallShare.appex"
check "a link to Applications" "$(readlink "$mount/Applications")" /Applications
check "nothing else in the image" "$(find "$mount" -mindepth 1 -maxdepth 1 ! -name '.*' | wc -l | tr -d ' ')" 3

examine() { # bundle, executable, bundle ID, entitlements file
	local name plist="$1/Contents/Info.plist" program="$1/Contents/MacOS/$2" signature
	name=$(basename "$1")
	info() { plutil -extract "$1" raw "$plist"; }
	check "$name: bundle ID" "$(info CFBundleIdentifier)" "$3"
	check "$name: version" "$(info CFBundleShortVersionString)" "$version"
	check "$name: build" "$(info CFBundleVersion)" "$(setting CURRENT_PROJECT_VERSION)"
	check "$name: oldest macOS" "$(info LSMinimumSystemVersion)" "$(setting MACOSX_DEPLOYMENT_TARGET)"
	check "$name: Macs" "$(lipo -archs "$program" | tr ' ' '\n' | sort | xargs)" "arm64 x86_64"

	signature=$(codesign -dv "$1" 2>&1)
	check "$name: hardened runtime" "$(grep -c 'flags=.*runtime' <<<"$signature")" 1
	# Signed by anyone's own certificate, a release would carry their name and stop validating when it expires.
	check "$name: signature" "$(sed -n 's/^Signature=//p' <<<"$signature")" adhoc
	# The whole list, so that one added by a build setting or by Xcode (a debugger's access) shows.
	codesign -d --entitlements - --xml "$1" 2>/dev/null | plutil -convert xml1 -o "$work/found" -
	plutil -convert xml1 -o "$work/wanted" "$4"
	check "$name: entitlements" "$(cat "$work/found")" "$(cat "$work/wanted")"
	# nm and strings, not a pipe into grep -q: closing it early would count as a failure.
	{ strings -a "$program" && nm -ap "$program"; } >"$work/text" 2>/dev/null
	# "OSO" entries name the object files it was linked from.
	check "$name: paths of the Mac that built it" "$(grep -cE '/Users/| OSO ' "$work/text" || true)" 0
	check "$name: debug checks" "$(grep -c 'HoldallDebug' "$work/text" || true)" 0
}
examine "$app" Holdall "$id" App/Holdall.entitlements
examine "$share" HoldallShare "$id.Share" App/ShareExtension/Share.entitlements
check "signatures" "$(codesign --verify --deep --strict "$app" 2>&1 && echo valid)" valid

if $failed; then
	echo "$image isn't fit to release." >&2
	exit 1
fi
echo "Verified $image: $version ($(setting CURRENT_PROJECT_VERSION))"
