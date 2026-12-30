#!/bin/sh
# End-to-end tests of the setup screens and the profile options. The screens run
# in a real pseudoterminal provided by Neovim (tests/installer_tui.lua), with a
# copy of the checkout and a temporary HOME. Paths contain spaces on purpose.
set -eu

root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
nvim=$(command -v "${NVIM_BIN:-nvim}")
scratch=$(mktemp -d)
work="$scratch/work dir"
trap 'rm -rf -- "$scratch"' EXIT
trap 'exit 1' HUP INT TERM

mkdir -p "$work/bin" "$work/tmp"
cp "$root/tests/fakes/tool" "$work/tool"
ln -s "$nvim" "$work/bin/nvim"
# Setup must not run any of these. Each call would be recorded.
for tool in choco-pi ruff rg git curl wget npm node pip uv secret-tool ty clangd \
  sourcekit-lsp rust-analyzer gopls typescript-language-server tsc sudo pkexec; do
  ln -s "$work/tool" "$work/bin/$tool"
done

PATH="$work/bin:/usr/bin:/bin"
TMPDIR="$work/tmp"
TOMORI_TEST_LOG="$work/tools.log"
TERM=xterm-256color
LC_ALL=C.UTF-8
export PATH TMPDIR TOMORI_TEST_LOG TERM LC_ALL
unset NVIM NVIM_APPNAME VIMINIT EXINIT VIMRUNTIME VIM XDG_CONFIG_DIRS XDG_DATA_DIRS
cd -- "$work"

passed=0
output="$work/output.txt"
: >"$output"

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  [ ! -s "$output" ] || sed 's/^/  | /' "$output" >&2
  exit 1
}

pass() {
  passed=$((passed + 1))
  printf 'ok %d - %s\n' "$passed" "$1"
}

expect() {
  wanted=$1
  shift
  actual=0
  timeout 60 "$@" >"$output" 2>&1 </dev/null || actual=$?
  [ "$actual" -eq "$wanted" ] || fail "exit $actual instead of $wanted: $*"
}

shows() {
  grep -qF -- "$1" "$output" || fail "missing output: $1"
}

# Runs one scenario from tests/installer_tui.lua.
screens() {
  TOMORI_TEST_SCENARIO=$1
  TOMORI_TEST_SOURCE=$source_tree
  TOMORI_TEST_STATE=$XDG_STATE_HOME
  export TOMORI_TEST_SCENARIO TOMORI_TEST_SOURCE TOMORI_TEST_STATE
  # The driver writes its own log outside the directories being compared.
  expect 0 env XDG_STATE_HOME="$work/driver state" \
    "$nvim" --clean --headless -n -l "$root/tests/installer_tui.lua"
}

# Without the terms and the license, so that installing needs no option for them.
sandbox() {
  box="$work/$1"
  source_tree="$box/source tree"
  mkdir -p "$source_tree" "$box/home dir/.config/nvim"
  cp -R "$root/install.sh" "$root/installer" "$root/bin" "$root/init.lua" "$root/lua" "$source_tree/"
  rm -rf -- "$source_tree/installer/legal"
  HOME="$box/home dir"
  XDG_CONFIG_HOME="$HOME/.config"
  XDG_DATA_HOME="$box/data dir"
  XDG_STATE_HOME="$box/state dir"
  XDG_CACHE_HOME="$box/cache dir"
  export HOME XDG_CONFIG_HOME XDG_DATA_HOME XDG_STATE_HOME XDG_CACHE_HOME
  echo 'error("the native configuration was loaded")' >"$XDG_CONFIG_HOME/nvim/init.lua"
  launcher="$HOME/.local/bin/tomorivictl"
  app="$XDG_DATA_HOME/tomori-vim"
  profile="$app/current/lua/tomori/profile.json"
}

fingerprint() {
  (
    cd -- "$1"
    find . -printf '%p %y %m %l\n' | LC_ALL=C sort
    find . -type f -exec sha256sum {} + | LC_ALL=C sort
  )
}

profile_is() {
  [ "$(cat "$profile")" = "$1" ] || fail "unexpected profile: $(cat "$profile")"
}

all='"python","c","cpp","swift","rust","go","typescript"'

sandbox cancel
before=$(fingerprint "$box")
screens cancel
screens hold_enter
screens small
[ "$before" = "$(fingerprint "$box")" ] || fail 'leaving the setup screens wrote files'
pass 'leaving the setup screens writes nothing'

sandbox options
before=$(fingerprint "$box")
installer="$source_tree/install.sh"
expect 2 "$installer" --tui
expect 2 "$installer" --tui --check
expect 2 "$installer" --profile
expect 2 "$installer" --profile=
expect 2 "$installer" --profile unknown --check
expect 2 "$installer" --languages python,perl --dry-run
expect 2 "$installer" --languages python, --dry-run
expect 0 "$installer" --check --profile minimal
expect 0 "$installer" --dry-run
shows 'Profile:   agentic'
expect 0 "$installer" --dry-run --profile developer --languages rust,python
shows 'Languages: python, rust'
shows 'Agent:     not included'
[ "$before" = "$(fingerprint "$box")" ] || fail 'a preview wrote files'
printf 'n\n' | "$installer" >"$output" 2>&1 || fail 'the piped prompt failed'
shows 'Install? [y/N]'
[ "$before" = "$(fingerprint "$box")" ] || fail 'a declined prompt wrote files'
pass 'options are validated and previews write nothing'

