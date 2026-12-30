#!/bin/sh
# Creates the GitHub release of an existing remote tag. An existing release is
# never changed. The workflow provides GH_TOKEN and GITHUB_REPOSITORY.
#
# Usage: scripts/release/publish.sh TAG CHANNEL DIST
set -eu

[ "$#" -eq 3 ] || {
  echo 'usage: publish.sh TAG CHANNEL DIST' >&2; exit 2
}
: "${GITHUB_REPOSITORY:?}"
"$(dirname -- "$0")/check.sh" "$@"
tag=$1
channel=$2
# gh gives "#" and glob characters in asset paths a meaning, so only the bare
# file names are passed.
CDPATH='' cd -- "$3"

set -- --latest
[ "$channel" = stable ] || set -- --prerelease --latest=false
gh release create "$tag" install.sh install.sh.sha256 \
  --repo "$GITHUB_REPOSITORY" --verify-tag --title "$tag" --generate-notes "$@"
