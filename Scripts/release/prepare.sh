#!/bin/bash
# Prepares the release commit for version $1: sets it in project.yml, raises the build number, and turns CHANGELOG.md's
# Unreleased section into that version's. Changes those two files and nothing else; docs/RELEASING.md says what follows.
set -euo pipefail

cd "$(git rev-parse --show-toplevel)"
version=${1:-}
fail() {
	echo "$1" >&2
	exit 1
}

[[ "$version" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] ||
	fail "Give a version such as 0.4.0: make release-prepare VERSION=0.4.0"
[ -z "$(git status --porcelain)" ] || fail "Commit or stash your changes first: the release commit holds only the version."
! git rev-parse -q --verify "refs/tags/v$version" >/dev/null || fail "v$version is tagged already."

setting() { sed -n "s/^ *$1: \"\(.*\)\"\$/\1/p" project.yml; }
current=$(setting MARKETING_VERSION)
build=$(setting CURRENT_PROJECT_VERSION)
[ -n "$current" ] && [[ "$build" =~ ^[1-9][0-9]*$ ]] || fail "Couldn't read the version in project.yml."
[ "$version" != "$current" ] && [ "$(printf '%s\n' "$current" "$version" | sort -V | tail -1)" = "$version" ] ||
	fail "$version isn't newer than $current."
Scripts/release/notes.sh Unreleased >/dev/null

sed -i '' \
	-e "s/^\( *MARKETING_VERSION: \)\".*\"\$/\1\"$version\"/" \
	-e "s/^\( *CURRENT_PROJECT_VERSION: \)\".*\"\$/\1\"$((build + 1))\"/" project.yml
sed -i '' "s/^## \[Unreleased\]\$/## [Unreleased]\\
\\
## [$version] - $(date +%Y-%m-%d)/" CHANGELOG.md

[ "$(setting MARKETING_VERSION)" = "$version" ] || fail "Couldn't change project.yml."
Scripts/release/notes.sh "$version" >/dev/null
echo "Ready for $version (build $((build + 1))). Read \`git diff\`, then follow docs/RELEASING.md from step 2."
