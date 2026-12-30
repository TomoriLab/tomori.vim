#!/bin/sh
# Sets up the language servers and tools chosen for tomori.vim:
#   sh provision.sh install|dry-run LANGUAGES|none on|off
# Only missing tools are installed, and only after the user types "install".
# On Linux, Python and Node.js tools go to a private directory in tomori.vim's data
# directory, and sudo is used only for the distribution's package manager.
# On Apple Silicon Macs, an existing Homebrew installs the tools without sudo, and
# clangd and sourcekit-lsp come from Apple's command line tools. Homebrew itself is
# never installed. Any other system is refused before it is inspected.
# Exit status: 0 complete, declined or dry run; 1 failed or incomplete; 2 usage.
set -eu
umask 022

case ${LC_ALL:-${LC_MESSAGES:-${LANG:-}}} in
ko*) korean=1 ;;
*) korean=0 ;;
esac

# say ENGLISH KOREAN
say() {
  if [ "$korean" = 1 ]; then printf '%s\n' "$2"; else printf '%s\n' "$1"; fi
}

die() {
  say "provision: $1" "provision: $2" >&2
  exit 1
}

usage() {
  echo 'usage: provision.sh install|dry-run LANGUAGES|none on|off' >&2
  exit 2
}

[ "$#" -eq 3 ] || usage
mode=$1 languages=$2 agent=$3
case $mode in install | dry-run) ;; *) usage ;; esac
case $agent in on | off) ;; *) usage ;; esac
if [ "$languages" != none ]; then
  rest=$languages,
  while [ -n "$rest" ]; do
    case ${rest%%,*} in
    python | c | cpp | swift | rust | go | typescript) ;;
    *) usage ;;
    esac
    rest=${rest#*,}
  done
fi

system=$(uname -s 2>/dev/null) || system=
case $system in
Linux) ;;
Darwin)
  # A shell translated by Rosetta reports x86_64, and its children would be too.
  machine=$(uname -m 2>/dev/null) || machine=
  [ "$machine" = arm64 ] ||
    die 'on macOS, tool setup works only on Apple Silicon and in a terminal that does not use Rosetta. Nothing was installed.' \
      'macOS에서는 Apple Silicon에서 Rosetta를 사용하지 않는 터미널로만 도구를 설정할 수 있습니다. 아무것도 설치하지 않았습니다.'
  ;;
*)
  die 'tool setup works only on Linux and Apple Silicon macOS, and this system was not identified as either. Nothing was installed.' \
    'Linux와 Apple Silicon macOS에서만 도구를 설정할 수 있으며 현재 시스템은 둘 중 어느 것으로도 확인되지 않았습니다. 아무것도 설치하지 않았습니다.'
  ;;
esac

wants() {
  case ,$languages, in *",$1,"*) return 0 ;; esac
  return 1
}

