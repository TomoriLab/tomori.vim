#!/bin/sh
# Installs missing system packages for install.sh after a typed confirmation, then
# lets provision.sh set up language tools with a confirmation of its own. No other
# part of setup uses the network or sudo. Programs that run with elevated
# privileges have fixed paths because PATH is not trusted for them.
#
# Arguments: install, dry-run, nvim to offer Neovim alone, or check to report on
# Neovim without offering it; and a language list that replaces the one of the
# installed profile unless it is empty.
#
# On macOS, packages come from an existing Homebrew in its standard location for
# Apple silicon. Homebrew itself is never installed, and sudo is never used there.
set -eu

mode=${1:-}
languages=${2:-}
installer=$(cd -P -- "$(dirname -- "$0")" && pwd -P)
case $mode in
install | dry-run | nvim | check) ;;
*)
  echo 'Usage: ./install.sh --install-deps [--dry-run]' >&2
  exit 2
  ;;
esac

case ${LC_ALL:-${LC_MESSAGES:-${LANG:-}}} in
ko*) korean=1 ;;
*) korean= ;;
esac

# Arguments: English text, Korean text.
say() {
  if [ -n "$korean" ]; then printf '%s\n' "$2"; else printf '%s\n' "$1"; fi
}

system=$(uname -s 2>/dev/null) || system=
macos=
if [ "$system" = Darwin ]; then
  macos=1
  # A process translated by Rosetta reports x86_64, like an Intel Mac.
  if [ "$(uname -m 2>/dev/null)" != arm64 ]; then
    say 'On macOS, tomori.vim requires Apple silicon and a native arm64 terminal. Nothing was installed.
Intel Macs are not supported. On Apple silicon, turn off Rosetta for the terminal app, reopen it and try again.' \
      'macOS에서 tomori.vim을 사용하려면 Apple Silicon과 네이티브 arm64 터미널이 필요합니다. 아무것도 설치하지 않았습니다.
Intel Mac은 지원하지 않습니다. Apple Silicon에서는 터미널 앱의 Rosetta 설정을 끄고 다시 연 뒤 시도하십시오.' >&2
    exit 1
  fi
fi

# Sets nvim_state to ok, missing, old or broken.
probe_nvim() {
  nvim_version=
  if ! command -v nvim >/dev/null 2>&1; then
    nvim_state=missing
    return
  fi
  nvim_state=broken
  nvim_version=$(NVIM_LOG_FILE=/dev/null nvim --version 2>/dev/null </dev/null) || return 0
  nvim_version=${nvim_version%%
*}
  case $nvim_version in
  'NVIM v'[0-9]*.[0-9]*) nvim_version=${nvim_version#NVIM v} ;;
  *) return 0 ;;
  esac
  major=${nvim_version%%.*}
  minor=${nvim_version#*.}
  minor=${minor%%[!0-9]*}
  case $major$minor in
  *[!0-9]*) return 0 ;;
  esac
  nvim_state=old
  if [ "$major" -gt 0 ] || [ "$minor" -ge 12 ]; then nvim_state=ok; fi
}

# Forgets remembered command locations, then sets need_nvim, need_git and need_rg.
probe() {
  hash -r
  need_nvim='' need_git='' need_rg='' git_stub=''
  probe_nvim
  [ "$nvim_state" = ok ] || need_nvim=1
  case $mode in nvim | check) return ;; esac
  command -v git >/dev/null 2>&1 || need_git=1
  command -v rg >/dev/null 2>&1 || need_rg=1
  # Without the developer tools, git in macOS only opens an installation dialog.
  if [ -n "$macos" ] && [ "$(command -v git)" = /usr/bin/git ] &&
    ! /usr/bin/xcode-select -p >/dev/null 2>&1; then
    need_git=1 git_stub=1
  fi
}

report() {
  case $nvim_state in
  ok) say '  Neovim 0.12+   ok' '  Neovim 0.12+   정상' ;;
  missing) say '  Neovim 0.12+   not on PATH' '  Neovim 0.12+   PATH에 없음' ;;
  old)
    say "  Neovim 0.12+   too old: $nvim_version at $(command -v nvim)" \
      "  Neovim 0.12+   버전이 낮음: $nvim_version, 위치 $(command -v nvim)"
    ;;
  broken)
    say "  Neovim 0.12+   version cannot be read: $(command -v nvim)" \
      "  Neovim 0.12+   버전을 확인할 수 없음: $(command -v nvim)"
    ;;
  esac
  case $mode in nvim | check) return ;; esac
  if [ -z "$need_git" ]; then
    say '  Git            ok' '  Git            정상'
  elif [ -n "$git_stub" ]; then
    say '  Git            /usr/bin/git needs the Xcode Command Line Tools' \
      '  Git            /usr/bin/git에 Xcode Command Line Tools가 필요함'
  else say '  Git            not on PATH' '  Git            PATH에 없음'; fi
  if [ -z "$need_rg" ]; then
    say '  ripgrep (rg)   ok' '  ripgrep (rg)   정상'
  else say '  ripgrep (rg)   not on PATH' '  ripgrep (rg)   PATH에 없음'; fi
}

