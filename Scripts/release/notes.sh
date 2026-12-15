#!/bin/bash
# Prints CHANGELOG.md's section for $1 ("0.4.0" or "Unreleased"), without its heading. Fails when it is missing or empty.
set -euo pipefail

cd "$(dirname "$0")/../.."
notes=$(awk -v heading="## [$1]" '
	/^## / { wanted = (index($0, heading) == 1); next }
	wanted' CHANGELOG.md)
if [ -z "${notes//[[:space:]]/}" ]; then
	echo "CHANGELOG.md has nothing under \"## [$1]\"." >&2
	exit 1
fi
printf '%s\n' "$notes" | sed '/./,$!d'