servers=
tools=
if wants python; then servers="$servers ty" tools="$tools ruff"; fi
if wants c || wants cpp; then servers="$servers clangd"; fi
if wants swift; then servers="$servers sourcekit-lsp"; fi
if wants rust; then servers="$servers rust-analyzer"; fi
if wants go; then servers="$servers gopls"; fi
if wants typescript; then servers="$servers typescript-language-server"; fi
if [ "$agent" = on ]; then
  if [ "$system" = Linux ]; then
    tools="$tools gdbus secret-tool"
    # The key dialog is useful only in a graphical session.
    [ -z "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ] || tools="$tools zenity"
  fi
  tools="$tools choco-pi"
fi
tools=$servers$tools
if [ -z "$tools" ]; then
  say 'No language or agent tools are selected.' '선택한 언어 도구나 에이전트 도구가 없습니다.'
  exit 0
fi

# valid_directory PATH: absolute and safe to print and to add to PATH.
valid_directory() {
  case $1 in
  *[[:cntrl:]]* | *:* | */../* | */..) return 1 ;;
  /*) return 0 ;;
  esac
  return 1
}

# owner_of [-L] -- PATH. GNU and BSD stat name the same format differently.
owner_of() {
  case $system in
  Darwin) /usr/bin/stat -f %u "$@" ;;
  *) /usr/bin/stat -c %u "$@" ;;
  esac
}

HOME=${HOME:-}
if ! valid_directory "$HOME" || [ ! -d "$HOME" ]; then
  die 'HOME must be an existing absolute directory' 'HOME은 존재하는 절대 경로 디렉터리여야 합니다'
fi
data=${XDG_DATA_HOME:-$HOME/.local/share}
valid_directory "$data" ||
  die 'XDG_DATA_HOME must be an absolute path without colons' 'XDG_DATA_HOME은 콜론이 없는 절대 경로여야 합니다'
uid=$(/usr/bin/id -u)
[ "$system" != Darwin ] || [ "$uid" != 0 ] ||
  die 'run this without root or sudo; Homebrew works only for ordinary users. Nothing was installed.' \
    'root나 sudo 없이 실행하십시오. Homebrew는 일반 사용자만 사용할 수 있습니다. 아무것도 설치하지 않았습니다.'
[ "$(owner_of -L -- "$HOME")" = "$uid" ] ||
  die 'HOME belongs to another user; run this as its owner, without sudo' \
    'HOME이 다른 사용자의 소유입니다. sudo 없이 소유자로 실행하십시오'

dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
app=${data%/}/tomori-vim
toolchain=$app/toolchain
marker=$toolchain/.tomori-toolchain
swiftly_home=${SWIFTLY_HOME_DIR:-$HOME/.local/share/swiftly}
swiftly_bin=${SWIFTLY_BIN_DIR:-$swiftly_home/bin}

# macOS always has a clangd and a sourcekit-lsp in /usr/bin. Without Apple's
# developer tools they only open an installation dialog, so they are never run here.
apple_tool() {
  developer=$(/usr/bin/xcode-select -p 2>/dev/null) || return 1
  [ -x "$developer/usr/bin/$1" ] ||
    [ -x "$developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/$1" ]
}

# Sets $found to the absolute path of a program on PATH.
find_program() {
  found=$(command -v "$1" 2>/dev/null) || return 1
  case $found in /*) [ -f "$found" ] && [ -x "$found" ] || return 1 ;; *) return 1 ;; esac
  case $system:$found in
  Darwin:/usr/bin/clangd | Darwin:/usr/bin/sourcekit-lsp) apple_tool "$1" ;;
  esac
}

# The editor also accepts versioned names such as clangd-19.
clangd_ready() {
  find_program clangd && return 0
  # The editor prefers the plain name, even if it only opens the dialog.
  [ "$system:$found" != Darwin:/usr/bin/clangd ] || return 1
  path_rest=${PATH:-}:
  while [ -n "$path_rest" ]; do
    for candidate in "${path_rest%%:*}"/clangd-*; do
      case ${candidate##*-} in '' | *[!0-9]*) continue ;; esac
      [ ! -f "$candidate" ] || [ ! -x "$candidate" ] || return 0
    done
    path_rest=${path_rest#*:}
  done
  return 1
}

# rustup puts a rust-analyzer proxy on PATH even when the component is missing.
rust_ready() {
  find_program rust-analyzer || return 1
  [ -x "${found%/*}/rustup" ] || return 0
  rustup_home=${RUSTUP_HOME:-$HOME/.rustup}
  default=$(sed -n 's/^default_toolchain *= *"\([A-Za-z0-9._-]*\)".*/\1/p' "$rustup_home/settings.toml" 2>/dev/null) || default=
  # Without a readable default, any toolchain that has the component counts.
  for candidate in "$rustup_home/toolchains/$default"*/bin/rust-analyzer; do
    [ ! -x "$candidate" ] || return 0
  done
  return 1
}

