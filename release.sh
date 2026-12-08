#!/bin/sh
# Publishes the archives in dist/ as a GitHub release of this repository, with
# the GitHub CLI.  It publishes as the repository's owner (holzgestalt for
# holzgestalt/gnustep-swift-toolchain), whichever gh account is active: log
# that account in once with gh auth login (gh keeps several).  --user NAME
# publishes as another account.
#
# The release is named after the swift commit of the last build in dist/
# (gnustep-swift-<id>), and holds the commits it was built from as
# sources.conf.  It is made by the first run; later runs, from the other
# platforms' builds, add their archives to it.  Those have to be built from
# the same commits (./build.sh --release gnustep-swift-<id>).  An archive that
# is already there is replaced.
#
# Usage: ./release.sh [--dist DIR] [--draft] [--user NAME]
set -eu

HERE=$(cd "$(dirname "$0")" && pwd)
DIST=$HERE/dist
DRAFT=""
GH_USER=""

while [ $# -gt 0 ]; do
  case "$1" in
    --dist) DIST=$2; shift 2 ;;
    --draft) DRAFT=--draft; shift ;;
    --user) GH_USER=$2; shift 2 ;;
    -h|--help) sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "error: unknown option $1" >&2; exit 1 ;;
  esac
done

command -v gh >/dev/null 2>&1 || { echo "error: needs the GitHub CLI, gh" >&2; exit 1; }

# The repository from the remote origin, as owner/name, and the account to
# publish with: its token goes to gh in GH_TOKEN, so the active account
# stays as it is.
REPO=$(git -C "$HERE" remote get-url origin | sed -E 's#^(https://([^@/]*@)?github\.com/|git@github\.com:|ssh://git@github\.com/)##; s#\.git$##; s#/$##')
case $REPO in
  */*) ;;
  *) echo "error: the remote origin isn't a GitHub repository: $(git -C "$HERE" remote get-url origin)" >&2; exit 1 ;;
esac
[ -n "$GH_USER" ] || GH_USER=${REPO%%/*}
GH_TOKEN=$(gh auth token --hostname github.com --user "$GH_USER" 2>/dev/null) || {
  echo "error: gh has no login for $GH_USER: run gh auth login and sign in as $GH_USER" >&2
  exit 1
}
export GH_TOKEN
echo "Publishing to $REPO as $GH_USER"
# The last build: its archive's name has the id.
last=$(ls -t "$DIST"/gnustep-swift-*.tar.xz 2>/dev/null | head -1)
[ -n "$last" ] || { echo "error: no archive in $DIST: run ./build.sh" >&2; exit 1; }
ID=$(basename "$last" | sed -E 's/^gnustep-swift-([0-9a-f]+)-.*/\1/')
TAG=gnustep-swift-$ID
SOURCES=$DIST/gnustep-swift-$ID.sources
[ -f "$SOURCES" ] || { echo "error: no $SOURCES: build again with this build.sh" >&2; exit 1; }

set -- "$DIST"/gnustep-swift-$ID-*.tar.xz
[ -f "$1" ] || { echo "error: no gnustep-swift-$ID archive in $DIST: run ./build.sh" >&2; exit 1; }
for archive; do
  [ -f "$archive.sha256" ] || { echo "error: $archive has no .sha256" >&2; exit 1; }
  (cd "$(dirname "$archive")" && { sha256sum -c "$(basename "$archive").sha256" 2>/dev/null \
    || shasum -a 256 -c "$(basename "$archive").sha256"; } >/dev/null) \
    || { echo "error: $archive doesn't match its checksum" >&2; exit 1; }
done

cd "$HERE"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cp "$SOURCES" "$tmp/sources.conf"
if gh release view "$TAG" --repo "$REPO" >/dev/null 2>&1; then
  # Archives of one release are built from the same commits.  A release
  # made before it held sources.conf gets this one.
  if gh release download "$TAG" --repo "$REPO" --pattern sources.conf --output "$tmp/released.conf" 2>/dev/null; then
    cmp -s "$tmp/released.conf" "$tmp/sources.conf" || {
      echo "error: $TAG was built from other commits:" >&2
      diff "$tmp/released.conf" "$tmp/sources.conf" >&2 || true
      echo "Build with ./build.sh --release $TAG to add this platform." >&2
      exit 1
    }
  else
    gh release upload "$TAG" --repo "$REPO" "$tmp/sources.conf"
  fi
else
  notes=$tmp/notes
  {
    echo "Swift with Objective-C interop for GNUstep's runtime (libobjc2), built from:"
    echo
    echo '```'
    awk '{ printf "%-38s %s@%s\n", $1, $2, substr($3, 1, 10) }' "$SOURCES"
    echo '```'
    echo
    echo "Each archive holds a toolchain in usr/; see the README."
  } > "$notes"
  gh release create "$TAG" --repo "$REPO" $DRAFT --title "GNUstep Swift $ID" --notes-file "$notes" \
    --target "$(git rev-parse HEAD)" "$tmp/sources.conf"
fi
for archive; do
  gh release upload "$TAG" --repo "$REPO" "$archive" "$archive.sha256" --clobber
done
gh release view "$TAG" --repo "$REPO" --json url --jq .url
