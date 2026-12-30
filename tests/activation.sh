#!/bin/sh
# Tests the private tool directories of bin/tomorivictl and installer/enable.lua.
# Everything runs in a scratch directory with an environment built from nothing.
# Every tool is a local stand-in that records its calls; none may be called.
set -eu

root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
# Resolved before HOME changes, because version managers look it up there.
nvim=$(command -v "${NVIM_BIN:-nvim}")
scratch=$(realpath -- "$(mktemp -d)")
trap 'rm -rf -- "$scratch"' EXIT
trap 'exit 1' HUP INT TERM

data="$scratch/data dir"
config="$scratch/config dir"
settings="$config/tomori-vim/settings.json"
tools=$data/tomori-vim/toolchain
source="$scratch/source dir"
work="$scratch/work dir"
out=$scratch/output.txt
launcher=$root/bin/tomorivictl
mkdir -p "$scratch/bin" "$scratch/user bin" "$scratch/home" "$config" "$work" \
  "$tools/venv/bin" "$tools/node_modules/.bin" "$source/installer" "$source/lua/tomori"
ln -s "$nvim" "$scratch/bin/nvim"
ln -s "$root" "$data/tomori-vim/current"
cp "$root/installer/enable.lua" "$source/installer/"
cp -R "$root/lua/tomori/settings" "$source/lua/tomori/"
for tool in ty ruff python3; do cp "$root/tests/fakes/tool" "$tools/venv/bin/$tool"; done
cp "$root/tests/fakes/tool" "$tools/node_modules/.bin/typescript-language-server"
echo 'tomori.vim toolchain 1' >"$tools/.tomori-toolchain"
private=$tools/venv/bin:$tools/node_modules/.bin
cd -- "$work"

passed=0
ok() {
  passed=$((passed + 1))
  printf 'ok %d - %s\n' "$passed" "$1"
}
fail() {
  printf 'FAIL: %s\n' "$1" >&2
  sed 's/^/  | /' "$out" >&2
  exit 1
}

path="$scratch/user bin:$scratch/bin:/usr/bin:/bin"
isolated() {
  env -i HOME="$scratch/home" XDG_CONFIG_HOME="$config" XDG_DATA_HOME="$data" \
    XDG_STATE_HOME="$scratch/state" XDG_CACHE_HOME="$scratch/cache" PATH="$path" \
    LANG=C.UTF-8 TERM=xterm-256color NVIM_LOG_FILE=/dev/null \
    DBUS_SESSION_BUS_ADDRESS="unix:path=$scratch/no-bus" \
    TOMORI_TEST_LOG="$scratch/tools.log" timeout 60 "$@" >"$out" 2>&1 </dev/null
}

# Prints a Lua expression evaluated in the real editor, started by the launcher.
editor() {
  result=$scratch/result.txt
  rm -f "$result"
  isolated env EXPRESSION="$1" RESULT="$result" sh "$launcher" --headless \
    -c 'lua vim.fn.writefile({ tostring(loadstring("return " .. vim.env.EXPRESSION)()) }, vim.env.RESULT)' \
    -c 'qa!' || fail "editor failed: $1"
  [ -f "$result" ] || fail "editor gave no result: $1"
  cat "$result"
}
expect() {
  actual=$(editor "$2")
  [ "$actual" = "$3" ] || fail "$1: expected <$3>, got <$actual>"
}

activate() {
  isolated env NVIM_APPNAME=tomori-vim nvim --clean -i NONE -n \
    -l "$source/installer/enable.lua" "$@"
}
write() {
  mkdir -p "${settings%/*}"
  printf '%s\n' "$1" >"$settings"
}
refuse() {
  cp "$settings" "$scratch/before.json"
  if activate; then fail "$1: was accepted"; fi
  grep -q "$2" "$out" || fail "$1: wrong reason"
  cmp -s "$settings" "$scratch/before.json" || fail "$1: the file changed"
  leftovers "$1"
}
leftovers() {
  [ -z "$(find "$config" -name '.settings.json.*')" ] || fail "$1: temporary file left"
}

expect 'private directories follow PATH' 'vim.env.PATH' "$path:$private"
for tool in ty ruff; do
  expect "$tool" "vim.fn.exepath('$tool')" "$tools/venv/bin/$tool"