# Matches the places where the editor looks for Swiftly toolchains.
swift_ready() {
  find_program sourcekit-lsp && return 0
  [ "$system:$found" != Darwin:/usr/bin/sourcekit-lsp ] || return 1
  [ ! -x "$swiftly_bin/sourcekit-lsp" ] || return 0
  version=$(sed -n 's/.*"inUse" *: *"\([A-Za-z0-9][A-Za-z0-9._-]*\)".*/\1/p' "$swiftly_home/config.json" 2>/dev/null) || version=
  [ -n "$version" ] && [ -x "$swiftly_home/toolchains/$version/usr/bin/sourcekit-lsp" ]
}

owned_directory() {
  [ ! -L "$1" ] && [ -d "$1" ] && [ "$(owner_of -- "$1")" = "$uid" ]
}

valid_marker() {
  # Check the byte count too: read alone would accept extra lines or NUL bytes.
  [ ! -L "$marker" ] && [ -f "$marker" ] &&
    [ "$(/usr/bin/stat -c '%u:%s' -- "$marker")" = "$uid:23" ] &&
    IFS= read -r signature <"$marker" && [ "$signature" = 'tomori.vim toolchain 1' ]
}

private_ready() {
  # The private directory is set up only on Linux.
  [ "$system" = Linux ] || return 1
  # Only fixed tool names reach here. npm links individual executables, not directories.
  case $1 in
  ty | ruff) parent=$toolchain/venv bin=$toolchain/venv/bin ;;
  typescript-language-server | tsserver) parent=$toolchain/node_modules bin=$toolchain/node_modules/.bin ;;
  *) return 1 ;;
  esac
  [ ! -L "$app" ] && owned_directory "$toolchain" && valid_marker &&
    owned_directory "$parent" && owned_directory "$bin" &&
    [ -f "$bin/$1" ] && [ -x "$bin/$1" ]
}

ready() {
  case $1 in
  ty | ruff) find_program "$1" || private_ready "$1" ;;
  clangd) clangd_ready ;;
  sourcekit-lsp) swift_ready ;;
  rust-analyzer) rust_ready ;;
  typescript-language-server)
    # The private server needs the private compiler; other copies bring their own.
    find_program "$1" || { private_ready "$1" && private_ready tsserver; }
    ;;
  # The editor uses the keyring programs only from /usr/bin.
  gdbus) [ -x /usr/bin/gdbus ] ;;
  secret-tool) [ -x /usr/bin/secret-tool ] ;;
  zenity) [ -x /usr/bin/zenity ] || [ -x /usr/bin/kdialog ] ;;
  choco-pi) find_program choco-pi || [ -x "$HOME/.local/bin/choco-pi" ] ;;
  *) find_program "$1" ;;
  esac
}

# Debian and Ubuntu package ensurepip, which venv needs, separately from Python.
python_ready() {
  [ -x /usr/bin/python3 ] || return 1
  python=$(readlink -f /usr/bin/python3)
  for candidate in /usr/lib/"${python##*/}"/ensurepip/__init__.py /usr/lib64/"${python##*/}"/ensurepip/__init__.py; do
    [ ! -f "$candidate" ] || return 0
  done
  return 1
}

# os-release is data: it is read line by line and never sourced.
read_manager() {
  manager=
  if [ "$system" = Darwin ]; then
    # Only the standard Homebrew for Apple Silicon is used. It must be the one on
    # PATH, because the editor finds the installed tools next to it.
    if find_program brew && [ "$found" = /opt/homebrew/bin/brew ]; then manager=brew; fi
    return 0
  fi
  id=
  [ -r /etc/os-release ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    case $line in ID=*) id=${line#ID=} ;; esac
  done </etc/os-release
  id=${id#[\"\']}
  id=${id%[\"\']}
  case $id in
  debian | ubuntu) [ ! -x /usr/bin/apt-get ] || manager=apt ;;
  fedora) [ ! -x /usr/bin/dnf ] || manager=dnf ;;
  arch) [ ! -x /usr/bin/pacman ] || manager=pacman ;;
  esac
  [ "$uid" = 0 ] || [ -x /usr/bin/sudo ] || manager=
}

# Prints the distribution package that provides a program.
package_for() {
  case $manager:$1 in
  brew:*) echo "$1" ;;
  apt:python) echo python3-venv ;;
  dnf:python) echo python3 ;;
  pacman:python) echo python ;;
  *:npm | *:zenity) echo "$1" ;;
  apt:clangd) echo clangd ;;
  dnf:clangd) echo clang-tools-extra ;;
  pacman:clangd) echo clang ;;
  *:rust-analyzer) echo rust-analyzer ;;
  # dnf resolves the path to whichever package provides it.
  dnf:gopls) echo /usr/bin/gopls ;;
  *:gopls) echo gopls ;;
  apt:secret-tool) echo libsecret-tools ;;
  *:secret-tool) echo libsecret ;;
  apt:gdbus) echo libglib2.0-bin ;;
  *:gdbus) echo glib2 ;;
  esac
}