source_before=$(fingerprint "$source_tree")
expect 0 "$installer" --non-interactive
profile_is "{\"profile\":\"agentic\",\"languages\":[$all],\"agent\":true,\"completion\":true}"
expect 0 "$installer" --non-interactive --profile minimal
minimal='{"profile":"minimal","languages":[],"agent":false,"completion":false}'
profile_is "$minimal"
installed=$(fingerprint "$box")
expect 0 "$installer" --non-interactive
shows 'nothing to do'
[ "$installed" = "$(fingerprint "$box")" ] || fail 'a repeated install changed files'
pass 'a repeated install keeps the selection'

echo '-- update' >>"$source_tree/init.lua"
printf 'y\n' | "$installer" >"$output" 2>&1 || fail 'the piped update failed'
profile_is "$minimal"
expect 0 "$installer" --non-interactive --languages go,c,go
profile_is '{"profile":"minimal","languages":["c","go"],"agent":false,"completion":false}'
expect 0 "$launcher" self doctor
expect 0 "$launcher" self rollback
profile_is "$minimal"
pass 'an update keeps the selection and rollback restores it'

# A profile file in the checkout must not decide what gets installed.
echo '{}' >"$source_tree/lua/tomori/profile.json"
expect 0 "$installer" --non-interactive --profile developer
profile_is "{\"profile\":\"developer\",\"languages\":[$all],\"agent\":false,\"completion\":false}"
[ "$(cat "$source_tree/lua/tomori/profile.json")" = '{}' ] || fail 'the checkout was written'
rm "$source_tree/lua/tomori/profile.json"

chmod -R u+w "$app/releases"
echo '{"profile":"agentic"}' >"$profile"
expect 1 "$installer" --non-interactive
shows 'Choose a profile with --profile'
expect 0 "$installer" --non-interactive --profile minimal
profile_is "$minimal"
pass 'invalid profile files are not trusted'

sandbox custom
source_before=$(fingerprint "$source_tree")
native=$(fingerprint "$XDG_CONFIG_HOME")
screens customize
profile_is '{"profile":"developer","languages":["c","cpp","swift","rust","go","typescript"],"agent":true,"completion":false}'
expect 0 "$launcher" self doctor
[ "$native" = "$(fingerprint "$XDG_CONFIG_HOME")" ] || fail 'the configuration directory changed'
installed=$(fingerprint "$box")
screens up_to_date
expect 0 "$source_tree/install.sh" --non-interactive
[ "$installed" = "$(fingerprint "$box")" ] || fail 'an unchanged selection changed files'
[ "$source_before" = "$(fingerprint "$source_tree")" ] || fail 'the checkout was written'
pass 'the setup screens install a customized selection and load it again'

screens preselected
[ "$installed" = "$(fingerprint "$box")" ] || fail 'cancelling with options changed files'
pass 'command-line options preselect the setup screens'

sandbox agreements
before=$(fingerprint "$source_tree")
mkdir "$box/no tools" "$box/some tools"
for directory in "$box/no tools" "$box/some tools"; do
  ln -s "$nvim" "$directory/nvim"
done
ln -s "$work/tool" "$box/some tools/git"
ln -s "$work/tool" "$box/some tools/rg"
TOMORI_TEST_BOX=$box
export TOMORI_TEST_BOX
screens agreements
[ "$before" = "$(fingerprint "$source_tree")" ] || fail 'the checkout was written'
if grep -rqF 'SYNTHETIC' "$box"; then fail 'the documents or a choice were saved'; fi
pass 'terms and license need consent and missing tools are only offered'

sandbox documents
cp -R "$root/installer/legal" "$source_tree/installer/"
cp "$root/LICENSE" "$source_tree/"
before=$(fingerprint "$source_tree")
screens documents
[ -L "$app/current" ] || fail 'the accepted documents did not lead to an installation'
[ "$before" = "$(fingerprint "$source_tree")" ] || fail 'the checkout was written'
pass 'the terms and license of the project are shown in full and can be accepted'

# This test replaces the reported system and makes its own HOME.
expect 0 "$nvim" --clean --headless -n -l "$root/tests/installer_macos.lua"
pass 'Apple silicon Macs are offered tool setup, and Intel Macs are refused'

sandbox blocked
mkdir -p "$HOME/.local/bin"
echo 'not managed by tomori.vim' >"$launcher"
screens blocked
[ -L "$app/current" ] || fail 'the setup did not continue after the conflict was removed'
pass 'a conflict stops the setup until it is resolved'

first=$(readlink "$app/current")
screens source_changed
[ "$first" = "$(readlink "$app/current")" ] || fail 'an unreviewed source was installed'
echo 'this is not Lua' >>"$source_tree/init.lua"
screens broken
[ "$first" = "$(readlink "$app/current")" ] || fail 'a failed update changed the release'
expect 0 "$launcher" self doctor
pass 'failed installations are reported and undone'

sandbox closed
echo 'vim.uv.sleep(3000)' >>"$source_tree/init.lua"
before=$(fingerprint "$box")
screens closed
sleep 1
[ "$before" = "$(fingerprint "$box")" ] || fail 'closing the terminal left files behind'
pass 'closing the terminal undoes an unfinished installation'

[ ! -e "$TOMORI_TEST_LOG" ] || fail "setup ran an external tool: $(cat "$TOMORI_TEST_LOG")"
pass 'no external tool was run'

printf '%d tests passed\n' "$passed"
