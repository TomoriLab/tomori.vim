#!/bin/sh
# Tests installer/toolchain.lua and installer/provision.sh with a simulated system.
# No real package manager, language tool or network connection is used.
# shellcheck disable=SC2016 # Command substitutions in test data must stay literal.
set -eu

root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
nvim=$(command -v "${NVIM_BIN:-nvim}")
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
trap 'exit 1' HUP INT TERM
all=python,c,cpp,swift,rust,go,typescript
case_name=start

fail() {
  echo "toolchain ($case_name): $1" >&2
  [ ! -f "$scratch/output" ] || cat "$scratch/output" >&2
  [ ! -f "$scratch/box/calls.log" ] || cat "$scratch/box/calls.log" >&2
  exit 1
}

# Runs Neovim without the developer's own files or environment.
clean_nvim() {
  env -i HOME="$scratch/home" PATH="$PATH" NVIM_LOG_FILE=/dev/null "$nvim" --clean -n -i NONE "$@"
}
mkdir "$scratch/home"

# The selection comes from the active release's profile.
release=$scratch/home/.local/share/tomori-vim/current
profile=$release/lua/tomori/profile.json
selection() { clean_nvim -l "$root/installer/toolchain.lua" selection 2>"$scratch/output"; }
expect_selection() { [ "$(selection)" = "$1" ] || fail "expected the selection \"$1\""; }

case_name=selection
expect_selection "$all on"
mkdir -p "${profile%/*}"
while IFS='|' read -r languages agent completion expected; do
  printf '{"profile":"custom","languages":[%s],"agent":%s,"completion":%s}\n' \
    "$languages" "$agent" "$completion" >"$profile"
  expect_selection "$expected"
done <<'EOF'
"go","python"|false|false|python,go off
|false|true|none on
"c"|true|false|c on
|false|false|none off
EOF
for content in '' 'os.exit(0)' '{"profile":"x","languages":["sh;id"],"agent":true,"completion":true}' \
  '{"profile":"x","languages":["go"],"agent":"on","completion":true}'; do
  printf '%s' "$content" >"$profile"
  if output=$(selection) || [ -n "$output" ]; then fail "accepted the profile: $content"; fi
done
rm -r "$release"
ln -s missing "$release"
if selection >/dev/null; then fail 'accepted a dangling release link'; fi

# Drives provision.sh through a pseudoterminal and answers its prompts in order.
cat >"$scratch/pty.lua" <<'EOF'
local answers, command = vim.split(arg[1], ',', { plain = true }), vim.list_slice(arg, 2)
local output, asked = '', 0
local job = vim.fn.jobstart(command, {
  pty = true,
  width = 200,
  on_stdout = function(id, data)
    output = output .. table.concat(data, '\n')
    local _, prompts = output:gsub('Type %w+ to [%w ]+: ', '')
    while asked < prompts do
      asked = asked + 1
      vim.fn.chansend(id, (answers[asked] or 'unexpected prompt') .. '\n')
    end
  end,
})
local code = vim.fn.jobwait({ job }, 20000)[1]
vim.wait(20)
io.stdout:write(output, '\n')
os.exit(code < 0 and 98 or code)
EOF

box=$scratch/box
data=$box/home/.local/share/tomori-vim
toolchain=$data/toolchain

