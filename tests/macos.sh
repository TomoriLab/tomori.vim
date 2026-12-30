#!/bin/sh
# End-to-end test of installation, updates and rollback on macOS. It uses only the
# tools that macOS provides, Git and an installed Neovim, on Apple silicon without
# Rosetta. Paths contain spaces on purpose, and the scratch directory is reached
# through the /tmp link.
#
# Usage: tests/macos.sh [INSTALLER]
# INSTALLER is a built dist/install.sh with install.sh.sha256 beside it. Without
# it, only this checkout is tested.
set -eu

die() {
  printf 'macos.sh: %s\n' "$1" >&2
  exit 1
}

absolute_tool() {
  tool_path=$(command -v "$1") || return 1
  tool_dir=$(CDPATH='' cd -- "$(dirname -- "$tool_path")" && pwd -P) || return 1
  printf '%s/%s\n' "$tool_dir" "${tool_path##*/}"
}

[ "$(uname -s)" = Darwin ] || die 'this test needs macOS'
# A shell translated by Rosetta reports x86_64.
[ "$(uname -m)" = arm64 ] || die 'this test needs Apple silicon and a shell that does not use Rosetta'
root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)

# The test runs again with an empty environment, so no credential reaches it, and
# in a macOS sandbox. It denies network access, the Keychain, password dialogs,
# Homebrew and writes to the real home directory. Without it, the test does not run.
if [ "${1-}" != --isolated ]; then
  [ "$#" -le 1 ] || die 'usage: tests/macos.sh [INSTALLER]'
  artifact=${1-}
  if [ -n "$artifact" ]; then
    [ -f "$artifact" ] || die "no such installer: $artifact"
    [ "${artifact##*/}" = install.sh ] || die 'the installer must be named install.sh'
    artifact=$(CDPATH='' cd -- "$(dirname -- "$artifact")" && pwd -P)/install.sh
  fi
  # Resolved before HOME changes, because version managers look it up there.
  nvim=$(absolute_tool "${NVIM_BIN:-nvim}") || die 'Neovim 0.12 or later is required'
  git=$(absolute_tool git) || die 'Git is required'
  home=$(CDPATH='' cd -- "${HOME:?}" && pwd -P)
  exec env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin LC_ALL=en_US.UTF-8 TERM=dumb \
    /usr/bin/sandbox-exec -D "HOME=$home" -p '(version 1)
      (allow default)
      (deny network*)
      (allow network-bind (local unix-socket))
      (allow network-outbound (remote unix-socket))
      (deny network-outbound (literal "/private/var/run/mDNSResponder"))
      (deny mach-lookup
        (global-name "com.apple.SecurityServer")
        (global-name "com.apple.securityd.xpc")
        (global-name "com.apple.secd"))
      (deny process-exec
        (literal "/usr/bin/security")
        (literal "/usr/bin/osascript")
        (literal "/opt/homebrew/bin/brew"))
      (deny file-read*
        (subpath (string-append (param "HOME") "/Library/Keychains"))
        (subpath "/Library/Keychains"))
      (deny file-write* (subpath "/opt/homebrew") (subpath (param "HOME")))' \
    /bin/sh "$root/tests/macos.sh" --isolated "$nvim" "$git" "$artifact"
fi
[ "$#" -eq 4 ] || die 'usage: tests/macos.sh [INSTALLER]'
nvim=$2
git=$3
artifact=$4
# The sandbox also makes denied programs look non-executable, so this check does
# not run them. For the same reason, the previews below never find a real Homebrew.
for tool in /usr/bin/security /usr/bin/osascript /opt/homebrew/bin/brew; do
  [ ! -x "$tool" ] || die "the sandbox does not block $tool"
done

# The default TMPDIR of macOS is too long for the sockets of Neovim.
scratch=$(mktemp -d /tmp/tomori.XXXXXX)
work="$scratch/work dir"
trap 'rm -rf -- "$scratch"' EXIT
trap 'exit 1' HUP INT TERM