# Explains why the private directory cannot be used, or prints nothing.
toolchain_problem() {
  if [ -L "$app" ] || [ ! -d "$app" ] || [ ! -f "$app/.tomori-managed" ]; then
    # The installer refuses a data directory that it did not create.
    say 'Install tomori.vim first, then run ./install.sh --install-deps again.' \
      'tomori.vim을 먼저 설치한 뒤 ./install.sh --install-deps를 다시 실행하십시오.'
    return
  fi
  for candidate in "$toolchain" "$toolchain/venv" "$toolchain/venv/bin" \
    "$toolchain/node_modules" "$toolchain/node_modules/.bin"; do
    if [ -L "$candidate" ] || { [ -e "$candidate" ] && ! owned_directory "$candidate"; }; then
      say "Move this unexpected path away: $candidate" "예상하지 못한 경로를 옮기십시오: $candidate"
      return
    fi
  done
  if [ -d "$toolchain" ] && ! valid_marker; then
    say "Move this directory away; tomori.vim did not create it: $toolchain" \
      "tomori.vim이 만들지 않은 디렉터리를 옮기십시오: $toolchain"
  fi
}

# Prints the next step for a tool that is not installed automatically or failed.
hint() {
  if [ "$system" = Darwin ]; then
    case $1 in
    clangd | sourcekit-lsp)
      say "Run xcode-select --install to install Apple's command line tools, check that /usr/bin is on PATH, then try again." \
        'xcode-select --install로 Apple 명령줄 도구를 설치하고 PATH에 /usr/bin이 있는지 확인한 뒤 다시 시도하십시오.'
      return
      ;;
    choco-pi) ;;
    *)
      if [ "$manager" != brew ]; then
        say 'Install Homebrew for Apple Silicon (https://brew.sh) and put /opt/homebrew/bin first on PATH, then try again, or install the tool yourself.' \
          'Apple Silicon용 Homebrew(https://brew.sh)를 설치하고 PATH 맨 앞에 /opt/homebrew/bin을 추가한 뒤 다시 시도하거나, 도구를 직접 설치하십시오.'
      else
        say 'Check the messages above, then try again, or install the tool yourself and put it on PATH.' \
          '위의 메시지를 확인한 뒤 다시 시도하거나, 도구를 직접 설치하고 PATH에 추가하십시오.'
      fi
      return
      ;;
    esac
  fi
  case $1 in
  ty | ruff | typescript-language-server)
    problem=$(toolchain_problem)
    if [ -n "$problem" ]; then
      printf '%s\n' "$problem"
    elif [ "$1" = typescript-language-server ]; then
      say 'Install a current Node.js release with npm, then try again.' '최신 Node.js와 npm을 설치한 뒤 다시 시도하십시오.'
    else
      say 'Install Python 3 with venv in /usr/bin, then try again.' '/usr/bin에 venv를 포함한 Python 3을 설치한 뒤 다시 시도하십시오.'
    fi
    ;;
  sourcekit-lsp)
    say 'Install Swift with Swiftly (https://www.swift.org/install/linux/), then try again.' \
      'Swiftly로 Swift를 설치한 뒤 다시 시도하십시오(https://www.swift.org/install/linux/).'
    ;;
  choco-pi)
    if find_program node; then
      say 'Install the standalone choco-pi and put it on PATH.' '독립 실행형 choco-pi를 설치하고 PATH에 추가하십시오.'
    else
      say 'Install Node.js and the standalone choco-pi, and put both on PATH.' \
        'Node.js와 독립 실행형 choco-pi를 설치하고 PATH에 추가하십시오.'
    fi
    ;;
  *)
    say 'Update the package lists or the system, then try again, or install it from another trusted source.' \
      '패키지 목록이나 시스템을 업데이트한 뒤 다시 시도하거나, 신뢰할 수 있는 다른 곳에서 설치하십시오.'
    ;;
  esac
}