done
expect server "vim.fn.exepath('typescript-language-server')" \
  "$tools/node_modules/.bin/typescript-language-server"
ok 'the editor finds private tools'

mv "$tools/.tomori-toolchain" "$scratch/toolchain-marker"
expect 'no ownership marker' 'vim.env.PATH' "$path"
ln -s "$scratch/toolchain-marker" "$tools/.tomori-toolchain"
expect 'linked ownership marker' 'vim.env.PATH' "$path"
rm "$tools/.tomori-toolchain"
printf 'tomori.vim toolchain 2\n' >"$tools/.tomori-toolchain"
expect 'wrong marker version' 'vim.env.PATH' "$path"
printf 'tomori.vim toolchain 1' >"$tools/.tomori-toolchain"
expect 'missing marker newline' 'vim.env.PATH' "$path"
printf 'tomori.vim toolchain 1\n\n' >"$tools/.tomori-toolchain"
expect 'extra marker newline' 'vim.env.PATH' "$path"
mv "$scratch/toolchain-marker" "$tools/.tomori-toolchain"
ok 'unmanaged toolchains are not added to PATH'

cp "$root/tests/fakes/tool" "$scratch/user bin/ruff"
expect 'user tool' "vim.fn.exepath('ruff')" "$scratch/user bin/ruff"
rm "$scratch/user bin/ruff"
plain=$path
path=$path:$private
expect 'nested launch' 'vim.env.PATH' "$path"
path=$plain
ok 'tools on PATH come first and nested launches add nothing'

mv "$tools/venv" "$scratch/venv elsewhere"
mkdir -p "$scratch/home/.local/bin"
touch "$scratch/home/.local/bin/choco-pi"
expect 'nonexecutable choco-pi' 'vim.env.PATH' "$path:$tools/node_modules/.bin"
cp "$root/tests/fakes/tool" "$scratch/home/.local/bin/choco-pi"
chmod +x "$scratch/home/.local/bin/choco-pi"
expect 'user command directory' 'vim.env.PATH' \
  "$path:$scratch/home/.local/bin:$tools/node_modules/.bin"
expect 'choco-pi' "vim.fn.exepath('choco-pi')" "$scratch/home/.local/bin/choco-pi"
plain=$path
path=$scratch/home/.local/bin:$path
expect 'user command directory on PATH' 'vim.env.PATH' "$path:$tools/node_modules/.bin"
path=$plain
rm -r "$scratch/home/.local/bin"
ok 'the editor finds choco-pi in the user command directory'

ln -s "$scratch/venv elsewhere" "$tools/venv"
expect 'linked directory' 'vim.env.PATH' "$path:$tools/node_modules/.bin"
rm "$tools/venv"
expect 'missing directory' 'vim.env.PATH' "$path:$tools/node_modules/.bin"
mv "$scratch/venv elsewhere" "$tools/venv"
real=$data
data="$scratch/data:dir"
mv "$real" "$data"
expect 'colon' 'vim.env.PATH' "$path"
mv "$data" "$real"
data=$real
ok 'missing, linked and inexpressible directories are left out'

lsp="require('tomori.settings').get().lsp"
expect 'default' "$lsp" false
expect 'default server' "vim.lsp.is_enabled('ty')" false
[ ! -e "$settings" ] || fail 'starting the editor wrote settings'
ok 'installed tools alone do not enable language servers'

# A module in the working directory must never replace the trusted one.
mkdir -p "$work/lua/tomori/settings" "$work/tomori/settings"
for path_name in lua/tomori/settings tomori/settings; do
  for module in store schema; do
    echo "error('loaded from the working directory')" >"$work/$path_name/$module.lua"
  done
done
activate || fail 'enable without a settings file'
cat >"$scratch/expected.json" <<'EOF'
{"cursorline":true,"formatOnSave":false,"lsp":true,"number":true,"relativenumber":true,"tabstop":4,"version":1,"wrap":false}
EOF
same() {
  isolated env SETTINGS="$settings" EXPECTED="$scratch/expected.json" nvim --clean -l "$scratch/same.lua" ||
    fail "$1: unexpected settings"
}
cat >"$scratch/same.lua" <<'EOF'
local function read(name)
  return vim.json.decode(table.concat(vim.fn.readfile(vim.env[name]), '\n'))
