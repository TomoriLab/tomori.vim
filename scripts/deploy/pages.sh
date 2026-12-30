#!/bin/sh
# Assembles the GitHub Pages site that serves https://neovim.tomori.dev/install.sh.
# SITE must not exist. Only stable releases can be deployed.
#
# Usage: scripts/deploy/pages.sh TAG CHANNEL DIST SITE
set -eu

[ "$#" -eq 4 ] || { echo 'usage: pages.sh TAG CHANNEL DIST SITE' >&2; exit 2; }
[ "$2" = stable ] || { echo 'error: only stable releases can be deployed' >&2; exit 1; }
check=$(dirname -- "$0")/../release/check.sh
"$check" "$1" "$2" "$3"

umask 022
mkdir -- "$4"
trap 'rm -rf -- "$4"' EXIT
trap 'exit 1' HUP INT TERM
cp -- "$3/install.sh" "$3/install.sh.sha256" "$4/"
printf 'neovim.tomori.dev\n' >"$4/CNAME"
: >"$4/.nojekyll"
# The copy is what gets served, so it is checked as well.
"$check" "$1" "$2" "$4"
trap - EXIT
