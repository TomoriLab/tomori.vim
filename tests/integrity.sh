#!/bin/sh
# Integrity tests of the installation manager. It is run directly, from a copy of
# the source with a temporary HOME, so no real installation is touched. Paths
# contain spaces on purpose.
set -eu

root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
# Resolved before HOME changes, because version managers look it up there.
nvim=$(command -v "${NVIM_BIN:-nvim}")
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
trap 'exit 1' HUP INT TERM

mkdir -p "$work/bin" "$work/tmp"
ln -s "$nvim" "$work/bin/nvim"
for tool in git curl wget ssh; do
  ln -s "$root/tests/fakes/tool" "$work/bin/$tool"
done
PATH="$work/bin:/usr/bin:/bin"
TMPDIR="$work/tmp"
TOMORI_TEST_LOG="$work/tools.log"
NVIM_LOG_FILE=/dev/null
export PATH TMPDIR TOMORI_TEST_LOG NVIM_LOG_FILE

legal='LICENSE installer/legal/TERMS.md installer/legal/TERMS.ko.md'
passed=0

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  [ ! -f "$work/output" ] || sed 's/^/  | /' "$work/output" >&2
  exit 1
}

pass() {
  passed=$((passed + 1))
  printf 'ok %d - %s\n' "$passed" "$1"
}

# expect STATUS COMMAND... runs a command and checks its exit status.
expect() {
  wanted=$1
  shift
  actual=0
  "$@" >"$work/output" 2>&1 </dev/null || actual=$?
  [ "$actual" -eq "$wanted" ] || fail "status $actual instead of $wanted: $*"
}

says() {
  grep -F -- "$1" "$work/output" >/dev/null || fail "missing output: $1"
}

lua() {
  "$work/bin/nvim" -n -i NONE -u NONE -l "$@"
}

sandbox() {
  box="$work/$1 box"
  source="$box/source"
  HOME="$box/home"
  XDG_CONFIG_HOME="$HOME/.config"
  XDG_DATA_HOME="$HOME/.local/share"
  XDG_STATE_HOME="$HOME/.local/state"
  XDG_CACHE_HOME="$HOME/.cache"
  export HOME XDG_CONFIG_HOME XDG_DATA_HOME XDG_STATE_HOME XDG_CACHE_HOME
  data="$XDG_DATA_HOME/tomori-vim"
  launcher="$HOME/.local/bin/tomorivictl"
  mkdir -p "$source" "$HOME"
  cp -R "$root/init.lua" "$root/lua" "$root/bin" "$root/installer" "$source/"
  mkdir -p "$source/installer/legal"
  for name in $legal; do
    printf 'Fixture text of %s\n' "$name" >"$source/$name"
  done
}

install_source() {
  lua "$source/installer/manager.lua" install yes "$source" profile=minimal
}

manage() {
  lua "$data/manager.lua" "$@"
}

current() {
  readlink "$data/current"
}

# Lists everything in the data directory and the launcher with its content.
fingerprint() {
  (
    cd -- "$HOME"
    find . -path ./.cache -prune -o -path ./.local/state -prune -o -print | LC_ALL=C sort
    find .local/share/tomori-vim .local/bin -type f -exec sha256sum {} + | LC_ALL=C sort
    find .local/share/tomori-vim -type l -exec readlink {} + | LC_ALL=C sort
  )
}

# damaged LABEL FILE checks a changed and then a missing file, and that doctor
# neither repairs nor hides it.
damaged() {
  cp -p "$2" "$work/saved"
  printf '\n' >>"$2"
  sha256sum "$2" >"$work/damaged.sum"
  expect 1 manage doctor
  says "FAIL  $1"
  sha256sum -c "$work/damaged.sum" >/dev/null || fail "doctor changed $2"
  rm -- "$2"
  expect 1 manage doctor
  says "FAIL  $1"
  [ ! -e "$2" ] || fail "doctor restored $2"
  cp -p "$work/saved" "$2"
  expect 0 manage doctor
}

# Contents and records
sandbox main
expect 0 install_source
release="$data/$(current)"
for name in $legal; do
  cmp -- "$source/$name" "$release/$name" || fail "$name is not an exact copy"
done
[ "$(find "$release/installer" -type f | wc -l)" -eq 2 ] || fail 'installer code was copied'
grep -E "^release ${release##*/} [0-9a-f]{64} [0-9a-f]{64}$" "$data/.tomori-managed" >/dev/null ||
  fail 'the full digest was not recorded'
