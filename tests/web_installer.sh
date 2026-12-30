#!/bin/sh
# Tests the standalone install.sh built by scripts/installer/build.sh. Sources
# are copied first, so the checkout is neither changed nor needed at run time.
# Every run gets an empty HOME and TMPDIR and an environment without a terminal.
set -eu

root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
# Resolved before HOME changes, because version managers look it up there.
nvim=$(command -v "${NVIM_BIN:-nvim}")
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
trap 'exit 1' HUP INT TERM

mkdir "$scratch/bin" "$scratch/real" "$scratch/stub"
ln -s "$nvim" "$scratch/bin/nvim"
for tool in curl wget ssh sudo apt-get dnf pacman npm npx pip uv; do
  ln -s "$root/tests/fakes/tool" "$scratch/bin/$tool"
done

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  [ ! -f "$scratch/output" ] || sed 's/^/  | /' "$scratch/output" >&2
  exit 1
}

ok() {
  passed=$((passed + 1))
  printf 'ok %d - %s\n' "$passed" "$1"
}
passed=0

# Runs a command in a new box and sets rc. setsid removes the controlling
# terminal, so /dev/tty cannot be opened even when make runs in a terminal.
run() {
  box=$scratch/box
  rm -rf -- "$box"
  mkdir -p "$box/home dir" "$box/tmp dir" "$box/cwd"
  rc=0
  (cd -- "$box/cwd" && exec env -i HOME="$box/home dir" TMPDIR="$box/tmp dir" \
    PATH="$scratch/bin:/usr/bin:/bin" LANG=C.UTF-8 TERM=xterm-256color \
    TOMORI_TEST_LOG="$scratch/tools.log" SCRIPT="$script" STUB="${STUB:-}" \
    timeout 120 setsid -w "$@") >"$scratch/output" 2>&1 </dev/null || rc=$?
  [ ! -e "$scratch/tools.log" ] || fail "a blocked external tool was called"
}

# Runs $script the way "curl ... | sh -s -- ARGS" does.
# shellcheck disable=SC2016
piped() {
  run sh -c 'cat "$SCRIPT" | sh -s -- "$@"' sh "$@"
}

expect() {
  [ "$rc" -eq "$1" ] || fail "$2: exit status $rc instead of $1"
}

# Neovim leaves its own directory in TMPDIR, so only the bundle's is checked.
no_leftovers() {
  [ -z "$(find "$box/tmp dir" -name 'tomori-vim-installer.*')" ] ||
    fail "$1: temporary files remain"
}

untouched() {
  no_leftovers "$1"
  [ -z "$(find "$box/home dir" "$box/cwd" -mindepth 1)" ] ||
    fail "$1: files were written"
}

build() {
  sh "$1/scripts/installer/build.sh" "$2" >"$scratch/output" 2>&1
}

unpack() {
  mkdir "$2"
  sed -n "/<<'TOMORI_PAYLOAD'/,/^TOMORI_PAYLOAD\$/p" "$1" | sed '1d;$d' |
    base64 -d | tar -xzf - -C "$2"
}

# The expected tree has every runtime file of the checkout. A new one that the
# build does not know about therefore fails here instead of being left out.
real=$scratch/real
mkdir -p "$real/scripts"
(cd -- "$root" && cp -R bin installer lua init.lua install.sh LICENSE "$real/")
cp -R "$real" "$scratch/expected"
rmdir "$scratch/expected/scripts"
cp -R "$root/scripts/installer" "$real/scripts/"

# Unrelated files that a developer checkout can contain.
mkdir "$real/docs" "$real/.git"
for file in .env .git/config docs/note.md installer/.env lua/tomori/secret.key; do
  echo SYNTHETIC >"$real/$file"
done

build "$real" "$scratch/out" || fail "the build failed"
# Neither the time nor the umask of a build may reach its output.
sleep 1
(umask 077 && build "$real" "$scratch/again") || fail "the second build failed"
diff -r "$scratch/out" "$scratch/again" >"$scratch/output" ||
  fail "two builds of the same sources differ"
[ "$(cd -- "$scratch/out" && find . -type f | LC_ALL=C sort | tr '\n' ' ')" = \
  "./install.sh ./install.sh.sha256 " ] || fail "unexpected build output"
(cd -- "$scratch/out" && sha256sum -c install.sh.sha256) \
  >"$scratch/output" 2>&1 || fail "the published checksum is wrong"
ok "the build is deterministic and has a valid checksum"

unpack "$scratch/out/install.sh" "$scratch/unpacked"
diff -r -x SHA256SUMS "$scratch/expected" "$scratch/unpacked" >"$scratch/output" ||
  fail "the payload differs from the runtime files"
(cd -- "$scratch/unpacked" && sha256sum -c --strict SHA256SUMS) \
  >"$scratch/output" 2>&1 || fail "the file list has wrong checksums"
ok "the payload has every runtime file and nothing else"

