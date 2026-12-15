#!/bin/bash
# Installs the app from disk image $1 into a scratch folder, launches it, has a link open a shelf, and quits it: that a
# release runs at all on this macOS and this processor. For CI, whose machines are thrown away: the app would use the
# shelves of a Holdall installed here, so elsewhere it runs only for a trial bundle ID.
set -euo pipefail

image=$1
work=$(mktemp -d)
mount="$work/mount"
app="$work/Holdall.app"
cleanup() {
	hdiutil detach -quiet "$mount" 2>/dev/null || true
	rm -rf "$work"
}
trap cleanup EXIT

hdiutil attach -quiet -nobrowse -readonly -mountpoint "$mount" "$image"
ditto "$mount/Holdall.app" "$app"
hdiutil detach -quiet "$mount"
id=$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")
scheme=$(plutil -extract CFBundleURLTypes.0.CFBundleURLSchemes.0 raw "$app/Contents/Info.plist")
if [ -z "${CI:-}" ] && [ "$id" = io.github.imrajyavardhan12.Holdall ]; then
	echo "Not on this Mac: it would run on the installed Holdall's shelves." >&2
	exit 1
fi

pid() { pgrep -f "$app/Contents/MacOS/Holdall" || true; }
logged() { /usr/bin/log show --start "$started" --style compact --predicate "subsystem == \"$id\"" 2>/dev/null || true; }
fail() {
	echo "FAILED  $1 ($(sw_vers -productVersion), $(uname -m))" >&2
	logged | tail -30 >&2
	find ~/Library/Logs/DiagnosticReports -name 'Holdall*' -newer "$work/started" -exec head -c 4000 {} + >&2 || true
	[ -z "$(pid)" ] || kill -9 "$(pid)"
	exit 1
}

touch "$work/started"
started=$(date "+%Y-%m-%d %H:%M:%S")
open -n "$app"
for _ in $(seq 30); do
	[ -z "$(pid)" ] || break
	sleep 1
done
launched=$(pid)
[ -n "$launched" ] || fail "it didn't launch"

open -a "$app" "$scheme://add?text=Hello"
for _ in $(seq 60); do
	if grep -q "Link carried out" <<<"$(logged)"; then break; fi
	sleep 1
done
grep -q "Link carried out" <<<"$(logged)" || fail "a link didn't open a shelf"
[ "$(pid)" = "$launched" ] || fail "it crashed"

"$(dirname "$0")/../quit-app.sh" "$id" || fail "it didn't quit"
echo "Launched, opened a shelf and quit on macOS $(sw_vers -productVersion), $(uname -m)"
