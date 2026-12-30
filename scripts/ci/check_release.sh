#!/bin/sh
# Stop unless the GitHub release of this tag is published with the same
# installer that DIST holds, so that the website and the release cannot differ.
# Needs gh with GH_TOKEN.
#
# Usage: check_release.sh DIST
set -eu

[ "$#" -eq 1 ] || {
  echo 'usage: check_release.sh DIST' >&2; exit 2
}
published=$RUNNER_TEMP/published
mkdir -- "$published"
gh release download "$GITHUB_REF_NAME" --repo "$GITHUB_REPOSITORY" \
  --pattern install.sh --dir "$published"
cmp -- "$published/install.sh" "$1/install.sh"