mkdir -p "$work/bin" "$work/tmp"
ln -s "$nvim" "$work/bin/nvim"
ln -s "$git" "$work/bin/git"
# These tools must never run. The log is found through the path of the stand-in,
# because the manager starts some programs with an empty environment.
for tool in brew sudo curl wget ssh gpg security osascript open npm node pip uv choco-pi; do
  cat >"$work/bin/$tool" <<'EOF'
#!/bin/sh
printf '%s\n' "${0##*/} $*" >>"${0%/*}/../calls.log"
exit 97
EOF
  chmod +x "$work/bin/$tool"
done

system_path=$PATH
PATH="$work/bin:$system_path"
TMPDIR="$work/tmp"
NVIM_LOG_FILE=/dev/null
GIT_CONFIG_NOSYSTEM=1
GIT_CONFIG_GLOBAL=/dev/null
GIT_AUTHOR_NAME=fixture GIT_AUTHOR_EMAIL=fixture@example.invalid
GIT_COMMITTER_NAME=fixture GIT_COMMITTER_EMAIL=fixture@example.invalid
export PATH TMPDIR NVIM_LOG_FILE GIT_CONFIG_NOSYSTEM GIT_CONFIG_GLOBAL
export GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL GIT_COMMITTER_NAME GIT_COMMITTER_EMAIL
cd -- "$work"

passed=0
output="$work/output.txt"

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  [ ! -s "$output" ] || sed 's/^/  | /' "$output" >&2
  exit 1
}

pass() {
  passed=$((passed + 1))
  printf 'ok %d - %s\n' "$passed" "$1"
}

# expect_input STATUS COMMAND... preserves stdin and checks the exit status. macOS has no
# timeout command, so an alarm set by Perl ends a command that hangs.
expect_input() {
  wanted=$1
  shift
  actual=0
  /usr/bin/perl -e 'alarm shift; exec { $ARGV[0] } @ARGV or exit 127' 120 "$@" \
    >"$output" 2>&1 || actual=$?
  [ "$actual" -eq "$wanted" ] || fail "exit $actual instead of $wanted: $*"
}

expect() {
  expect_input "$@" </dev/null
}

says() {
  grep -qF -- "$1" "$output" || fail "missing output: $1"
}

# Gives each group of tests its own HOME, XDG directories and project.
sandbox() {
  box="$work/$1"
  HOME="$box/home dir"
  XDG_CONFIG_HOME="$HOME/.config"
  XDG_DATA_HOME="$box/data dir"
  XDG_STATE_HOME="$box/state dir"
  XDG_CACHE_HOME="$box/cache dir"
  export HOME XDG_CONFIG_HOME XDG_DATA_HOME XDG_STATE_HOME XDG_CACHE_HOME
  project="$box/project dir"
  mkdir -p "$XDG_CONFIG_HOME/nvim" "$project/.git" "$project/nested/one/two/three"
  echo 'vim.g.native_sentinel = 1' >"$XDG_CONFIG_HOME/nvim/init.lua"
  echo 'x=1' >"$project/two words.py"
  echo deep >"$project/nested/one/two/three/deep file.txt"
  echo target >"$project/nested/target file.txt"
  native=$(tree "$XDG_CONFIG_HOME/nvim")
  launcher="$HOME/.local/bin/tomorivictl"
  app="$XDG_DATA_HOME/tomori-vim"
}

# Lists every path below a directory with its type, mode, link target and content.
tree() {
  (
    cd -- "$1"
    find . -exec stat -f '%N|%HT|%Lp|%Y' {} + | LC_ALL=C sort
    find . -type f -exec shasum -a 256 {} + | LC_ALL=C sort
  )
}

remember() {
  before=$(tree "$box")
}

unchanged() {
  [ "$before" = "$(tree "$box")" ] || fail "$1"
}

