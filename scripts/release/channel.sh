#!/bin/sh
# Prints the channel of a release tag: stable, preview or snapshot. A stable tag
# is refused when the checkout has a newer one, so that running an old release
# again cannot replace the current one.
#
# Usage: scripts/release/channel.sh TAG
set -eu

fail() {
  printf 'error: %s\n' "$1" >&2
  exit 1
}

[ "$#" -eq 1 ] || {
  echo 'usage: channel.sh TAG' >&2; exit 2
}
directory=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)

shallow=$(git -C "$directory" rev-parse --is-shallow-repository)
[ "$shallow" = false ] || fail 'a full checkout with all tags is required'
tags=$(git -C "$directory" tag --list 'v*')
printf '%s\n' "$tags" |
  NVIM_LOG_FILE=/dev/null "${NVIM_BIN:-nvim}" --clean --headless -n -l "$directory/channel.lua" "$1"