# With the source tree gone, only the payload can supply the files.
mv "$real" "$scratch/moved"
script=$scratch/out/install.sh
piped --help
expect 0 "--help"
grep -q '^Usage:' "$scratch/output" || fail "--help printed no usage"
grep -q '^  --verify ' "$scratch/output" || fail "--help does not explain --verify"
untouched "--help"
piped --check
expect 0 "--check"
untouched "--check"
piped --verify
expect 0 "--verify"
untouched "--verify"
piped --verify --check
expect 2 "--verify with another option"
untouched "--verify with another option"
# Each document needs its own option; one never stands for the other.
for option in '' --accept-terms --accept-license; do
  piped --non-interactive --profile minimal ${option:+"$option"}
  [ "$rc" -ne 0 ] || fail "installation succeeded with only: ${option:-no acceptance}"
  untouched "acceptance: ${option:-none}"
done
ok "unattended installation needs both acceptance options"
piped --non-interactive --accept-terms --accept-license \
  --profile minimal --languages python,c
expect 0 "--non-interactive"
no_leftovers "--non-interactive"
installed=$box/home\ dir/.local/bin/tomorivictl
[ -x "$installed" ] || fail "tomorivictl was not installed"
env -i HOME="$box/home dir" TMPDIR="$box/tmp dir" LANG=C.UTF-8 \
  PATH="$scratch/bin:/usr/bin:/bin" "$installed" --headless +qa \
  >"$scratch/output" 2>&1 </dev/null || fail "the installed editor does not start"
[ ! -s "$scratch/output" ] || fail "the installed editor reports errors"
ok "help, check and installation work without a checkout"
mv "$scratch/moved" "$real"

# This install.sh shows what the wrapper passes on. Its marker file proves
# whether anything from the payload ran.
stub=$scratch/stub
cp -R "$real/." "$stub/"
cat >"$stub/install.sh" <<'STUB'
#!/bin/sh
: >"$HOME/ran"
printf '<%s>\n' "$@"
if [ -t 0 ]; then echo terminal; else echo no-terminal; fi
[ "$STUB" != signal ] || { kill -TERM 0; sleep 5; }
exit 7
STUB
build "$stub" "$scratch/stub-out" || fail "the stub build failed"
script=$scratch/stub-out/install.sh

piped --check 'two words' '' '*' "it's" "\$HOME"
expect 7 "argument passing"
printf '<%s>\n' --check 'two words' '' '*' "it's" "\$HOME" >"$scratch/args"
echo no-terminal >>"$scratch/args"
diff "$scratch/args" "$scratch/output" >&2 || fail "arguments were changed"
no_leftovers "failed installation"
ok "arguments and the exit status are passed on"

STUB=signal
# Without the pipe, the status and the end of the run are the wrapper's own.
run sh "$script" --check
STUB=
expect 143 "SIGTERM"
[ -e "$box/home dir/ran" ] || fail "SIGTERM: install.sh did not run"
no_leftovers "SIGTERM"
ok "a signal removes the temporary files"

for args in '' --tui '--profile minimal' '--profile --check' --install-deps; do
  # shellcheck disable=SC2086
  piped $args
  expect 1 "no terminal, arguments '$args'"
  untouched "no terminal, arguments '$args'"
done
ok "interactive modes fail without a terminal"

# Neovim supplies a real terminal; the script itself still arrives by pipe.
cat >"$scratch/pty.lua" <<'LUA'
local output = {}
local job = vim.fn.jobstart({ "sh", "-c", 'cat "$SCRIPT" | sh -s -- --tui' }, {
  pty = true,
  on_stdout = function(_, data) output[#output + 1] = table.concat(data, "\n") end,
})
local code = vim.fn.jobwait({ job }, 60000)[1]
io.write((table.concat(output):gsub("\r", "")))
os.exit(code < 0 and 99 or code)
LUA
run nvim --clean --headless -n -l "$scratch/pty.lua"
expect 7 "terminal"
grep -qx terminal "$scratch/output" || fail "install.sh got no terminal"
no_leftovers "terminal"
ok "a piped script uses the terminal"

# --check needs no terminal, so only the damage can stop these scripts.
good=$script
script=$scratch/damaged.sh
damaged() {
  piped --check
  [ "$rc" -ne 0 ] || fail "$1: exit status 0"
  untouched "$1"
}
size=$(wc -c <"$good")
start=$(grep -n "<<'TOMORI_PAYLOAD'" "$good" | cut -d: -f1)
head -n "$((start - 1))" "$good" >"$script"
damaged "cut before the payload"
for bytes in $((size / 2)) $((size - 200)) $((size - 20)) $((size - 3)); do
  head -c "$bytes" "$good" >"$script"
  damaged "cut to $bytes of $size bytes"
done
ok "a truncated script writes nothing"

# Each change keeps the script valid shell and the payload valid base64.
sed "$((start + 2))s/^\(.\{9\}\)\(.*\)\(.\)\$/\1\3\2/" "$good" >"$script"
! cmp -s "$good" "$script" || fail "the payload was not changed"
damaged "changed payload"
grep -q checksum "$scratch/output" || fail "the damage was not reported"
sed "$((start + 2))d" "$good" >"$script"
damaged "missing payload line"
sed '/^ *payload_sha256=/s/[0-9a-f]\{64\}/'"$(printf '%064d' 0)"'/' "$good" >"$script"
! cmp -s "$good" "$script" || fail "the digest was not changed"
damaged "changed digest"
ok "a corrupt script writes nothing"

# A new outer digest hides these changes from the first check, so only the list of
# files inside the payload can find them.
repack() {
  tar -czf "$scratch/payload.tar.gz" -C "$1" .
  digest=$(sha256sum <"$scratch/payload.tar.gz")
  head -n "$start" "$good" |
    sed "/^ *payload_sha256=/s/[0-9a-f]\{64\}/${digest%% *}/" >"$script"
  base64 "$scratch/payload.tar.gz" >>"$script"
  sed -n '/^TOMORI_PAYLOAD$/,$p' "$good" >>"$script"
}
repack "$scratch/unpacked"
piped --verify
expect 0 "repacked without a change"
for change in changed missing additional symlink hardlink list; do
  rm -rf "$scratch/bad"
  cp -R "$scratch/unpacked" "$scratch/bad"
  case $change in
  changed) echo '-- changed' >>"$scratch/bad/lua/tomori/init.lua" ;;
  missing) rm "$scratch/bad/installer/legal/TERMS.ko.md" ;;
  additional) echo SYNTHETIC >"$scratch/bad/lua/tomori/new.lua" ;;
  symlink) ln -s init.lua "$scratch/bad/lua/tomori/new.lua" ;;
  hardlink) ln "$scratch/bad/init.lua" "$scratch/bad/lua/tomori/new.lua" ;;
  list) rm "$scratch/bad/SHA256SUMS" ;;
  esac
  repack "$scratch/bad"
  for mode in --verify --check; do
    piped "$mode"
    expect 1 "$change file, $mode"
    grep -q 'unpacked files do not match' "$scratch/output" ||
      fail "$change file, $mode: the damage was not reported"
    untouched "$change file, $mode"
  done
