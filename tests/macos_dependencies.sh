#!/bin/sh
# Tests the setup of base packages with Homebrew on macOS. The system is simulated,
# so the tests run on Linux and macOS without Neovim or Homebrew. PATH holds only
# fakes and two harmless tools, and the system and Homebrew paths of the copied
# installer lead to fakes. A pseudoterminal is provided by script(1).
set -eu

root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
# mktemp on macOS ignores TMPDIR unless it is part of a template.
work=$(mktemp -d "${TMPDIR:-/tmp}/tomori-macos.XXXXXX")
work=$(CDPATH='' cd -- "$work" && pwd -P)
trap 'rm -rf -- "$work"' EXIT
trap 'exit 1' HUP INT TERM
case $work in
*[!A-Za-z0-9/._-]*)
  echo 'macos_dependencies.sh: TMPDIR must be a plain path; it is written into a script.' >&2
  exit 1
  ;;
esac
command -v script >/dev/null 2>&1 || {
  echo 'macos_dependencies.sh: script(1) is required to provide a terminal.' >&2
  exit 1
}

output=$work/output.txt
box=$work/box
installer="$box/source tree/install.sh"
dependencies="$box/source tree/installer/dependencies.sh"
provision="$box/source tree/installer/provision.sh"
locale=C
passed=0
: >"$output"

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  sed 's/^/  | /' "$output" >&2
  [ ! -s "$box/calls.log" ] || sed 's/^/  call: /' "$box/calls.log" >&2
  exit 1
}

pass() {
  passed=$((passed + 1))
  printf 'ok %d - %s\n' "$passed" "$1"
}

# Sets the numeric user ID that id reports.
user() {
  rm "$box/system/id"
  printf '#!/bin/sh\necho %s\n' "$1" >"$box/system/id"
  chmod +x "$box/system/id"
}

# Arguments: the output of uname -s, or "missing" or "failing"; and the first line
# of nvim --version, or "missing". Git and ripgrep are missing. Homebrew exists and
# is first on PATH. On macOS, the setup of language tools only logs its arguments.
sandbox() {
  rm -rf -- "$box"
  mkdir -p "$box/bin" "$box/home" "$box/system" "$box/source tree/installer"
  mkdir -p "$box/homebrew/bin"
  path=$box/homebrew/bin:$box/bin
  echo arm64 >"$box/machine"
  echo 0 >"$box/brew.status"
  echo 'NVIM v0.12.1' >"$box/packaged.version"
  : >"$box/calls.log"
  # An expected query is answered silently; every other call is logged and fails.
  cat >"$box/fake" <<EOF
#!/bin/sh
case "\${0##*/} \$*" in
'uname -s')
  [ ! -e '$box/uname.fails' ] || exit 1
  cat '$box/kernel'
  exit
  ;;
'uname -m') cat '$box/machine'; exit ;;
'nvim --clean --noplugin -n -i NONE -l '*'/installer/toolchain.lua selection') echo 'python,go off'; exit ;;
'nvim --version') cat '$box/nvim.version'; exit ;;
'nvim '*'/installer/manager.lua validate') echo validate >>'$box/calls.log'; exit ;;
'nvim '*'/installer/manager.lua status') echo status >>'$box/calls.log'; exit ;;
'nvim '*'/installer/tui.lua') echo screens >>'$box/calls.log'; exit "\$(cat '$box/screens.status')" ;;
'nvim '*'/installer/manager.lua install '*)
  arguments=\$*
  echo "\${arguments#*manager.lua }" >>'$box/calls.log'
  exit
  ;;
'xcode-select -p') [ ! -e '$box/no developer tools' ]; exit ;;
'brew install '*)
  [ "\$0" = '$box/homebrew/bin/brew' ] || echo 'brew: wrong location' >>'$box/calls.log'
  [ "\$PATH" = '$box/homebrew/bin:/usr/sbin:/usr/bin:/sbin:/bin' ] || echo 'brew: unsafe PATH' >>'$box/calls.log'
  [ -t 0 ] || echo 'brew: no terminal' >>'$box/calls.log'
  echo "brew \$*" >>'$box/calls.log'
  shift
  for package; do
    case \$package in
    neovim) tool=nvim; cp '$box/packaged.version' '$box/nvim.version' ;;
    ripgrep) tool=rg ;;
    *) tool=\$package ;;
    esac
    [ -e '$box/no install' ] || ln -sf '$box/fake' "$box/homebrew/bin/\$tool"
  done
  exit "\$(cat '$box/brew.status')"
  ;;
