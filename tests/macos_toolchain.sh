#!/bin/sh
# Tests installer/provision.sh on a simulated Apple Silicon Mac, on Linux and macOS.
# Homebrew, Apple's tools and uname are fakes, and the system paths in the copied
# scripts lead to them. Neovim is not needed; script(1) provides the terminal.
set -eu

root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
# mktemp on macOS ignores TMPDIR unless it is part of a template.
work=$(mktemp -d "${TMPDIR:-/tmp}/tomori-macos-tools.XXXXXX")
work=$(CDPATH='' cd -- "$work" && pwd -P)
trap 'rm -rf -- "$work"' EXIT
trap 'exit 1' HUP INT TERM
case $work in
*[!A-Za-z0-9/._-]*)
  echo 'macos_toolchain.sh: TMPDIR must be a plain path; it is written into a script.' >&2
  exit 1
  ;;
esac
command -v script >/dev/null 2>&1 || {
  echo 'macos_toolchain.sh: script(1) is required to provide a terminal.' >&2
  exit 1
}

all=python,c,cpp,swift,rust,go,typescript
output=$work/output.txt
box=$work/box
brew=$box/opt/homebrew/bin
data=$box/home/.local/share/tomori-vim
provision=$box/installer/provision.sh
locale=C
case_name=start

fail() {
  printf 'macos_toolchain (%s): %s\n' "$case_name" "$1" >&2
  [ ! -f "$output" ] || sed 's/^/  | /' "$output" >&2
  [ ! -s "$box/calls.log" ] || sed 's/^/  call: /' "$box/calls.log" >&2
  exit 1
}

add_tool() {
  mkdir -p "${1%/*}"
  ln -s "$box/fake" "$1"
}

# Starts a case with Homebrew, but without Apple's developer tools. As on a real
# Mac, /usr/bin then still holds a clangd, a sourcekit-lsp and a git.
new_box() {
  case_name=$1
  rm -rf -- "$box"
  mkdir -p "$box/bin" "$box/usr/bin" "$box/installer" "$box/tmp" "$data"
  : >"$data/.tomori-managed"
  : >"$box/calls.log"
  : >"$box/installer/enable.lua"
  echo Darwin >"$box/kernel"
  echo arm64 >"$box/machine"
  id -u >"$box/uid"
  # Root is refused, so a test that runs as root pretends to be an ordinary user.
  [ "$(id -u)" != 0 ] || echo 501 >"$box/uid"
  # The agent setup clears its environment, so this copy contains the path.
  sed "s|^box=.*|box=$box|" "$root/tests/fakes/toolchain" >"$box/fake"
  cat >"$box/uname" <<EOF
#!/bin/sh
case \$* in -s) cat '$box/kernel' ;; -m) cat '$box/machine' ;; *) exit 97 ;; esac
EOF
  # Only the BSD syntax is accepted. Every path belongs to the user of the test.
  cat >"$box/stat" <<EOF
#!/bin/sh
case "\$1 \$2 \$3" in '-f %u --' | '-f %u -L') ;; *) echo "unexpected stat \$*" >>'$box/calls.log'; exit 1 ;; esac
cat '$box/owner'
EOF
  cp "$box/uid" "$box/owner"
  cat >"$box/xcode-select" <<EOF
#!/bin/sh
[ "\$*" = -p ] || { echo "unexpected xcode-select \$*" >>'$box/calls.log'; exit 97; }
[ -d '$box/developer' ] || exit 2
echo '$box/developer'
EOF
  chmod +x "$box/fake" "$box/uname" "$box/stat" "$box/xcode-select"
  ln -s "$box/uname" "$box/usr/bin/uname"
  ln -s "$box/stat" "$box/usr/bin/stat"
  ln -s "$box/xcode-select" "$box/usr/bin/xcode-select"
  for tool in cat dirname ln mkdir sed; do ln -s "$(command -v "$tool")" "$box/usr/bin/$tool"; done
  # Some shells also find files named env that cannot be run, such as ~/.local/bin/env.
  ln -s /usr/bin/env "$box/usr/bin/env"
  for tool in id git clangd sourcekit-lsp python3 sudo curl tar shasum mktemp; do
    add_tool "$box/usr/bin/$tool"
  done
  # These must stay unused even though a Linux code path would accept them.
  for tool in npm swiftly apt-get; do add_tool "$box/bin/$tool"; done
  add_tool "$box/bin/nvim"
  add_tool "$brew/brew"
  # Paths below the developer directory, such as $developer/usr/bin, stay relative to it.
  for script in provision.sh agent.sh; do
    sed -e "s|\([^A-Za-z]\)/usr/bin/|\1$box/usr/bin/|g" -e "s|/opt/homebrew/|$box/opt/homebrew/|g" \
      "$root/installer/$script" >"$box/installer/$script"
  done
}