# The commands below are shown to the user and must not be expanded here.
# shellcheck disable=SC2016
macos_help() {
  if [ -n "$need_nvim" ]; then
    say 'Neovim: install 0.12 or later and put it first on PATH.
  https://github.com/neovim/neovim/blob/master/INSTALL.md' \
      'Neovim: 0.12 이상을 설치하고 PATH에서 먼저 찾도록 설정하십시오.
  https://github.com/neovim/neovim/blob/master/INSTALL.md'
  fi
  if [ -n "$need_git$need_rg" ]; then
    say 'Git and ripgrep: install both and make sure that git and rg are on PATH.' \
      'Git과 ripgrep: 설치한 뒤 PATH에서 git과 rg를 찾을 수 있는지 확인하십시오.'
  fi
  if [ ! -x "$brew" ]; then
    say "Homebrew was not found at $brew, and this installer does not set it up.
  To use it, install Homebrew yourself: https://brew.sh" \
      "$brew 위치에 Homebrew가 없으며 이 설치 프로그램은 Homebrew를 설치하지 않습니다.
  Homebrew를 사용하려면 직접 설치하십시오: https://brew.sh"
  fi
  say 'Homebrew programs must come first on PATH. For the current shell, run:' \
    'PATH에서 Homebrew 프로그램을 먼저 찾아야 합니다. 현재 셸에서는 다음 명령을 실행하십시오.'
  printf '  export PATH="%s:$PATH"\n' "$homebrew/bin"
  say 'Then run ./install.sh --install-deps in a terminal to install missing tools.' \
    '그런 다음 터미널에서 ./install.sh --install-deps를 실행하면 없는 도구를 설치할 수 있습니다.'
}

manual_help() {
  if [ -n "$macos" ]; then
    macos_help
    return
  fi
  if [ -n "$need_nvim" ]; then
    say 'Neovim: install 0.12 or later and put it first on PATH. A distribution package may be older.
  https://github.com/neovim/neovim/blob/master/INSTALL.md' \
      'Neovim: 0.12 이상을 설치하고 PATH에서 먼저 찾도록 설정하십시오. 배포판 패키지는 버전이 낮을 수 있습니다.
  https://github.com/neovim/neovim/blob/master/INSTALL.md'
  fi
  if [ -n "$need_git$need_rg" ]; then
    say 'Git and ripgrep: install the "git" and "ripgrep" packages with the system package manager.' \
      'Git과 ripgrep: 시스템 패키지 관리자로 "git"과 "ripgrep" 패키지를 설치하십시오.'
  fi
}

give_up() {
  say "$1" "$2"
  manual_help
  exit 1
} >&2