esac
echo "unexpected \${0##*/} \$*" >>'$box/calls.log'
exit 97
EOF
  chmod +x "$box/fake"
  ln -s "$box/fake" "$box/homebrew/bin/brew"
  for name in cat dirname; do ln -s "$(command -v "$name")" "$box/bin/$name"; done
  for name in id sudo apt-get dnf pacman stat python3; do ln -s "$box/fake" "$box/system/$name"; done
  for name in brew curl wget npm node python3 pip rustup swiftly sudo stat id sed readlink mkdir ln; do
    ln -s "$box/fake" "$box/bin/$name"
  done
  # With these, a Linux code path would go as far as it can.
  echo ID=debian >"$box/system/os-release"
  echo 10 >"$box/screens.status"
  printf '%s\n' "$1" >"$box/kernel"
  case $1 in
  missing) ;;
  failing)
    : >"$box/uname.fails"
    ln -s "$box/fake" "$box/bin/uname"
    ;;
  *) ln -s "$box/fake" "$box/bin/uname" ;;
  esac
  printf '%s\n' "$2" >"$box/nvim.version"
  [ "$2" = missing ] || ln -s "$box/fake" "$box/bin/nvim"

  cp "$root/install.sh" "$installer"
  for name in dependencies.sh provision.sh agent.sh; do
    sed -e "s|/usr/bin/|$box/system/|g" -e "s|/etc/os-release|$box/system/os-release|g" \
      -e "s|/opt/homebrew|$box/homebrew|g" \
      "$root/installer/$name" >"$box/source tree/installer/$name"
  done
  [ "$1" = Darwin ] || return 0
  cat >"$provision" <<EOF
echo "provision \$*" >>'$box/calls.log'
EOF
  user 501
}

# Arguments: the wanted status and the command, which has no terminal. HOME must
# stay empty in every case.
expect() {
  wanted=$1
  shift
  actual=0
  env -i PATH="$path" HOME="$box/home" LC_ALL="$locale" TERM="${terminal_type:-xterm-256color}" \
    "$@" >"$output" 2>&1 </dev/null || actual=$?
  finish "$*"
}

finish() {
  [ "$actual" -eq "$wanted" ] || fail "exit $actual instead of $wanted: $1"
  [ -z "$(ls -A "$box/home")" ] || fail "something was written to HOME: $1"
}

# Types $answer once a prompt appears, and keeps the input open until the command
# ends, because script passes on the end of its input as well.
respond() {
  for step in prompt end; do
    tries=0
    until [ -e "$box/ended" ] || [ "$tries" -ge 200 ]; do
      [ "$step" = end ] || ! grep -qF 'Type install to continue: ' "$output" || break
      sleep 0.1
      tries=$((tries + 1))
    done
    [ "$step" = end ] || [ -e "$box/ended" ] || printf '%s\n' "$answer"
  done
}

# The same in a terminal. The command line is stored in a file because the two
# versions of script take commands differently.
answer=
terminal() {
  wanted=$1
  shift
  cat >"$box/session" <<EOF
#!/bin/sh
[ -t 0 ] && [ -t 1 ] || exit 98
status=0
env -i PATH='$path' HOME='$box/home' LC_ALL='$locale' \\
  TERM='${terminal_type:-xterm-256color}' '$installer' $* || status=\$?
: >'$box/ended'
exit "\$status"
EOF
  chmod +x "$box/session"
  actual=0
  rm -f "$box/ended"
  : >"$output"
  if script --version >/dev/null 2>&1 </dev/null; then
    respond | script -qec "$box/session" /dev/null >"$output" 2>&1 || actual=$?
  else
    respond | script -q /dev/null "$box/session" >"$output" 2>&1 || actual=$?
  fi
  finish "$*"
}

shows() { grep -qF -- "$1" "$output" || fail "missing output: $1"; }
lacks() { ! grep -qF -- "$1" "$output" || fail "unwanted output: $1"; }

# Compares all logged calls with the arguments, one per line.
calls() {
  wanted=$(for call; do printf '%s\n' "$call"; done)
  [ "$(cat "$box/calls.log")" = "$wanted" ] || fail "unexpected calls instead of: $wanted"
}

current='NVIM v0.12.0'
needs='tomori.vim needs Neovim 0.12 or later. Nothing was installed.'

# Arguments: names of programs that are already available on PATH.
has() {
  for name; do ln -s "$box/fake" "$box/bin/$name"; done
}

for machine in x86_64 ''; do
  for version in "$current" missing; do
    sandbox Darwin "$version"
    echo "$machine" >"$box/machine"
    for options in '' --check --dry-run --non-interactive '--install-deps --dry-run'; do
      # shellcheck disable=SC2086 # No option must not become an empty argument.
      expect 1 "$installer" $options
      shows 'requires Apple silicon and a native arm64 terminal. Nothing was installed.'
    done
    answer=install
    for options in '' --tui --install-deps; do
      terminal 1 "$options"
      shows 'requires Apple silicon'
      lacks 'Type install'
    done
    calls
  done