expect 0 manage doctor
expect 0 install_source
says 'nothing to do'
pass 'legal files are kept and a full digest is recorded'

for name in $legal; do
  damaged 'release files' "$release/$name"
done
damaged 'release files' "$release/lua/tomori/VERSION"
says 'ok    release files'
damaged 'launcher' "$launcher"
damaged 'installer file semver.lua' "$data/semver.lua"
damaged 'installer file update.lua' "$data/update.lua"
mkdir "$release/plugin"
expect 1 manage doctor
says 'FAIL  release files'
rmdir "$release/plugin"
pass 'doctor reports changed, missing and added files without repairing them'

# The changed manager still works, because only a comment is added.
cp "$data/manager.lua" "$work/manager"
printf '%s\n' '-- changed' >>"$data/manager.lua"
expect 1 manage doctor
says 'FAIL  installer file manager.lua'
cp "$data/semver.lua" "$work/semver"
rm "$launcher"
expect 1 install_source
says 'refusing to replace a modified file'
[ ! -e "$launcher" ] || fail 'a refused installation wrote the launcher'
cp "$work/manager" "$data/manager.lua"
expect 0 install_source
[ -x "$launcher" ] || fail 'a missing launcher was not reinstalled'
pass 'a changed manager is reported and not replaced'

cp "$data/update.lua" "$work/update"
printf "io.open([[%s]], 'w'):close()\n" "$work/ran" | cat - "$work/update" >"$data/update.lua"
expect 1 manage update --check
says 'refusing to run a modified installer file'
[ ! -e "$work/ran" ] || fail 'a modified installer file was run'
cp "$work/update" "$data/update.lua"
pass 'a modified installer file is not run'

cp "$data/.tomori-managed" "$work/marker"
sed '/^release /d' "$work/marker" >"$data/.tomori-managed"
expect 1 manage doctor
says 'FAIL  release files'
# The shortened digest still matches here, so only the full one can fail.
sed 's/^\(release [^ ]* [0-9a-f]\{12\}\)[0-9a-f]\{52\}/\1'"$(printf '%052d' 0)"'/' \
  "$work/marker" >"$data/.tomori-managed"
! cmp -s "$work/marker" "$data/.tomori-managed" || fail 'the record was not changed'
expect 1 manage doctor
says 'FAIL  release files'
cp "$work/marker" "$data/.tomori-managed"
expect 0 manage doctor
pass 'a deleted or different record is reported'

# Rollback
first=$(current)
printf 'Changed license\n' >"$source/LICENSE"
printf '%s\n' '-- second' >>"$source/installer/manager.lua"
printf '%s\n' '# second' >>"$source/bin/tomorivictl"
expect 0 install_source
second=$(current)
[ "$first" != "$second" ] || fail 'a new license did not change the build'
expect 0 manage doctor
expect 0 manage rollback
[ "$(current)" = "$first" ] || fail 'rollback did not activate the first release'
expect 0 manage doctor
damaged 'installer file semver.lua' "$data/semver.lua"
printf '%s\n' '-- changed' >>"$data/manager.lua"
expect 1 manage doctor
says 'FAIL  installer file manager.lua'
cp "$source/installer/manager.lua" "$data/manager.lua"
rm "$data/$second/installer/legal/TERMS.ko.md"
expect 1 manage rollback
says 'missing or modified'
[ "$(current)" = "$first" ] || fail 'a refused rollback changed the release'
cp "$source/installer/legal/TERMS.ko.md" "$data/$second/installer/legal/"
expect 0 manage rollback
[ "$(current)" = "$second" ] || fail 'rollback did not return to the second release'
pass 'rollback keeps working and checks legal files'

# Damage during installation. The wrapper changes bytes while they are written,
# or, for the release, after the staged copy has been checked.
cat >"$work/faulty.lua" <<'EOF'
local uv, target, paths, done = vim.uv, vim.env.FAULT_TARGET, {}, false
local open, write, rename = uv.fs_open, uv.fs_write, uv.fs_rename
uv.fs_open = function(path, ...)
  local fd, err, code = open(path, ...)
  if fd then
    paths[fd] = path
  end
  return fd, err, code
