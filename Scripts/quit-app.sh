#!/bin/bash
# Quits the running app with bundle ID $1 normally, so its open shelves are archived: a force-quit would lose them,
# and storage cleanup could then delete their item copies. Prints $2, if given, when there is something to quit.
set -euo pipefail

id=$1
running() { [ -n "$(lsappinfo find bundleid="$id")" ]; }

running || exit 0
[ -z "${2:-}" ] || echo "$2"
if ! osascript -e "tell application id \"$id\" to quit" >/dev/null; then
	echo "Couldn't ask $id to quit (see the error above)." >&2
	exit 1
fi
for _ in $(seq 50); do
	running || exit 0
	sleep 0.2
done
echo "$id is still running: quit it, then try again." >&2
exit 1
