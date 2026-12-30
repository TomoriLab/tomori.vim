#!/bin/sh
# Runs tests/features/*.lua, or only the named ones, inside an installed release.
# Every test gets its own HOME, XDG directories, project and installation. The
# environment is built from nothing, so no credential, desktop session or Git
# configuration of the developer can reach a test.
#
# Usage: tests/features.sh [NAME...]
set -eu

root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
# Resolved before HOME changes, because version managers look it up there.
nvim=$(command -v "${NVIM_BIN:-nvim}")
scratch=$(mktemp -d -- "${TMPDIR:-/tmp}/tomori-features.XXXXXXXXXX")
trap 'rm -rf -- "${scratch:?}"' EXIT
trap 'exit 1' HUP INT TERM

# Neovim reports physical paths, so resolve symlinked temp roots on macOS.
physical_scratch=$(CDPATH='' cd -P -- "$scratch" && pwd -P)
scratch=${physical_scratch:?}

mkdir -p "$scratch/bin"
ln -s "$nvim" "$scratch/bin/nvim"
# Local Git repositories are test fixtures, so git itself stays available. Any
# use of the other tools is recorded and fails the test.
for tool in choco-pi node curl wget ssh npm pip uv ruff secret-tool zenity kdialog; do
  ln -s "$root/tests/fakes/tool" "$scratch/bin/$tool"
done

# Runs a command for the current test box. The D-Bus address has the accepted
# form but no listener, and the proxies make HTTP and HTTPS requests fail.
isolated() {
  env -i \
    HOME="$box/home dir" \
    XDG_CONFIG_HOME="$box/home dir/.config" \
    XDG_DATA_HOME="$box/data dir" \
    XDG_STATE_HOME="$box/state dir" \
    XDG_CACHE_HOME="$box/cache dir" \
    TMPDIR="$box/tmp" \
    PATH="$scratch/bin:/usr/bin:/bin" \
    LANG=C.UTF-8 \
    TERM=xterm-256color \
    DBUS_SESSION_BUS_ADDRESS="unix:path=$scratch/no-bus" \
    GIT_CONFIG_NOSYSTEM=1 \
    GIT_CONFIG_GLOBAL=/dev/null \
    http_proxy=http://127.0.0.1:9 \
    https_proxy=http://127.0.0.1:9 \
    TOMORI_TEST_LOG="$box/tools.log" \
    TOMORI_TEST_FILE="$test_file" \
    timeout 120 "$@" >"$box/output.txt" 2>&1 </dev/null
}

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  sed 's/^/  | /' "$box/output.txt" >&2
  exit 1
}

run() {
  name=$1
  test_file=$root/tests/features/$name.lua
  [ -f "$test_file" ] || {
    printf 'no such feature test: %s\n' "$name" >&2; exit 2
  }
  box=$scratch/$name
  # The .git marker stops project detection from reaching a repository above.
  mkdir -p "$box/home dir" "$box/tmp" "$box/project dir/.git"

  isolated "$root/install.sh" --non-interactive --accept-terms --accept-license \
    --profile agentic || fail "$name: installation failed"
  cd -- "$box/project dir"
  isolated "$box/home dir/.local/bin/tomorivictl" --headless \
    -c "lua dofile([[$root/tests/editor/harness.lua]])" || fail "$name"
  if [ -e "$box/tools.log" ]; then
    cat "$box/tools.log" >>"$box/output.txt"
    fail "$name: a blocked external tool was called"
  fi
  cd -- "$root"
  passed=$((passed + 1))
  printf 'ok %d - %s\n' "$passed" "$name"
}

passed=0
if [ "$#" -eq 0 ]; then
  for path in "$root"/tests/features/*.lua; do
    path=${path##*/}
    set -- "$@" "${path%.lua}"
  done
fi
for name; do
  run "$name"
done
printf '%d feature tests passed\n' "$passed"