native_unchanged() {
  [ "$native" = "$(tree "$XDG_CONFIG_HOME/nvim")" ] || fail 'the native configuration changed'
}

reject_links() {
  links=$(find "$@" -type l -print) || die 'could not inspect the installer inputs'
  [ -z "$links" ] || die "symlinks are not allowed in installer inputs: $links"
}

# Copies only the installer inputs. A link anywhere in a copy could direct a
# fixture edit or the installer outside the disposable tree.
copy_source() (
  source=$1
  destination=$2
  set -- "$source/install.sh" "$source/installer" "$source/bin" "$source/init.lua" "$source/lua" "$source/LICENSE"
  reject_links "$@"
  mkdir -p "$destination"
  cp -RP "$@" "$destination/"
  reject_links "$destination"
)

accept() {
  expect 0 "$@" --non-interactive --accept-terms --accept-license
}

# The Keychain helper must be part of the release. It is only read, never run.
keychain_packaged() {
  helper="$app/current/lua/tomori/security/keychain.sh"
  if [ ! -s "$helper" ] || [ -L "$helper" ]; then
    fail 'the installed release has no Keychain helper'
  fi
  sh -n "$helper" || fail 'the installed Keychain helper is not valid shell'
}

# editor FILE [MARKER] runs a Lua test inside the installed editor.
editor() {
  expect 0 env TOMORI_TEST_FILE="$1" TOMORI_TEST_MARKER="${2-}" \
    TOMORI_TEST_HARNESS="$root/tests/editor/harness.lua" "$launcher" --headless -n -i NONE \
    "$project/two words.py" -c 'lua dofile(vim.env.TOMORI_TEST_HARNESS)'
}

source_tree="$work/source tree"
copy_source "$root" "$source_tree"

# Reads only the reference to the helper. Actions such as run() would start it.
cat >"$work/keychain.lua" <<'EOF'
local keyring = require('tomori.security.keyring')
local helper = keyring.keychain_helper
assert(vim.endswith(helper, '/lua/tomori/security/keychain.sh'), helper)
assert(helper:find('/tomori-vim/releases/', 1, true), 'the helper is outside the installed release: ' .. helper)
assert(vim.uv.fs_lstat(helper).type == 'file', 'the Keychain helper is not a regular file')
local available, reason = keyring.available()
assert(available == 'keychain', reason)
local command = keyring.lookup_command('openai')
-- The helper uses the account's default Keychain, so HOME must not be passed to it.
local wanted = "/usr/bin/env -i PATH=/usr/bin:/bin /bin/sh '%s' lookup openai"
assert(command == wanted:format(helper), command)
local entry = require('tomori.security').auth('openai')
assert(vim.deep_equal(entry, { openai = { type = 'api_key', key = '!' .. command } }), vim.inspect(entry))
EOF