end
uv.fs_write = function(fd, data, ...)
  local path = paths[fd] or ''
  -- Only the first write fails, so that the original file can be restored.
  if not done and vim.startswith(path, vim.env.FAULT_ROOT) and path:find(target, 1, true) then
    done = true
    data = data:sub(1, -2) .. ' '
  end
  return write(fd, data, ...)
end
uv.fs_rename = function(from, to)
  if target == 'renamed' and from:find('/.staging-', 1, true) then
    local file = assert(io.open(from .. '/LICENSE', 'a'))
    file:write('x')
    file:close()
  end
  return rename(from, to)
end
table.remove(arg, 1)
dofile(vim.env.FAULT_MANAGER)
EOF
printf 'Third license\n' >"$source/LICENSE"
for name in manager.lua semver.lua update.lua; do
  printf '%s\n' '-- third' >>"$source/installer/$name"
done
printf '%s\n' '# third' >>"$source/bin/tomorivictl"
FAULT_MANAGER="$source/installer/manager.lua"
FAULT_ROOT="$HOME"
export FAULT_MANAGER FAULT_ROOT
fingerprint >"$work/before"
for FAULT_TARGET in /LICENSE /installer/legal/TERMS.md /lua/tomori/VERSION renamed \
  tomori-vim/manager.lua tomori-vim/semver.lua tomori-vim/update.lua bin/tomorivictl; do
  export FAULT_TARGET
  expect 1 lua "$work/faulty.lua" "$FAULT_MANAGER" install yes "$source" profile=minimal
  grep -E 'do(es)? not match the source' "$work/output" >/dev/null ||
    fail "$FAULT_TARGET: wrong reason"
  fingerprint >"$work/after"
  cmp -s "$work/before" "$work/after" || fail "$FAULT_TARGET: the installation changed"
done
expect 0 manage doctor
expect 0 install_source
expect 0 manage doctor
pass 'files damaged during installation are never activated'

# Sources without legal files, and releases made before records existed
sandbox legacy
rm -r "$source/LICENSE" "$source/installer/legal"
expect 0 install_source
expect 0 manage doctor
# Rewrites the installation the way earlier managers left it.
cat >"$work/legacy.lua" <<'EOF'
local data = arg[1]
local old = vim.uv.fs_readlink(data .. '/current')
local release = data .. '/' .. old
local function read(path)
  local file = assert(io.open(path, 'rb'))
  local text = file:read('*a')
  file:close()
  return text
end
local function write(path, text)
  local file = assert(io.open(path, 'wb'))
  file:write(text)
  file:close()
end
local tools = release .. '/lua/tomori/installer.sha256'
write(tools, (read(tools):gsub('#[^\n]*\n', '')))
local marker = read(data .. '/.tomori-managed'):gsub('release [^\n]*\n', '')
marker = marker:gsub(vim.fn.sha256(read(data .. '/manager.lua')) .. '\n', '')
write(data .. '/.tomori-managed', marker)
local files = { 'init.lua' }
for name, kind in vim.fs.dir(release .. '/lua', { depth = 100 }) do
  if kind == 'file' then
    table.insert(files, 'lua/' .. name)
  end
end
table.sort(files)
local parts = {}
for _, name in ipairs(files) do
  table.insert(parts, vim.fn.sha256(name) .. vim.fn.sha256(read(release .. '/' .. name)))
end
local id = old:gsub('%x+$', vim.fn.sha256(table.concat(parts)):sub(1, 12))
assert(id ~= old and vim.uv.fs_rename(release, data .. '/' .. id))
assert(vim.uv.fs_unlink(data .. '/current') and vim.uv.fs_symlink(id, data .. '/current'))
EOF
lua "$work/legacy.lua" "$data"
legacy=$(current)
expect 0 manage doctor
says 'predates full integrity records'
damaged 'release files' "$data/$legacy/init.lua"
printf 'Added\n' >"$data/$legacy/LICENSE"
expect 1 manage doctor
rm "$data/$legacy/LICENSE"
damaged 'launcher' "$launcher"
printf 'New license\n' >"$source/LICENSE"
printf '%s\n' '-- new' >>"$source/installer/manager.lua"
expect 0 install_source
expect 0 manage doctor
expect 0 manage rollback
[ "$(current)" = "$legacy" ] || fail 'rollback did not restore the earlier release'
expect 0 manage doctor
expect 0 manage rollback
expect 0 manage doctor
pass 'earlier releases and sources without legal files still work'