# The file is parsed rather than sourced so that its contents never run.
read_distribution() {
  distribution=
  [ -r /etc/os-release ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    case $line in
    ID=*)
      distribution=${line#ID=}
      case $distribution in
      \"*\") distribution=${distribution#\"} distribution=${distribution%\"} ;;
      \'*\') distribution=${distribution#\'} distribution=${distribution%\'} ;;
      esac
      ;;
    esac
  done </etc/os-release
}

show_plan() {
  if [ -n "$macos" ]; then
    say 'Homebrew packages for tomori.vim' 'tomori.vim Homebrew 패키지'
  else say 'System packages for tomori.vim' 'tomori.vim 시스템 패키지'; fi
  report
  say '' ''
  say 'Command:' '실행할 명령:'
  printf '  %s\n' "$*"
  say '' ''
  if [ -n "$macos" ]; then
    say "This command downloads packages and changes the Homebrew installation in
$homebrew. Homebrew may also update itself, install dependencies and upgrade
packages that are already installed. The installer cannot undo these changes." \
      "이 명령은 패키지를 내려받아 ${homebrew}의 Homebrew에 설치합니다. Homebrew가
자체 업데이트, 의존성 설치, 기존 패키지 업그레이드를 함께 진행할 수 있습니다. 설치
프로그램은 이 변경을 되돌릴 수 없습니다."
  else
    say 'This command downloads packages from the configured repositories and changes the
whole system, including any dependencies the package manager selects. The package
manager may ask further questions. The installer cannot undo these changes.' \
      '이 명령은 설정된 저장소에서 패키지를 내려받아 시스템 전체에 설치합니다. 패키지
관리자가 선택한 의존성도 함께 설치되며, 추가 확인을 요청할 수 있습니다. 설치
프로그램은 이 변경을 되돌릴 수 없습니다.'
  fi
  if [ -n "$install_nvim" ]; then
    say 'The packaged Neovim may be older than 0.12. Its version is checked afterwards.' \
      '패키지로 제공되는 Neovim은 0.12보다 낮을 수 있습니다. 설치 후 버전을 다시 확인합니다.'
    [ "$nvim_state" = missing ] ||
      say 'The current nvim is used if it comes before the packaged one on PATH.' \
        '현재 nvim이 PATH에서 패키지의 nvim보다 앞에 있으면 현재 nvim이 계속 사용됩니다.'
  fi
}

tools_failed() {
  say "$1" "$2"
  say 'The system packages are in place, but the language tools are incomplete. Run ./install.sh --install-deps to try again.' \
    '시스템 패키지는 준비되었지만 언어 도구 설정은 완료되지 않았습니다. ./install.sh --install-deps로 다시 시도하십시오.'
  exit 1
} >&2

# The last step. Reading the installed profile needs a working Neovim.
set_up_languages() {
  say '' ''
  # The bundled autoread plugin creates a log directory even during a preview on Neovim 0.13.
  selection=$(NVIM_LOG_FILE=/dev/null nvim --clean --noplugin -n -i NONE \
    -l "$installer/toolchain.lua" selection </dev/null) || selection=
  case $selection in
  ?*' on' | ?*' off') ;;
  *)
    tools_failed 'The installed profile could not be read.' '설치된 프로필을 읽을 수 없습니다.'
    ;;
  esac
  /bin/sh "$installer/provision.sh" "$mode" "${languages:-${selection% *}}" "${selection##* }" ||
    tools_failed 'The language tool setup did not finish.' '언어 도구 설정을 마치지 못했습니다.'
  exit 0
}

homebrew=/opt/homebrew
brew=$homebrew/bin/brew
probe
if [ -z "$need_nvim$need_git$need_rg" ]; then
  case $mode in nvim | check) exit 0 ;; esac
fi
if [ "$mode" = check ]; then
  {
    say 'tomori.vim needs Neovim 0.12 or later. Nothing was installed.' \
      'tomori.vim을 사용하려면 Neovim 0.12 이상이 필요합니다. 아무것도 설치하지 않았습니다.'
    report
    manual_help
  } >&2
  exit 1
fi
# An unidentified system is refused before any step that is written for Linux.
[ -n "$macos" ] || [ "$system" = Linux ] ||
  give_up 'Tools can be installed only on Linux and macOS, and this system was not identified as either. Nothing was installed.' \
    'Linux와 macOS에서만 도구를 설치할 수 있으며 현재 시스템은 둘 중 하나로 확인되지 않았습니다. 아무것도 설치하지 않았습니다.'

if [ -z "$need_nvim$need_git$need_rg" ]; then
  say 'Neovim, Git and ripgrep are already installed.' 'Neovim, Git, ripgrep이 이미 설치되어 있습니다.'
  set_up_languages
fi

install_nvim=$need_nvim
if [ -n "$need_nvim" ] && [ "${NVIM_BIN:-nvim}" != nvim ]; then
  # An explicit choice of Neovim is left for the user to correct.
  install_nvim=
  say 'NVIM_BIN is set, so Neovim will not be installed. Setup runs nvim from PATH: correct PATH or unset NVIM_BIN.' \
    'NVIM_BIN이 설정되어 있어 Neovim을 설치하지 않습니다. 설치 프로그램은 PATH의 nvim을 사용하므로 PATH를 수정하거나 NVIM_BIN을 해제하십시오.' >&2
  if [ -z "$need_git$need_rg" ]; then
    manual_help >&2
    # A preview on macOS succeeds even if only manual steps are left.
    [ "$macos$mode" != 1dry-run ] || exit 0
    exit 1
  fi
fi