if [ -n "$artifact" ]; then
  sandbox artifact
  remember
  directory=${artifact%/*}
  [ "$(awk '{ print $2 }' "$directory/install.sh.sha256")" = install.sh ] ||
    fail 'the checksum file does not name install.sh alone'
  (cd -- "$directory" && shasum -a 256 --check --strict install.sh.sha256) >"$output" 2>&1 ||
    fail 'the installer does not match its checksum file'
  expect 0 sh "$artifact" --verify
  expect 0 sh "$artifact" --check
  expect 0 sh "$artifact" --dry-run
  sed "s/^payload_sha256='.*'/payload_sha256='0'/" "$artifact" >"$work/damaged.sh"
  expect 1 sh "$work/damaged.sh" --non-interactive --accept-terms --accept-license
  says 'wrong SHA-256 checksum'
  unchanged 'a check or a damaged installer wrote files'
  accept sh "$artifact"
  expect 0 "$launcher" doctor
  keychain_packaged
  editor "$root/tests/editor/startup.lua"
  editor "$work/keychain.lua"
  native_unchanged
  for path in "$TMPDIR"/tomori-vim-installer.*; do
    [ ! -e "$path" ] || fail 'the installer left its temporary directory behind'
  done
  pass 'the built installer is verified, installs and cleans up'
fi

sandbox default
remember
for profile in agentic minimal; do
  expect 0 "$source_tree/install.sh" --check --profile "$profile"
  expect 0 "$source_tree/install.sh" --dry-run --profile "$profile"
done
expect 1 "$source_tree/install.sh" --non-interactive
says 'has not been accepted'
mkdir "$work/old"
printf '#!/bin/sh\necho NVIM v0.11.5\n' >"$work/old/nvim"
chmod +x "$work/old/nvim"
for path in "$system_path" "$work/old:$system_path"; do
  expect 1 env PATH="$path" "$source_tree/install.sh" --non-interactive --accept-terms --accept-license
  says 'tomori.vim needs Neovim 0.12 or later. Nothing was installed.'
done
unchanged 'a preview or refused install wrote files'
pass 'previews write nothing and an unattended install implies no acceptance'

expect 2 "$source_tree/install.sh" --install-deps
says 'needs a terminal'
expect 0 "$source_tree/install.sh" --install-deps --dry-run --languages python
# Without Neovim, the preview includes it.
expect 0 env PATH="$system_path" "$source_tree/install.sh" --install-deps --dry-run --languages python
says '/opt/homebrew/bin/brew was not found'
says '/opt/homebrew/bin/brew install neovim'
says 'nothing was installed'
unchanged 'a preview or the refused tool setup wrote files'
pass 'the tool setup needs a terminal, and its preview works without Homebrew'

(
  sandbox setup
  expect 0 nvim --clean --headless -n -i NONE -l "$root/tests/installer_macos.lua"
)
unchanged 'the setup screen test wrote outside its own directory'
pass 'the setup screens install on macOS'

accept "$source_tree/install.sh"
expect 0 "$launcher" doctor
expect 0 "$launcher" status
says '(ok)'
keychain_packaged
editor "$work/keychain.lua"
for name in startup navigation picker settings_save settings_restart; do
  editor "$root/tests/editor/$name.lua"
done
cat >"$work/boundaries.lua" <<'EOF'
local release = require('tomori.release').running()
assert(release.id and release.version == vim.env.TOMORI_TEST_VERSION, vim.inspect(release))

-- Moving a file in the explorer must never replace another one.
local exclusive = require('tomori.explorer.rename').exclusive
local directory = vim.fs.dirname(vim.api.nvim_buf_get_name(0))
local from, to, taken = directory .. '/from file', directory .. '/to file', directory .. '/taken file'
vim.fn.writefile({ 'moved' }, from)
vim.fn.writefile({ 'kept' }, taken)
local moved, problem = exclusive(from, to)
assert(moved == true, problem)
assert(not vim.uv.fs_lstat(from) and vim.fn.readfile(to)[1] == 'moved', 'the file was not moved')
moved, problem = exclusive(to, taken)
assert(moved == nil and type(problem) == 'string' and problem ~= '', 'an occupied path was not refused')
assert(vim.fn.readfile(to)[1] == 'moved' and vim.fn.readfile(taken)[1] == 'kept', 'a file was replaced')

local terminal = vim.api.nvim_create_buf(false, false)
vim.api.nvim_set_current_buf(terminal)
local job = vim.fn.jobstart({ '/bin/sh', '-c', 'echo tomori-terminal-ok' }, { term = true })
assert(job > 0, 'failed to start a shell in the terminal')
assert(vim.wait(5000, function()
  return vim.tbl_contains(vim.api.nvim_buf_get_lines(terminal, 0, -1, false), 'tomori-terminal-ok')
end), 'the terminal did not display the shell output')
EOF
TOMORI_TEST_VERSION=$(cat "$source_tree/lua/tomori/VERSION")
export TOMORI_TEST_VERSION
editor "$work/boundaries.lua"
pass 'the default profile installs, edits and moves files, opens terminals and refers to the Keychain helper'

printf 'from stdin\n' | expect_input 0 "$launcher" --headless -n -i NONE \
  -c 'lua io.stdout:write("first=", vim.fn.getline(1), "\n")' -c 'qall!' -
says 'first=from stdin'
native_unchanged
pass 'standard input is opened and the native configuration is unchanged'

# Use fixed versions for the update fixtures so they do not depend on the checkout's version.
repository="$work/release repository"
git init -q --template= -b main "$repository"
copy_source "$source_tree" "$repository"
sandbox update
printf '0.1.0\n' >"$repository/lua/tomori/VERSION"
accept "$repository/install.sh" --profile minimal
printf '0.2.0\n' >"$repository/lua/tomori/VERSION"
echo 'vim.g.tomori_test_marker = "0.2.0"' >>"$repository/init.lua"
git -C "$repository" add -A
git -C "$repository" commit -q -m 0.2.0
git -C "$repository" tag -a -m 0.2.0 v0.2.0
echo 0.3.0 >"$repository/lua/tomori/VERSION"
echo 'this is not Lua' >>"$repository/init.lua"
git -C "$repository" commit -q -a -m 0.3.0
git -C "$repository" tag -a -m 0.3.0 v0.3.0

first=$(readlink "$app/current")
profile=$(cat "$app/current/lua/tomori/profile.json")
case $profile in *minimal*) ;; *) fail 'the minimal profile was not installed' ;; esac
mkdir -p "$XDG_CONFIG_HOME/tomori-vim"
echo '{"version":1,"number":false}' >"$XDG_CONFIG_HOME/tomori-vim/settings.json"
settings=$(tree "$XDG_CONFIG_HOME/tomori-vim")

preserved() {
  native_unchanged
  [ "$settings" = "$(tree "$XDG_CONFIG_HOME/tomori-vim")" ] || fail 'the settings changed'
  [ "$profile" = "$(cat "$app/current/lua/tomori/profile.json")" ] || fail 'the profile changed'
}

remember
expect 0 "$launcher" update --check --source "$repository" --version 0.2.0
says 0.2.0
expect 1 "$launcher" update --source "$repository" --version 0.2.0
says 'no answer received'
expect 1 "$launcher" update --yes --source "$repository" --version 0.3.0
says 'startup test'
unchanged 'a check, an unanswered or a broken update changed files'
editor "$root/tests/editor/startup.lua"
pass 'an update needs approval and a broken release is not activated'

expect 0 "$launcher" update --yes --source "$repository" --version 0.2.0 \
  --commit "$(git -C "$repository" rev-parse 'v0.2.0^{commit}')"
second=$(readlink "$app/current")
case $second in releases/0.2.0-*) ;; *) fail "unexpected release: $second" ;; esac
[ "$(readlink "$app/previous")" = "$first" ] || fail 'the replaced release was not kept'
expect 0 "$launcher" doctor
editor "$root/tests/editor/startup.lua" 0.2.0
preserved
pass 'an update from a local repository keeps the profile and settings'

expect 0 "$launcher" rollback
[ "$(readlink "$app/current")" = "$first" ] || fail 'rollback did not restore the first release'
[ "$(readlink "$app/previous")" = "$second" ] || fail 'rollback did not keep the newer release'
editor "$root/tests/editor/startup.lua"
preserved
echo '-- changed' >>"$app/$second/init.lua"
remember
expect 1 "$launcher" rollback
says 'missing or modified'
unchanged 'a refused rollback changed files'
pass 'rollback restores the first release and refuses a modified one'

if [ -e "$work/calls.log" ]; then
  cp "$work/calls.log" "$output"
  fail 'a blocked external tool was called'
fi
printf '%d tests passed\n' "$passed"
