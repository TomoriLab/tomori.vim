#!/bin/sh
# Static checks for every shipped shell and Lua file.
set -eu

root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
cd -- "$root"

"${SHELLCHECK:-shellcheck}" install.sh bin/tomorivictl tests/*.sh tests/fakes/*
find installer lua scripts -type f \( -name '*.sh' -o -name '*.sh.in' \) \
  -exec "${SHELLCHECK:-shellcheck}" {} +

# A clean HOME keeps the developer's own Neovim files out of the check.
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
trap 'exit 1' HUP INT TERM
HOME=$scratch XDG_CONFIG_HOME=$scratch XDG_DATA_HOME=$scratch \
  XDG_STATE_HOME=$scratch XDG_CACHE_HOME=$scratch \
  "${NVIM_BIN:-nvim}" --clean -l tests/lua_syntax.lua