developer_tools() {
  for tool in "$@"; do add_tool "$box/developer/$tool"; done
}

# Without a terminal: expect STATUS ARGUMENTS...
expect() {
  wanted=$1 actual=0
  shift
  env -i HOME="$box/home" PATH="$brew:$box/bin:$box/usr/bin" LC_ALL="$locale" TMPDIR="$box/tmp" DISPLAY=:0 \
    TOMORI_TEST_BOX="$box" RUSTUP_HOME="$box/rustup" /bin/sh "$provision" "$@" >"$output" 2>&1 </dev/null || actual=$?
  finish "$*"
}

finish() {
  [ "$actual" -eq "$wanted" ] || fail "status $actual instead of $wanted: $1"
  if grep -E '^(unexpected|clangd|sourcekit-lsp|python3|sudo|npm|swiftly|apt-get|curl) ' "$box/calls.log" >/dev/null; then
    fail 'a program outside the plan was called'
  fi
  [ ! -e "$data/toolchain" ] || fail 'the private Linux directory was created'
}

# Types each answer after its prompt appears and keeps the terminal's input open
# until the session ends: script ends the input as soon as its own input ends.
type_answers() {
  rest=$1, prompts=0 tries=0
  while [ ! -e "$box/ended" ] && [ "$tries" -lt 200 ]; do
    if [ -n "$rest" ] && [ "$(grep -o 'Type [a-z]* to ' "$output" | wc -l)" -gt "$prompts" ]; then
      printf '%s\n' "${rest%%,*}"
      rest=${rest#*,} prompts=$((prompts + 1))
    fi
    sleep 0.1
    tries=$((tries + 1))
  done
}

# In a terminal: with_terminal STATUS ANSWERS ARGUMENTS... The two versions of
# script take commands differently, so the command line is stored in a file.
with_terminal() {
  wanted=$1 answers=$2 actual=0
  shift 2
  cat >"$box/session" <<EOF
#!/bin/sh
[ -t 0 ] && [ -t 1 ] || exit 98
env -i HOME='$box/home' PATH='$brew:$box/bin:$box/usr/bin' LC_ALL=C TMPDIR='$box/tmp' TERM=xterm \\
  TOMORI_TEST_BOX='$box' RUSTUP_HOME='$box/rustup' /bin/sh '$provision' $*
status=\$?
: >'$box/ended'
exit \$status
EOF
  chmod +x "$box/session"
  rm -f "$box/ended"
  : >"$output"
  if script --version >/dev/null 2>&1 </dev/null; then
    type_answers "$answers" | script -qec "$box/session" /dev/null >"$output" 2>&1 || actual=$?
  else
    type_answers "$answers" | script -q /dev/null "$box/session" >"$output" 2>&1 || actual=$?
  fi
  finish "$*"
}

shows() { grep -Fq -- "$1" "$output" || fail "output lacks: $1"; }
lacks() { ! grep -Fq -- "$1" "$output" || fail "output has: $1"; }
calls() {
  wanted=$(for call; do printf '%s\n' "$call"; done)
  [ "$(cat "$box/calls.log")" = "$wanted" ] || fail "other calls than: $wanted"
}
enable_call="nvim --clean -i NONE -n -l $box/installer/enable.lua"

new_box refused-systems
for system in 'Darwin x86_64' 'Darwin ' 'FreeBSD arm64' ' arm64'; do
  echo "${system% *}" >"$box/kernel"
  echo "${system#* }" >"$box/machine"
  for mode in install dry-run; do
    expect 1 "$mode" "$all" on
    shows 'Nothing was installed.'
  done
done
echo Darwin >"$box/kernel"
echo x86_64 >"$box/machine"
expect 1 dry-run python off
shows Rosetta
locale=ko_KR.UTF-8
expect 1 dry-run python off
shows 'Apple Silicon에서'
locale=C
expect 2 install ruby off
calls

new_box ownership
echo 4242 >"$box/owner"
expect 1 install go off
shows 'belongs to another user'
echo 0 >"$box/owner"
echo 0 >"$box/uid"
expect 1 install go off
shows 'without root or sudo'
calls

new_box preview
expect 0 dry-run "$all" on
for tool in ty ruff rust-analyzer gopls typescript-language-server; do
  shows "$box/usr/bin/env HOMEBREW_NO_INSTALL_CLEANUP=1 $brew/brew install --formula $tool"
done
shows 'clangd: Run xcode-select --install'
shows 'sourcekit-lsp: Run xcode-select --install'
shows 'Git is missing.'
shows 'Dry run: nothing was changed.'
for text in secret-tool gdbus zenity toolchain venv Swiftly 'formula clangd'; do lacks "$text"; done
calls
developer_tools usr/bin/git
expect 0 dry-run none on
shows 'SHA-256 c5c84a74867eb44c4d045262ae6e93ab9d3927fca78442431ee8e2af619ccef9'
calls 'git --version'

# Without the standard Homebrew on PATH, the preview still works.
new_box no-homebrew
rm "$brew/brew"
for state in missing other; do
  [ "$state" = missing ] || add_tool "$box/bin/brew"
  expect 0 dry-run "$all" off
  shows 'gopls: Install Homebrew for Apple Silicon'
  lacks 'install --formula'
  # Nothing can be installed, so there is nothing to confirm.
  expect 1 install go off
  shows 'Still missing:'
  with_terminal 1 install,install install go off
  lacks 'Type install'
done
calls

new_box declined
expect 1 install go off
shows 'needs a terminal'
for answer in '' y INSTALL 'install '; do
  with_terminal 0 "$answer" install python,go off
  shows 'Nothing was installed.'
  lacks 'Type enable'
done
calls

new_box install
developer_tools Toolchains/XcodeDefault.xctoolchain/usr/bin/clangd usr/bin/sourcekit-lsp
with_terminal 0 install,enable install "$all" off
shows 'Installed: ty'
calls 'brew install --formula ty' 'brew install --formula rust-analyzer' 'brew install --formula gopls' \
  'brew install --formula typescript-language-server' 'brew install --formula ruff' "$enable_call"
# A second run installs nothing and leaves the servers alone unless asked again.
: >"$box/calls.log"
for answer in '' install y; do
  with_terminal 0 "$answer" install "$all" off
  shows 'already available'
  shows 'was not changed'
done
expect 0 install "$all" off
shows 'were not turned on'
calls

new_box partial
: >"$box/unavailable.gopls"
with_terminal 1 install,no install go,rust off
shows 'Installed: rust-analyzer'
shows 'gopls: Check the messages above'
calls 'brew install --formula rust-analyzer' 'brew install --formula gopls'

# Another terminal may install a tool while the prompt is open.
new_box changed-during-prompt
: >"$box/also.ruff"
with_terminal 0 install,no install python off
calls 'brew install --formula ty'

new_box apple-tools
with_terminal 1 install,install install c,swift off
lacks 'Type '
# A versioned clangd does not help: the editor starts the plain name first.
add_tool "$box/bin/clangd-19"
expect 1 install c off
developer_tools usr/bin/clangd
expect 0 install c off
expect 1 install swift off
calls

new_box rustup
add_tool "$box/bin/rustup"
add_tool "$box/bin/rust-analyzer"
with_terminal 0 install,no install rust off
calls 'rustup component add rust-analyzer'

new_box agent
cat >"$box/installer/agent.sh" <<'EOF'
echo "agent.sh $*" >>"$TOMORI_TEST_BOX/calls.log"
[ -t 0 ] || exit 98
printf 'Type install to continue: '
IFS= read -r answer </dev/tty
[ "$answer" = install ] || exit 0
mkdir -p "$HOME/.local/bin"
ln -s "$TOMORI_TEST_BOX/fake" "$HOME/.local/bin/choco-pi"
EOF
# Agreeing to the packages does not cover the agent, or the other way around.
with_terminal 0 install,no,no install go on
shows 'choco-pi was not installed.'
calls 'brew install --formula gopls' 'agent.sh '
rm "$brew/gopls"
: >"$box/calls.log"
with_terminal 0 no install go on
shows 'Nothing was installed.'
calls
with_terminal 0 install install none on
shows 'Installed: choco-pi'
calls 'agent.sh '

echo 'macos_toolchain: ok'