print_missing() {
  for tool in $missing; do
    if [ "$tool" != "$declined" ] && ! ready "$tool"; then printf '  %s: %s\n' "$tool" "$(hint "$tool")"; fi
  done
}

add_package() {
  package=$(package_for "$1")
  case " $packages " in *" $package "*) ;; *) packages="$packages $package" ;; esac
}

# Turns the missing tools into packages, private tools and manual steps.
make_plan() {
  packages='' pip_tools='' manual=''
  npm=0 rustup=0 swiftly=0 agent_setup=0
  for tool in $missing; do
    if [ "$system" = Darwin ]; then
      case $tool in
      # Homebrew's clangd belongs to llvm and is not linked into PATH.
      clangd | sourcekit-lsp)
        manual="$manual $tool"
        continue
        ;;
      ty | ruff | typescript-language-server)
        if [ -n "$manager" ]; then add_package "$tool"; else manual="$manual $tool"; fi
        continue
        ;;
      esac
    fi
    case $tool in
    ty | ruff)
      if [ -z "$private_problem" ] && { python_ready || [ -n "$manager" ]; }; then
        python_ready || add_package python
        pip_tools="$pip_tools $tool"
        continue
      fi
      ;;
    typescript-language-server)
      if [ -z "$private_problem" ] && { find_program npm || [ -n "$manager" ]; }; then
        find_program npm || add_package npm
        npm=1
        continue
      fi
      ;;
    sourcekit-lsp)
      # PATH is not searched: OpenStack's client is also called swiftly.
      if [ -x "$swiftly_bin/swiftly" ] && [ -f "$swiftly_home/config.json" ]; then
        swiftly=1
        continue
      fi
      ;;
    choco-pi)
      if [ -f "$dir/agent.sh" ]; then
        agent_setup=1
        continue
      fi
      ;;
    *)
      if [ "$tool" = rust-analyzer ] && find_program rustup; then
        rustup=1
        continue
      elif [ -n "$manager" ]; then
        add_package "$tool"
        continue
      fi
      ;;
    esac
    manual="$manual $tool"
  done
}

print_command() {
  printf ' '
  for word; do
    case $word in
    '' | *[!A-Za-z0-9_./:=@%+,-]*) printf " '%s'" "$(printf '%s' "$word" | sed "s/'/'\\\\''/g")" ;;
    *) printf ' %s' "$word" ;;
    esac
  done
  printf '\n'
}

# act user|system COMMAND...: shows the command in the preview and runs it afterward,
# so the preview cannot differ from what is run.
act() {
  scope=$1
  shift
  if [ "$phase" = preview ]; then
    print_command "$@"
    return 0
  fi
  [ "$interrupted" = 0 ] || return 1
  echo
  print_command "$@"
  status=0
  # Ctrl+C stops the current command; the result is still checked and reported.
  trap 'interrupted=1' INT
  if [ "$scope" = system ]; then
    (PATH=/usr/sbin:/usr/bin:/sbin:/bin && export PATH && exec "$@") </dev/tty || status=$?
  else
    "$@" || status=$?
  fi
  trap - INT
  if [ "$status" -ne 0 ]; then
    failed=1
    say "The command failed with status $status." "명령이 상태 $status(으)로 실패했습니다." >&2
  fi
  return "$status"
}