done
locale=ko_KR.UTF-8
expect 1 "$installer" --install-deps --dry-run
shows 'Apple Silicon과 네이티브 arm64 터미널이 필요합니다.'
locale=C
expect 0 "$installer" --help
pass 'Intel Macs and Rosetta are refused before anything else'

sandbox Darwin missing
expect 0 "$installer" --install-deps --dry-run
shows "  $box/homebrew/bin/brew install neovim git ripgrep"
shows 'Preview only; nothing was installed.'
lacks 'was not found'
lacks sudo
locale=ko_KR.UTF-8
expect 0 "$installer" --install-deps --dry-run
shows 'tomori.vim Homebrew 패키지'
shows '미리보기이므로 아무것도 설치하지 않았습니다.'
locale=C
expect 0 NVIM_BIN=/opt/nvim "$installer" --install-deps --dry-run
shows 'NVIM_BIN is set'
path=$box/bin
expect 0 "$installer" --install-deps --dry-run
shows "$box/homebrew/bin is not on PATH"
shows "export PATH=\"$box/homebrew/bin:\$PATH\""
rm "$box/homebrew/bin/brew"
expect 0 "$installer" --install-deps --dry-run
shows "$box/homebrew/bin/brew was not found."
shows 'install Homebrew yourself: https://brew.sh'
shows 'Neovim: install 0.12 or later'
shows 'Git and ripgrep: install both'
has git rg
expect 0 NVIM_BIN=/opt/nvim "$installer" --install-deps --dry-run
calls
sandbox Darwin "$current"
expect 0 "$installer" --install-deps --dry-run --languages rust
shows "  $box/homebrew/bin/brew install git ripgrep"
calls 'provision dry-run rust off'
pass 'a preview succeeds without Homebrew and never runs it'

sandbox Darwin missing
expect 2 "$installer" --install-deps
shows 'needs a terminal'
expect 2 "$installer" --install-deps --languages ruby
expect 2 "$installer" --install-deps --profile minimal
for answer in '' y Install 'install git'; do
  terminal 0 --install-deps
  shows 'Type install to continue'
  shows 'Cancelled; no packages were installed.'
done
answer=install
path=$box/bin
terminal 1 --install-deps
shows "$box/homebrew/bin is not on PATH, so installed programs would not be found. Nothing was installed."
lacks 'Type install'
# A Homebrew elsewhere on PATH is not a substitute.
path=$box/homebrew/bin:$box/bin
rm "$box/homebrew/bin/brew"
for options in '' --install-deps; do
  terminal 1 "$options"
  shows "$box/homebrew/bin/brew was not found. Nothing was installed."
  shows 'https://brew.sh'
  lacks 'Type install'
done
calls
pass 'Homebrew needs a confirmation, its standard location and PATH'

for version in missing 'NVIM v0.11.9'; do
  sandbox Darwin "$version"
  user 0
  answer=install
  for options in '' --install-deps; do
    terminal 1 "$options"
    shows 'Homebrew must not run as root.'
    lacks 'Type install'
  done
  expect 0 "$installer" --install-deps --dry-run
  shows 'Preview only; nothing was installed.'
  lacks sudo
  calls
done
pass 'Homebrew never runs as root'

sandbox Darwin missing
answer=install
terminal 0 --install-deps
calls 'brew install neovim git ripgrep' 'provision install python,go off'
# Nothing is left to do, so there is no prompt and no further call of Homebrew.
terminal 0 --install-deps
lacks 'Type install'
calls 'brew install neovim git ripgrep' 'provision install python,go off' \
  'provision install python,go off'
sandbox Darwin "$current"
has rg
terminal 0 --install-deps --languages none
calls 'brew install git' 'provision install none off'
sandbox Darwin "$current"
has git rg
rm "$box/homebrew/bin/brew"
path=$box/bin
terminal 0 --install-deps
lacks 'Type install'
calls 'provision install python,go off'
pass 'only missing packages are installed, and Homebrew is optional without them'

# The git in macOS exists even when it cannot run.
sandbox Darwin "$current"
has rg
for name in git xcode-select; do ln -s "$box/fake" "$box/system/$name"; done
path=$box/homebrew/bin:$box/system:$box/bin
expect 0 "$installer" --install-deps --dry-run
lacks 'brew install'
: >"$box/no developer tools"
expect 0 "$installer" --install-deps --dry-run
shows 'needs the Xcode Command Line Tools'
shows 'brew install git'
terminal 0 --install-deps
calls 'provision dry-run python,go off' 'provision dry-run python,go off' \
  'brew install git' 'provision install python,go off'
pass 'the placeholder for Git in macOS counts as missing'

