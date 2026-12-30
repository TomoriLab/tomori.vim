#!/bin/sh
# Checks a release before it leaves the workflow: the tag must still belong to
# CHANNEL, and DIST must hold install.sh with its matching checksum.
#
# Usage: scripts/release/check.sh TAG CHANNEL DIST
set -eu

fail() {
  printf 'error: %s\n' "$1" >&2
  exit 1
}

[ "$#" -eq 3 ] || {
  echo 'usage: check.sh TAG CHANNEL DIST' >&2; exit 2
}
actual=$("$(dirname -- "$0")/channel.sh" "$1")
[ "$2" = "$actual" ] || fail "$1 belongs to the $actual channel"

CDPATH='' cd -- "$3"
for file in install.sh install.sh.sha256; do
  if [ ! -f "$file" ] || [ -L "$file" ] || [ ! -s "$file" ]; then
    fail "$file is missing, empty or not a regular file"
  fi
done
# The whole file is compared, so it cannot name another path or add entries.
sum=$(sha256sum <install.sh)
printf '%s  install.sh\n' "${sum%% *}" | cmp -s - install.sh.sha256 ||
  fail 'install.sh does not match install.sh.sha256'