# Starts a case with an installed editor on a distribution that has no tools.
new_box() {
  case_name=$1
  rm -rf -- "$box"
  mkdir -p "$box/bin" "$box/usr/bin" "$box/etc" "$box/installer" "$data"
  : >"$data/.tomori-managed"
  : >"$box/calls.log"
  id -u >"$box/uid"
  [ "$(id -u)" != 0 ] || echo 'note: running as root, sudo is not exercised' >&2
  printf 'NAME="$(touch %s/pwned)"\nID=%s\n' "$box" "${2:-debian}" >"$box/etc/os-release"
  cp "$root/tests/fakes/toolchain" "$box/fake"
  chmod +x "$box/fake"
  for tool in sudo apt-get dnf pacman id; do ln -s "$box/fake" "$box/usr/bin/$tool"; done
  ln -s "$(command -v stat)" "$box/usr/bin/stat"
  for tool in sed readlink mkdir dirname cat ln; do ln -s "$(command -v "$tool")" "$box/bin/$tool"; done
  ln -s "$box/fake" "$box/bin/nvim"
  # The simulated system is Linux on every host.
  printf '#!/bin/sh\n[ "$*" = -s ] && echo Linux\n' >"$box/bin/uname"
  chmod +x "$box/bin/uname"
  : >"$box/installer/enable.lua"
  # Absolute paths are rewritten here, so the script itself needs no test override.
  sed -e "s#/usr/bin/#$box/usr/bin/#g" -e "s#/usr/lib#$box/usr/lib#g" \
    -e "s#/etc/os-release#$box/etc/os-release#g" "$root/installer/provision.sh" >"$box/installer/provision.sh"
}

add_tool() {
  mkdir -p "${1%/*}"
  ln -s "$box/fake" "$1"
}

in_box() {
  env -i HOME="$box/home" PATH="$box/bin" LANG="${lang:-C}" DISPLAY="${display:-}" RUSTUP_HOME="$box/rustup" \
    TOMORI_TEST_BOX="$box" "$@"
}

# expect STATUS COMMAND...
expect() {
  expected=$1 status=0
  shift
  "$@" >"$scratch/output" 2>&1 || status=$?
  [ "$status" = "$expected" ] || fail "status $status instead of $expected: $*"
  [ ! -e "$box/pwned" ] || fail 'os-release was executed'
}
provision() { in_box /bin/sh "$box/installer/provision.sh" "$@" </dev/null; }
# with_terminal ANSWERS ARGUMENTS...
with_terminal() {
  answers=$1
  shift
  # A clean environment for the driver; the box environment for the script.
  clean_nvim -l "$scratch/pty.lua" "$answers" env -i HOME="$box/home" PATH="$box/bin" LANG=C \
    DISPLAY="${display:-}" RUSTUP_HOME="$box/rustup" TOMORI_TEST_BOX="$box" /bin/sh "$box/installer/provision.sh" "$@"
}
shows() { grep -Fq -- "$1" "$scratch/output" || fail "output lacks: $1"; }
lacks() { ! grep -Fq -- "$1" "$scratch/output" || fail "output has: $1"; }
called() { grep -Fxq -- "$1" "$box/calls.log" || fail "not called: $1"; }
no_calls() { [ ! -s "$box/calls.log" ] || fail 'unexpected calls'; }
enable_call="nvim --clean -i NONE -n -l $box/installer/enable.lua"

new_box usage
for arguments in 'install go' 'install go maybe' 'remove go on' 'install go,$(id) on' 'install go,,c on' \
  'install all on' 'install , on'; do
  # shellcheck disable=SC2086 # Each case lists separate arguments.
  expect 2 provision $arguments
done
expect 0 provision install none off
expect 0 provision dry-run none off
no_calls

new_box dry-run
expect 0 provision dry-run "$all" on
for text in 'apt-get install python3-venv' 'apt-get install clangd' 'apt-get install gopls' \
  'apt-get install rust-analyzer' 'apt-get install npm' 'apt-get install libsecret-tools' \
  "-m venv $toolchain/venv" ':all: ty ruff' "--prefix $toolchain" "'typescript@>=5 <7'" \
  'sourcekit-lsp: Install Swift with Swiftly' 'choco-pi: Install Node.js' 'Dry run: nothing was changed.'; do
  shows "$text"
done
lacks zenity
[ "$(grep -c 'install clangd' "$scratch/output")" = 1 ] || fail 'clangd is planned twice'
no_calls
[ ! -e "$toolchain" ] || fail 'a dry run created a directory'
lang=ko_KR.UTF-8 display=:0 expect 0 provision dry-run go on
shows '미리보기이므로'
shows 'install zenity'