install_package() {
  if [ "$manager" = brew ]; then
    # The tool may have been installed while the preview was open.
    if [ "$phase" = install ] && ready "$1"; then return 0; fi
    # Formulae need no sudo, unlike casks. Old versions of other packages are kept.
    act user /usr/bin/env HOMEBREW_NO_INSTALL_CLEANUP=1 /opt/homebrew/bin/brew install --formula "$1"
    return
  fi
  case $manager in
  apt) set -- /usr/bin/apt-get install "$1" ;;
  dnf) set -- /usr/bin/dnf install "$1" ;;
  pacman) set -- /usr/bin/pacman -S --needed "$1" ;;
  esac
  [ "$uid" = 0 ] || set -- /usr/bin/sudo -- "$@"
  act system "$@"
}

prepare_toolchain() {
  if [ "$phase" = preview ] || [ "$interrupted" = 1 ]; then return 0; fi
  # The path may have changed while the preview was open.
  problem=$(toolchain_problem)
  if [ -n "$problem" ]; then
    failed=1
    printf '%s\n' "$problem" >&2
    return 1
  fi
  # The installer also recognizes the directory by this exact line.
  [ -d "$toolchain" ] || { mkdir -- "$toolchain" && echo 'tomori.vim toolchain 1' >"$marker"; } || {
    failed=1; return 1
  }
}

# Each package is a separate step, so one unavailable package does not block the rest.
run_steps() {
  for package in $packages; do install_package "$package" || :; done
  if [ -n "$pip_tools" ] && prepare_toolchain; then
    # -I keeps modules in the working directory from being imported. Rerunning
    # venv also repairs the environment after a Python upgrade.
    if act user /usr/bin/python3 -I -m venv "$toolchain/venv"; then
      # shellcheck disable=SC2086 # These are fixed names from make_plan.
      act user "$toolchain/venv/bin/python" -I -m pip install --no-input \
        --disable-pip-version-check --only-binary :all: $pip_tools || :
    fi
  fi
  if [ "$npm" = 1 ] && prepare_toolchain; then
    # The language server needs tsserver.js, so the major version is bounded.
    act user npm install --prefix "$toolchain" --global=false --ignore-scripts --no-audit \
      --no-fund --no-update-notifier --engine-strict typescript-language-server 'typescript@>=5 <7' || :
  fi
  [ "$rustup" = 0 ] || act user rustup component add rust-analyzer || :
  [ "$swiftly" = 0 ] || act user "$swiftly_bin/swiftly" install latest || :
}

has_terminal() {
  [ -t 0 ] && [ -t 1 ] && (: </dev/tty) 2>/dev/null
}

# confirm WORD ENGLISH KOREAN
confirm() {
  if [ "$korean" = 1 ]; then printf '%s' "$3" >/dev/tty; else printf '%s' "$2" >/dev/tty; fi
  answer=
  IFS= read -r answer </dev/tty || :
  [ "$answer" = "$1" ]
}

# Language servers stay off unless the user turns them on here or in the settings.
offer_servers() {
  available=
  for tool in $servers; do
    if ready "$tool"; then available="$available $tool"; fi
  done
  [ -n "$available" ] || return 0
  echo
  if ! has_terminal; then
    say 'Language servers were not turned on because there is no terminal to ask in.' \
      '확인할 터미널이 없어 언어 서버를 켜지 않았습니다.'
    return 0
  fi
  say "Available language servers:$available" "사용 가능한 언어 서버:$available"
  say 'Turning them on applies to every project opened in tomori.vim. A language server can run code from a project, such as build scripts, so open only projects you trust.' \
    '켜면 tomori.vim에서 여는 모든 프로젝트에 적용됩니다. 언어 서버는 빌드 스크립트 같은 프로젝트 코드를 실행할 수 있으므로 신뢰하는 프로젝트만 여십시오.'
  if ! confirm enable 'Type enable to turn them on: ' '켜려면 enable을 입력하십시오: '; then
    say 'The language server setting was not changed.' '언어 서버 설정을 변경하지 않았습니다.'
    return 0
  fi
  if ! NVIM_APPNAME=tomori-vim NVIM_LOG_FILE=/dev/null nvim --clean -i NONE -n -l "$dir/enable.lua" </dev/null; then
    failed=1
    say 'The language server setting could not be changed.' '언어 서버 설정을 변경하지 못했습니다.' >&2
  fi
}