for problem in brew.status packaged.version 'no install' shadowed; do
  sandbox Darwin missing
  case $problem in
  brew.status) echo 3 >"$box/$problem" ;;
  packaged.version) echo 'NVIM v0.11.9' >"$box/$problem" ;;
  shadowed)
    # An older Neovim comes before the one from Homebrew.
    mkdir "$box/old"
    printf '#!/bin/sh\necho NVIM v0.10.4\n' >"$box/old/nvim"
    chmod +x "$box/old/nvim"
    path=$box/old:$path
    ;;
  *) : >"$box/$problem" ;;
  esac
  terminal 1 --install-deps
  case $problem in
  brew.status) shows 'failed with status 3' ;;
  *) shows 'a requirement is still not met' ;;
  esac
  case $problem in
  packaged.version) shows "too old: 0.11.9 at $box/homebrew/bin/nvim" ;;
  shadowed) shows "too old: 0.10.4 at $box/old/nvim" ;;
  esac
  calls 'brew install neovim git ripgrep'
done
pass 'a failed or insufficient installation is reported'

for version in missing 'NVIM v0.11.9' 'NVIM vX.Y'; do
  sandbox Darwin "$version"
  answer=install
  for options in --tui --check --dry-run --non-interactive; do
    terminal 1 "$options"
    shows "$needs"
    shows './install.sh --install-deps'
    lacks 'Type install'
    [ "$options" != --tui ] || continue
    expect 1 "$installer" "$options"
    shows "$needs"
  done
  expect 1 "$installer"
  shows "$needs"
  terminal_type=dumb
  terminal 1
  shows "$needs"
  lacks 'Type install'
  terminal_type=
  locale=ko_KR.UTF-8
  expect 1 "$installer" --check
  shows 'Neovim 0.12 이상이 필요합니다. 아무것도 설치하지 않았습니다.'
  locale=C
  answer=no
  terminal 1
  shows 'Type install to continue'
  calls
  answer=install
  terminal 0
  # Git and ripgrep are missing as well, but are not required for setup.
  calls 'brew install neovim' validate screens status
done
sandbox Darwin 'NVIM v0.11.9'
expect 1 "$installer" --check
shows 'too old: 0.11.9'
pass 'only a plain start offers Neovim'

answer=install
for version in "$current" 'NVIM v0.12.0-dev-1+gabc' 'NVIM v1.0.0'; do
  sandbox Darwin "$version"
  terminal 0
  calls validate screens status
done
sandbox Darwin "$current"
for mode in check dry-run; do expect 0 "$installer" "--$mode"; done
calls "install check $box/source tree" "install dry-run $box/source tree"
for options in '' --tui; do
  sandbox Darwin "$current"
  echo 42 >"$box/screens.status"
  answer=no
  terminal 0 "$options"
  shows 'Cancelled; no packages were installed.'
  calls validate screens status
  answer=install
  terminal 0 "$options"
  calls validate screens status validate screens status \
    'brew install git ripgrep' 'provision install python,go off'
done
answer=
pass 'the setup screens can request the tools'

for system in FreeBSD '' failing missing; do
  sandbox "$system" "$current"
  has git rg choco-pi
  for mode in install dry-run; do
    expect 1 /bin/sh "$dependencies" "$mode" python
    for selection in 'python off' 'none on' 'none off' 'python,c,cpp,swift,rust,go,typescript on'; do
      # shellcheck disable=SC2086 # The languages and the agent choice are two arguments.
      expect 1 /bin/sh "$provision" "$mode" $selection
      shows 'Nothing was installed.'
      lacks 'another user'
    done
  done
  # A working Neovim needs no installation, whatever the system is.
  expect 0 /bin/sh "$dependencies" nvim
  expect 2 /bin/sh "$provision" install ruby off
  calls
done
pass 'internal scripts refuse an unsupported system'

# The simulation can reach the Linux steps, so the refusals above are meaningful.
sandbox Linux missing
user 1000
expect 0 "$installer" --install-deps --dry-run
shows "$box/system/sudo -- $box/system/apt-get install neovim git ripgrep"
expect 2 "$installer" --install-deps
shows 'needs a terminal'
expect 1 "$installer" --check
shows 'Run ./install.sh --install-deps'
calls
pass 'Linux still previews its package command'

# The contents of os-release must not lead to Homebrew, which exists here.
for id in macos Darwin; do
  for uid in 0 1000; do
    sandbox Linux missing
    user "$uid"
    echo "ID=$id" >"$box/system/os-release"
    expect 1 "$installer" --install-deps --dry-run
    lacks brew
    answer=install
    for options in '' --install-deps; do
      terminal 1 "$options"
      shows 'Packages can be installed only on'
      lacks 'Type install'
      lacks brew
    done
    calls
  done
done
pass 'Linux never uses Homebrew'

printf '%d tests passed\n' "$passed"