new_box no-terminal
expect 1 provision install go off
shows 'needs a terminal'
no_calls

new_box declined
for answer in '' y INSTALL 'install '; do
  expect 0 with_terminal "$answer" install python,go off
  shows 'Nothing was installed.'
done
no_calls
[ ! -e "$toolchain" ] || fail 'declining created a directory'

new_box install
add_tool "$box/bin/choco-pi"
expect 0 with_terminal install,enable install python,c,cpp,rust,go,typescript on
for tool in venv/bin/ty venv/bin/ruff node_modules/.bin/typescript-language-server .tomori-toolchain; do
  [ -e "$toolchain/$tool" ] || fail "missing $tool"
done
called "$enable_call"
if grep -E 'unsafe|unexpected' "$box/calls.log"; then fail 'unsafe call'; fi
if grep -E 'sudo.*(npm install|pip|venv/)' "$box/calls.log"; then fail 'a user tool ran through sudo'; fi
if [ "$(id -u)" != 0 ]; then called "sudo -- $box/usr/bin/apt-get install clangd"; fi

# A second run installs nothing and leaves the servers alone unless asked again.
: >"$box/calls.log"
expect 0 with_terminal no install python,c,cpp,rust,go,typescript on
shows 'already available'
shows 'was not changed'
no_calls
expect 0 provision install python on
shows 'were not turned on'
expect 0 provision dry-run python on
lacks 'turned on'
: >"$box/fail.nvim"
expect 1 with_terminal enable install go off
shows 'could not be changed'

new_box partial
: >"$box/unavailable.gopls"
expect 1 with_terminal install,no install c,go off
shows 'Installed: clangd'
shows 'gopls: Update the package lists'
rm "$box/unavailable.gopls"
expect 0 with_terminal install,no install c,go off
[ "$(grep -c '^apt-get install clangd$' "$box/calls.log")" = 1 ] || fail 'clangd was installed again'

new_box only-missing-python-tool
add_tool "$box/bin/ty"
expect 0 with_terminal install,no install python off
grep -Eq '^python .* ruff$' "$box/calls.log" || fail 'ruff was not installed'
if grep -Eq '^python .* ty' "$box/calls.log"; then fail 'ty was installed again'; fi

new_box npm-failure
: >"$box/fail.npm"
expect 1 with_terminal install install typescript off
shows 'failed with status 9'
expect 1 with_terminal install install typescript off

new_box interrupted
: >"$box/interrupt.apt-get"
expect 1 with_terminal install install c,go off
shows 'Still missing:'
[ "$(grep -c '^apt-get' "$box/calls.log")" = 1 ] || fail 'continued after an interrupt'

new_box agent
cat >"$box/installer/agent.sh" <<'EOF'
echo "agent.sh $*" >>"$TOMORI_TEST_BOX/agent.log"
[ -e "$TOMORI_TEST_BOX/decline" ] || [ "$*" = --dry-run ] || {
  [ -t 0 ] || exit 98
  mkdir -p "$HOME/.local/bin"
  ln -s "$TOMORI_TEST_BOX/fake" "$HOME/.local/bin/choco-pi"
}
EOF
expect 0 provision dry-run none on
[ "$(cat "$box/agent.log")" = 'agent.sh --dry-run' ] || fail 'the agent preview was not shown'
expect 1 provision install none on
shows 'needs a terminal'
: >"$box/decline"
expect 0 with_terminal install install none on
shows 'choco-pi was not installed.'
rm "$box/decline"
expect 0 with_terminal '' install none on
shows 'Installed: choco-pi'
: >"$box/agent.log"
rm "$box/home/.local/bin/choco-pi"
: >"$box/unavailable.gopls"
expect 1 with_terminal install,install,no install go on
[ -s "$box/agent.log" ] || fail 'a failed tool blocked the agent setup'
: >"$box/agent.log"
expect 0 provision install none on
[ ! -s "$box/agent.log" ] || fail 'the agent setup ran again'