done
ok "every unpacked file is verified before install.sh runs"

for file in LICENSE installer/legal/TERMS.md installer/legal/TERMS.ko.md \
  installer/agreements.lua installer/provision.sh installer/toolchain.lua \
  installer/agent.sh installer/enable.lua; do
  mv "$real/$file" "$scratch/kept"
  if build "$real" "$scratch/legal"; then fail "the build accepted a missing $file"; fi
  echo >"$real/$file"
  if build "$real" "$scratch/legal"; then fail "the build accepted an empty $file"; fi
  [ ! -e "$scratch/legal/install.sh" ] || fail "a failed build left a script"
  # A link to a valid document outside the checkout is refused as well.
  rm "$real/$file"
  ln -s "$scratch/kept" "$real/$file"
  if build "$real" "$scratch/legal"; then fail "the build accepted a linked $file"; fi
  [ ! -e "$scratch/legal/install.sh" ] || fail "a failed build left a script"
  rm "$real/$file"
  mv "$scratch/kept" "$real/$file"
done
ok "the build requires the legal documents and the setup modules"

# The output is named like the entry point of a checkout, which must survive.
other=$scratch/other
mkdir "$other"
echo 'echo another checkout' >"$other/install.sh"
cp "$other/install.sh" "$scratch/entry"
ln -s "$real" "$scratch/alias"
mkdir "$scratch/link"
ln -s "$real/install.sh" "$scratch/link/install.sh"
for directory in "$real" "$real/scripts/.." "$scratch/alias" "$real/installer" \
  "$real/new" "$other" "$scratch/link"; do
  if build "$real" "$directory"; then fail "the build wrote to $directory"; fi
done
if (cd -- "$real" && sh scripts/installer/build.sh .) >"$scratch/output" 2>&1; then
  fail "the build wrote to the current checkout"
fi
cmp "$scratch/expected/install.sh" "$real/install.sh" || fail "install.sh was replaced"
cmp "$scratch/entry" "$other/install.sh" || fail "another install.sh was replaced"
if [ -e "$real/new" ] || [ -e "$real/install.sh.sha256" ] || [ -e "$real/installer/install.sh" ]; then
  fail "a refused build left files"
fi
(cd / && sh "$real/scripts/installer/build.sh") >"$scratch/output" 2>&1 ||
  fail "the default build failed"
build "$real" "$real/dist" || fail "an earlier output was not replaced"
cmp "$scratch/out/install.sh" "$real/dist/install.sh" || fail "dist has another script"
rm -rf "$real/dist"
ok "the build never replaces the install.sh of a checkout"

mv "$real/installer/legal" "$scratch/kept"
ln -s "$scratch/kept" "$real/installer/legal"
if build "$real" "$scratch/linked"; then fail "a linked directory was accepted"; fi
rm "$real/installer/legal"
mv "$scratch/kept" "$real/installer/legal"
ln -s /etc/hostname "$real/lua/tomori/link.lua"
if build "$real" "$scratch/linked"; then fail "a symbolic link was accepted"; fi
[ ! -e "$scratch/linked/install.sh" ] || fail "a failed build left a script"
ok "the build refuses symbolic links"

printf '%d web installer tests passed\n' "$passed"