missing=
for tool in $tools; do
  ready "$tool" || missing="$missing $tool"
done
failed=0 interrupted=0

if [ -z "$missing" ]; then
  say 'All selected tools are already available.' '선택한 도구가 모두 준비되어 있습니다.'
else
  read_manager
  private_problem=$(toolchain_problem)
  make_plan
  say "Missing tools:$missing" "없는 도구:$missing"
  if [ -n "$packages$pip_tools" ] || [ "$npm$rustup$swiftly" != 000 ]; then
    planned=1
    say 'These commands will run:' '다음 명령을 실행합니다.'
    phase=preview
    run_steps
    if [ -n "$pip_tools" ] || [ "$npm" != 0 ]; then
      say "Python and Node.js tools are kept in $toolchain." "Python 및 Node.js 도구는 $toolchain에 설치됩니다."
    fi
    say 'They download and install software from the configured package sources. Dependencies may be added or upgraded, and completed steps are not undone if a later one fails.' \
      '설정된 패키지 저장소에서 소프트웨어를 내려받아 설치합니다. 의존성이 추가되거나 업그레이드될 수 있으며, 이후 단계가 실패해도 완료된 단계는 되돌리지 않습니다.'
  else
    planned=0
  fi
  if [ -n "$manual" ]; then
    say 'These need manual setup:' '다음 도구는 직접 설치해야 합니다.'
    for tool in $manual; do printf '  %s: %s\n' "$tool" "$(hint "$tool")"; done
  fi
  if [ "$agent_setup" = 1 ]; then
    if [ "$mode" = dry-run ]; then
      # The agent setup explains its own problems, and a preview never fails.
      /bin/sh "$dir/agent.sh" --dry-run </dev/null || :
    else
      say 'choco-pi has a separate setup with its own confirmation.' 'choco-pi는 별도의 확인을 거쳐 설치합니다.'
    fi
  fi
fi

if [ "$mode" = dry-run ]; then
  say 'Dry run: nothing was changed.' '미리보기이므로 아무것도 변경하지 않았습니다.'
  exit 0
fi

if [ -n "$missing" ] && [ "$planned$agent_setup" != 00 ]; then
  has_terminal || die 'installation needs a terminal for confirmation' '설치를 확인할 터미널이 필요합니다'
fi
if [ -n "$missing" ] && [ "$planned" = 1 ]; then
  if ! confirm install 'Type install to continue: ' '계속하려면 install을 입력하십시오: '; then
    say 'Nothing was installed.' '아무것도 설치하지 않았습니다.'
    exit 0
  fi
  # Consumed by act and prepare_toolchain.
  phase=install
  run_steps
fi
declined=
if [ -n "$missing" ] && [ "$agent_setup" = 1 ]; then
  phase=install
  # Success without choco-pi means that the user declined the agent setup.
  if act user /bin/sh "$dir/agent.sh"; then declined=choco-pi; fi
fi
# Forget cached command locations before checking again.
hash -r

remaining=
for tool in $missing; do
  if ready "$tool"; then
    say "Installed: $tool" "설치됨: $tool"
  elif [ "$tool" = "$declined" ]; then
    say 'choco-pi was not installed.' 'choco-pi를 설치하지 않았습니다.'
  else
    remaining=1
  fi
done
[ "$interrupted" = 1 ] || offer_servers
if [ -n "$remaining" ]; then
  echo
  say 'Still missing:' '아직 없는 도구:' >&2
  print_missing >&2
  exit 1
fi
[ "$failed" = 0 ] && [ "$interrupted" = 0 ]
