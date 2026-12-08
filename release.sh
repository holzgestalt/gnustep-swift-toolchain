#!/bin/sh
# Publishes the archives in dist/ as a GitHub release of this repository, with
# the GitHub CLI (gh auth login first).
#
# The release is named after the swift commit in sources.conf
# (gnustep-swift-<id>).  It is made by the first run; later runs, from the
# other platforms' builds, add their archives to it.  An archive that is
# already there is replaced.
#
# Usage: ./release.sh [--dist DIR] [--draft]
set -eu

HERE=$(cd "$(dirname "$0")" && pwd)
DIST=$HERE/dist
DRAFT=""

while [ $# -gt 0 ]; do
  case "$1" in
    --dist) DIST=$2; shift 2 ;;
    --draft) DRAFT=--draft; shift ;;
    -h|--help) sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "error: unknown option $1" >&2; exit 1 ;;
  esac
done

command -v gh >/dev/null 2>&1 || { echo "error: needs the GitHub CLI, gh" >&2; exit 1; }
ID=$(awk '$1 == "swift" { print $3 }' "$HERE/sources.conf" | cut -c1-10)
TAG=gnustep-swift-$ID

set -- "$DIST"/gnustep-swift-$ID-*.tar.xz
[ -f "$1" ] || { echo "error: no gnustep-swift-$ID archive in $DIST: run ./build.sh" >&2; exit 1; }
for archive; do
  [ -f "$archive.sha256" ] || { echo "error: $archive has no .sha256" >&2; exit 1; }
  (cd "$(dirname "$archive")" && { sha256sum -c "$(basename "$archive").sha256" 2>/dev/null \
    || shasum -a 256 -c "$(basename "$archive").sha256"; } >/dev/null) \
    || { echo "error: $archive doesn't match its checksum" >&2; exit 1; }
done

cd "$HERE"
if ! gh release view "$TAG" >/dev/null 2>&1; then
  notes=$(mktemp)
  trap 'rm -f "$notes"' EXIT
  {
    echo "Swift with Objective-C interop for GNUstep's runtime (libobjc2), built from:"
    echo
    echo '```'
    grep -v '^[[:space:]]*\(#\|$\)' sources.conf | awk '{ printf "%-38s %s@%s\n", $1, $2, substr($3, 1, 10) }'
    echo '```'
    echo
    echo "Each archive holds a toolchain in usr/; see the README."
  } > "$notes"
  gh release create "$TAG" $DRAFT --title "GNUstep Swift $ID" --notes-file "$notes" --target "$(git rev-parse HEAD)"
fi
for archive; do
  gh release upload "$TAG" "$archive" "$archive.sha256" --clobber
done
gh release view "$TAG" --json url --jq .url