for system in 'fedora|dnf install /usr/bin/gopls|dnf install clang-tools-extra' \
  'arch|pacman -S --needed gopls|pacman -S --needed clang'; do
  new_box "${system%%|*}" "\"${system%%|*}\""
  expect 0 with_terminal install,no install c,go off
  system=${system#*|}
  called "$(printf '%s' "${system%|*}" | sed "s#/usr/bin/#$box/usr/bin/#")"
  called "${system#*|}"
done

for id in linuxmint '$(id)' 'debian ubuntu' '*'; do
  new_box "unsupported $id" "$id"
  expect 0 provision dry-run python,go off
  shows 'gopls: '
  lacks apt-get
  # Nothing can be installed, so there is nothing to confirm.
  expect 1 provision install python,go off
  shows 'Still missing:'
  no_calls
done

new_box rustup
add_tool "$box/bin/rustup"
add_tool "$box/bin/rust-analyzer"
mkdir -p "$box/rustup/toolchains/other/bin"
echo 'default_toolchain = "stable-test"' >"$box/rustup/settings.toml"
add_tool "$box/rustup/toolchains/other/bin/rust-analyzer"
expect 0 with_terminal install,no install rust off
called 'rustup component add rust-analyzer'
if grep -q apt-get "$box/calls.log"; then fail 'the system package was also installed'; fi

new_box swift
# OpenStack's client has the same name, so a program on PATH is not enough.
add_tool "$box/bin/swiftly"
expect 1 provision install swift off
no_calls
swiftly=$box/home/.local/share/swiftly
add_tool "$swiftly/bin/swiftly"
expect 1 provision install swift off
shows 'sourcekit-lsp: Install Swift with Swiftly'
no_calls
echo '{}' >"$swiftly/config.json"
expect 0 with_terminal install,no install swift off
called 'swiftly install latest'

new_box versioned-clangd
add_tool "$box/bin/clangd-19"
expect 0 provision install c off

new_box editor-not-installed
rm "$data/.tomori-managed"
expect 1 provision install python,typescript off
shows 'Install tomori.vim first'
no_calls

new_box foreign-directory
mkdir "$toolchain"
echo keep >"$toolchain/file"
expect 1 provision install python off
shows 'did not create it'
rm -r "$toolchain"
mkdir "$box/elsewhere"
ln -s "$box/elsewhere" "$toolchain"
expect 1 provision install typescript off
shows 'unexpected path'
[ -z "$(ls -A "$box/elsewhere")" ] || fail 'wrote through a link'
no_calls

new_box private-discovery
mkdir -p "$toolchain/venv/bin" "$toolchain/node_modules/.bin"
for tool in venv/bin/ty venv/bin/ruff node_modules/.bin/typescript-language-server node_modules/.bin/tsserver; do
  add_tool "$toolchain/$tool"
done
marker=$toolchain/.tomori-toolchain
reject_private() {
  expect 1 with_terminal enable install "$1" off
  lacks 'Type enable'
  no_calls
}
reject_private python,typescript
printf 'tomori.vim toolchain 1' >"$marker"
reject_private python,typescript
printf '\n\n' >>"$marker"
reject_private python,typescript
echo 'tomori.vim toolchain 1' >"$box/marker"
ln -sf "$box/marker" "$marker"
reject_private python,typescript
rm "$marker"
cp "$box/marker" "$marker"
expect 0 provision dry-run python,typescript off
shows 'already available'
for path in venv/bin venv node_modules/.bin node_modules .; do
  target=$toolchain/$path
  [ "$path" != . ] || target=$toolchain
  mv "$target" "$box/linked"
  ln -s "$box/linked" "$target"
  case $path in node_modules*) reject_private typescript ;; *) reject_private python ;; esac
  rm "$target"
  mv "$box/linked" "$target"
done

new_box other-owner
echo 4242 >"$box/uid"
expect 1 provision install go off
shows 'belongs to another user'
no_calls

echo 'toolchain: ok'