# Links in place of legal files
rm "$source/LICENSE"
ln -s "$work/marker" "$source/LICENSE"
before=$(current)
expect 1 install_source
says 'expected a regular file'
[ "$(current)" = "$before" ] || fail 'a refused source changed the release'
pass 'linked legal files are refused'

# Private language tools. The setup keeps them in toolchain/, which has its own
# marker, so they outlive an installation that was removed by hand.
sandbox toolchain
tools="$data/toolchain"

make_toolchain() {
  rm -rf -- "$tools"
  mkdir -p "$tools/venv/bin" "$tools/node_modules/.bin"
  printf 'tomori.vim toolchain 1\n' >"$tools/.tomori-toolchain"
  printf 'fixture\n' >"$tools/venv/bin/ruff"
  ln -s ../../venv/bin/ruff "$tools/node_modules/.bin/server"
}

# Removes the installation, but not the private tools.
uninstall() {
  find "$data" -mindepth 1 -maxdepth 1 ! -name toolchain -exec rm -rf -- {} +
  rm -f -- "$launcher"
}

# refused MESSAGE checks that nothing is installed and nothing is changed.
refused() {
  fingerprint >"$work/before"
  expect 1 install_source
  says "$1"
  fingerprint >"$work/after"
  cmp -s "$work/before" "$work/after" || fail 'a refused installation changed files'
}

expect 0 install_source
make_toolchain
expect 0 manage doctor
uninstall
fingerprint >"$work/tools"
FAULT_MANAGER="$source/installer/manager.lua"
FAULT_ROOT="$HOME"
FAULT_TARGET=bin/tomorivictl
export FAULT_MANAGER FAULT_ROOT FAULT_TARGET
expect 1 lua "$work/faulty.lua" "$FAULT_MANAGER" install yes "$source" profile=minimal
says 'does not match the source'
fingerprint >"$work/after"
cmp -s "$work/tools" "$work/after" || fail 'a failed installation changed the private tools'
expect 0 install_source
expect 0 manage doctor
uninstall
fingerprint >"$work/after"
cmp -s "$work/tools" "$work/after" || fail 'a new installation changed the private tools'
pass 'private tools outlive an installation and allow a new one'

unusable='refusing to use a tool directory not created by tomori.vim'
rm "$tools/.tomori-toolchain"
refused "$unusable"
: >"$tools/.tomori-toolchain"
refused "$unusable"
printf 'tomori.vim toolchain 1\nmore\n' >"$tools/.tomori-toolchain"
refused "$unusable"
printf 'tomori.vim toolchain 1\n' >"$work/tool marker"
ln -sf "$work/tool marker" "$tools/.tomori-toolchain"
refused "$unusable"
rm "$tools/.tomori-toolchain"
mkdir "$tools/.tomori-toolchain"
refused "$unusable"
make_toolchain
mv "$tools" "$box/elsewhere"
ln -s "$box/elsewhere" "$tools"
refused "$unusable"
rm "$tools"
printf 'tomori.vim toolchain 1\n' >"$tools"
refused "$unusable"
rm "$tools"
make_toolchain
for name in stray releases .hidden; do
  mkdir "$data/$name"
  refused 'refusing to use a directory not created by tomori.vim'
  rmdir "$data/$name"
done

# Another owner is simulated, because creating one needs administrator rights.
cat >"$work/owner.lua" <<'EOF'
local uv, manager = vim.uv, arg[1]
local lstat = uv.fs_lstat
uv.fs_lstat = function(path, ...)
  local stat, err, code = lstat(path, ...)
  if stat and path == vim.env.FOREIGN_PATH then
    stat.uid = stat.uid + 1
  end
  return stat, err, code
end
table.remove(arg, 1)
dofile(manager)
EOF
for FOREIGN_PATH in "$tools" "$tools/.tomori-toolchain"; do
  export FOREIGN_PATH
  expect 1 lua "$work/owner.lua" "$FAULT_MANAGER" install yes "$source" profile=minimal
  says "$unusable"
done
[ ! -e "$data/.tomori-managed" ] || fail 'a refused directory was taken over'
expect 0 install_source
expect 0 manage doctor
pass 'other directories and tool directories without a valid marker are refused'

[ ! -e "$work/tools.log" ] || fail 'an external tool was called'
printf '%d integrity tests passed\n' "$passed"