safe_path=/usr/sbin:/usr/bin:/sbin:/bin
if [ -n "$macos" ]; then
  # Homebrew refuses root, and running it with sudo could damage its files.
  if [ "$mode" != dry-run ] && [ "$(/usr/bin/id -u)" = 0 ]; then
    give_up 'Homebrew must not run as root. Run this command again without sudo. Nothing was installed.' \
      'Homebrew는 root 권한으로 실행할 수 없습니다. sudo 없이 다시 실행하십시오. 아무것도 설치하지 않았습니다.'
  fi
  problem='' problem_ko=''
  if [ ! -x "$brew" ]; then
    problem="$brew was not found." problem_ko="$brew 파일이 없습니다."
  else
    case :$PATH: in
    *":$homebrew/bin:"*) ;;
    *)
      problem="$homebrew/bin is not on PATH, so installed programs would not be found."
      problem_ko="$homebrew/bin이(가) PATH에 없어 설치한 프로그램을 찾을 수 없습니다."
      ;;
    esac
  fi
  if [ -n "$problem" ] && [ "$mode" != dry-run ]; then
    give_up "$problem Nothing was installed." "$problem_ko 아무것도 설치하지 않았습니다."
  elif [ -n "$problem" ]; then
    say "$problem Fix this before the installation:" "$problem_ko 설치하기 전에 해결하십시오."
    manual_help
    say '' ''
  fi
  # Homebrew warns about programs that are not on the PATH it was started with.
  safe_path=$homebrew/bin:$safe_path
  set -- "$brew" install
else
  read_distribution
  case $distribution in
  debian | ubuntu) set -- /usr/bin/apt-get install ;;
  fedora) set -- /usr/bin/dnf install ;;
  arch) set -- /usr/bin/pacman -S --needed ;;
  *)
    give_up 'Packages can be installed only on Debian, Ubuntu, Fedora and Arch Linux. Nothing was installed.' \
      'Debian, Ubuntu, Fedora, Arch Linux에서만 패키지를 설치할 수 있습니다. 아무것도 설치하지 않았습니다.'
    ;;
  esac
  [ -x "$1" ] || give_up "$1 was not found. Nothing was installed." \
    "$1 파일이 없습니다. 아무것도 설치하지 않았습니다."
fi

[ -z "$install_nvim" ] || set -- "$@" neovim
[ -z "$need_git" ] || set -- "$@" git
[ -z "$need_rg" ] || set -- "$@" ripgrep
if [ -z "$macos" ] && [ "$(/usr/bin/id -u)" != 0 ]; then
  [ -x /usr/bin/sudo ] || give_up "/usr/bin/sudo was not found. Run this command as root: $*" \
    "/usr/bin/sudo 파일이 없습니다. root 권한으로 다음 명령을 실행하십시오: $*"
  set -- /usr/bin/sudo -- "$@"
fi

if [ "$mode" = dry-run ]; then
  show_plan "$@"
  say 'Preview only; nothing was installed.' '미리보기이므로 아무것도 설치하지 않았습니다.'
  [ "$nvim_state" != ok ] || set_up_languages
  say 'The language tools can be listed once Neovim 0.12 or later is installed.' \
    '언어 도구 목록은 Neovim 0.12 이상을 설치한 뒤 확인할 수 있습니다.'
  exit 0
fi

# Redirected output or input must not hide the preview or supply the answer.
if ! { [ -t 0 ] && [ -t 1 ] && (: </dev/tty >/dev/tty) 2>/dev/null; }; then
  give_up 'Installing packages needs a controlling terminal. Nothing was installed.' \
    '패키지를 설치하려면 제어 터미널이 필요합니다. 아무것도 설치하지 않았습니다.'
fi
{
  show_plan "$@"
  if [ -n "$korean" ]; then
    printf '\n계속하려면 install을 입력하십시오: '
  else printf '\nType install to continue: '; fi
} >/dev/tty
answer=
IFS= read -r answer </dev/tty || answer=
if [ "$answer" != install ]; then
  say 'Cancelled; no packages were installed.' '취소했습니다. 패키지를 설치하지 않았습니다.'
  [ "$mode" != nvim ] || exit 1
  exit 0
fi

# An interrupt stops the package manager, but the result is still checked.
trap : INT
result=0
PATH=$safe_path "$@" </dev/tty || result=$?
trap - INT

probe
say '' ''
say 'Result:' '결과:'
report
if [ "$result" -ne 0 ]; then
  say "The package manager failed with status $result. Some packages may have changed; nothing was undone.
Check its messages above. If its package lists are out of date, update the system before trying again." \
    "패키지 관리자가 상태 $result(으)로 실패했습니다. 일부 패키지가 변경되었을 수 있으며 되돌리지 않았습니다.
위의 메시지를 확인하십시오. 패키지 목록이 오래되었다면 시스템을 업데이트한 뒤 다시 시도하십시오." >&2
elif [ -n "$need_nvim$need_git$need_rg" ]; then
  say 'The package manager finished, but a requirement is still not met.' \
    '패키지 관리자는 완료했지만 아직 충족되지 않은 요구 사항이 있습니다.' >&2
elif [ "$mode" = nvim ]; then
  exit 0
else
  set_up_languages
fi
manual_help >&2
exit 1
