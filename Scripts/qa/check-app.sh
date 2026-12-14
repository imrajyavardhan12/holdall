#!/bin/bash
# Runs the Debug app's scripted checks one after another (`make check-app`), each in a launch of its own, and fails
# if one logs UNEXPECTED, crashes, or never reaches its end line. Only checks that need no real mouse or keyboard:
# drag tests and the settings check send real input and stay by hand (CLAUDE.md).
#
#     Scripts/qa/check-app.sh <HoldallDebug.app> <bundle ID> [check ...]
#
# A pass means nothing unexpected was logged. The dock, pin, placement and notch checks log what happened beside what
# should have, without a verdict of their own, and the snapshot check writes pictures: those still want reading.
# It opens shelves on screen and beeps (the restore check, three times). `memory` holds a list open for a minute,
# which a click elsewhere collapses: don't click while it runs.
set -euo pipefail

app=$1
id=$2
shift 2
all="snapshot dock pin placement notch links services share intents restore quit late promise memory stalls hung watch actions ux"
checks=${*:-$all}

# Each check's launch arguments, the log line it ends with, and how long it may take.
describe() {
	case $1 in
	snapshot) arguments="-HoldallDebugSnapshot YES" end="Debug snapshots written" seconds=90 ;;
	dock) arguments="-HoldallDebugDock YES" end="Dock check done" seconds=60 ;;
	pin) arguments="-HoldallDebugPin YES" end="Pin check done" seconds=60 ;;
	placement) arguments="-HoldallDebugPlacement YES" end="Placement check done" seconds=60 ;;
	notch) arguments="-HoldallDebugNotch YES" end="Notch check done" seconds=30 ;;
	links) arguments="-HoldallDebugLinks YES" end="Link check done" seconds=90 ;;
	services) arguments="-HoldallDebugServices YES" end="Service check done" seconds=60 ;;
	share) arguments="-HoldallDebugShare YES" end="Share check done" seconds=60 ;;
	intents) arguments="-HoldallDebugIntents YES" end="Intent check done" seconds=90 ;;
	restore) arguments="-HoldallDebugRestore YES" end="Restore check done" seconds=120 ;;
	quit) arguments="-HoldallDebugQuit YES" end="Quit check done" seconds=120 ;;
	late) arguments="-HoldallDebugLate YES" end="Late check done" seconds=90 ;;
	promise) arguments="-HoldallDebugPromise YES" end="Promise check done" seconds=90 ;;
	memory) arguments="-HoldallDebugMemory many" end="Memory check done" seconds=240 ;;
	watch) arguments="-HoldallDebugWatch YES" end="Watch check done" seconds=120 ;;
	actions) arguments="-HoldallDebugActions YES" end="Actions check done" seconds=120 ;;
	ux) arguments="-HoldallDebugUX YES" end="UX check done" seconds=60 ;;
	stalls) arguments="-HoldallDebugStalls YES" end="Stall check done" seconds=180 ;;
	hung) arguments="-HoldallDebugHung YES" end="Hung check done" seconds=150 ;;
	*)
		echo "No check called $1. There are: $all" >&2
		exit 2
		;;
	esac
}

executable=$(/usr/libexec/PlistBuddy -c "Print :CFBundleExecutable" "$app/Contents/Info.plist")
logged() {
	/usr/bin/log show --start "$1" --style compact --predicate "subsystem == \"$id\"" 2>/dev/null
}

for check in $checks; do describe "$check"; done

failed=""
for check in $checks; do
	describe "$check"
	pkill -9 -x "$executable" 2>/dev/null || true
	sleep 1
	started=$(date "+%Y-%m-%d %H:%M:%S")
	# shellcheck disable=SC2086
	open -n "$app" --args $arguments
	outcome="never reached \"$end\" in $seconds s"
	deadline=$((SECONDS + seconds))
	sleep 2
	while [ $SECONDS -lt $deadline ]; do
		if logged "$started" | grep -q "$end"; then
			outcome=ok
			break
		fi
		if ! pgrep -x "$executable" >/dev/null; then
			outcome="the app quit before \"$end\" (a crash?)"
			break
		fi
		sleep 2
	done
	unexpected=$(logged "$started" | grep "UNEXPECTED" | sed 's/^.*\] //' || true)
	if [ -n "$unexpected" ]; then outcome="logged UNEXPECTED"; fi
	if [ "$outcome" = ok ]; then
		echo "ok      $check"
	else
		echo "FAILED  $check: $outcome"
		[ -z "$unexpected" ] || echo "$unexpected" | sed 's/^/          /'
		failed="$failed $check"
	fi
done
pkill -9 -x "$executable" 2>/dev/null || true

if [ -n "$failed" ]; then
	echo "Failed:$failed. Logs: /usr/bin/log show --last 10m --predicate 'subsystem == \"$id\"'"
	exit 1
fi
echo "All checks passed: $checks"