end
assert(vim.deep_equal(read('SETTINGS'), read('EXPECTED')), vim.inspect(read('SETTINGS')))
EOF
same 'new file'
leftovers 'new file'
expect 'enabled' "$lsp" true
ok 'explicit activation creates settings from trusted modules only'

cp "$settings" "$scratch/before.json"
touch -d '2001-01-01 00:00:00' "$settings"
before=$(stat -c '%i %Y' "$settings")
activate || fail 'enable twice'
[ "$before" = "$(stat -c '%i %Y' "$settings")" ] || fail 'an enabled file was rewritten'
ok 'activation is idempotent'

write '{"version":1,"number":false,"wrap":true,"tabstop":2,"formatOnSave":false,"lsp":false}'
chmod 640 "$settings"
activate || fail 'enable with existing settings'
cat >"$scratch/expected.json" <<'EOF'
{"cursorline":true,"formatOnSave":false,"lsp":true,"number":false,"relativenumber":true,"tabstop":2,"version":1,"wrap":true}
EOF
same 'existing file'
[ "$(stat -c %a "$settings")" = 640 ] || fail 'the file mode changed'
ok 'other settings and the file mode are kept'

write '{"version":1,'
refuse 'invalid JSON' 'not valid JSON'
write '{"version":2,"lsp":false}'
refuse 'other version' 'supported version'
write '{"version":1,"unknownThing":"hidden-value"}'
refuse 'unsupported key' 'unsupported key'
if grep -q 'unknownThing\|hidden-value' "$out"; then fail 'an unsupported key was echoed'; fi
write '{"version":1,"lsp":"yes"}'
refuse 'invalid value' 'invalid value'
ok 'invalid settings are refused and unchanged'

rm "$settings"
echo '{"version":1,"lsp":false}' >"$scratch/target.json"
ln -s "$scratch/target.json" "$settings"
refuse 'symbolic link' 'symbolic link'
[ -L "$settings" ] || fail 'the link was replaced'
rm "$settings"
ln -s "$scratch/absent.json" "$settings"
if activate; then fail 'a dangling link was accepted'; fi
[ -L "$settings" ] || fail 'the dangling link was replaced'
[ ! -e "$scratch/absent.json" ] || fail 'a dangling link was followed'
rm "$settings"
ok 'symbolic links are never replaced or followed'

# Another writer changes the file between loading and saving.
write '{"version":1,"lsp":false}'
cp "$source/lua/tomori/settings/store.lua" "$scratch/store.lua"
cat >"$source/lua/tomori/settings/store.lua" <<EOF
local store = dofile([[$scratch/store.lua]])
local load = store.load
store.load = function()
  local snapshot = load()
  vim.fn.writefile({ '{"version":1,"lsp":false,"wrap":true}' }, snapshot.path)
  return snapshot
end
return store
EOF
if activate; then fail 'a stale snapshot was saved'; fi
grep -q 'changed on disk' "$out" || fail 'wrong reason for a stale snapshot'
[ "$(cat "$settings")" = '{"version":1,"lsp":false,"wrap":true}' ] ||
  fail 'a concurrent change was lost'
leftovers stale
rm "$source/lua/tomori/settings/store.lua"
ln -s "$scratch/store.lua" "$source/lua/tomori/settings/store.lua"
refuse 'linked module' 'not a regular file'
rm "$source/lua/tomori/settings/store.lua"
refuse 'missing module' 'not a regular file'
cp "$scratch/store.lua" "$source/lua/tomori/settings/store.lua"
ok 'stale settings and untrusted modules are refused'

if isolated nvim --clean -i NONE -n -l "$source/installer/enable.lua"; then
  fail 'a missing NVIM_APPNAME was accepted'
fi
if isolated env NVIM_APPNAME=tomori-vim XDG_CONFIG_HOME=relative nvim --clean -i NONE -n \
  -l "$source/installer/enable.lua"; then
  fail 'a relative XDG_CONFIG_HOME was accepted'
fi
if activate extra; then fail 'an argument was accepted'; fi
[ -z "$(find "$work" "$config" -name settings.json ! -path "$settings")" ] ||
  fail 'settings were written elsewhere'
ok 'ambiguous configuration locations are refused'

if [ -e "$scratch/tools.log" ]; then
  cp "$scratch/tools.log" "$out"
  fail 'a tool was called'
fi
ok 'no language server or other tool was run'
printf '%d activation tests passed\n' "$passed"
