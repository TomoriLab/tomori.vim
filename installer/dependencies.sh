#!/bin/sh
# Installs missing system packages for install.sh after a typed confirmation, then
# lets provision.sh set up language tools with a confirmation of its own. No other
# part of setup uses the network or sudo. Programs that run with elevated
# privileges have fixed paths because PATH is not trusted for them.
#
# Arguments: install, dry-run, or nvim for Neovim alone; and a language list that
# replaces the one of the installed profile unless it is empty.
set -eu

mode=${1:-}
languages=${2:-}
installer=$(cd -P -- "$(dirname -- "$0")" && pwd -P)
case $mode in
install | dry-run | nvim) ;;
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
  need_nvim='' need_git='' need_rg=''
  probe_nvim
  [ "$nvim_state" = ok ] || need_nvim=1
  [ "$mode" != nvim ] || return 0
  command -v git >/dev/null 2>&1 || need_git=1
  command -v rg >/dev/null 2>&1 || need_rg=1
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
  [ "$mode" != nvim ] || return 0
  if [ -z "$need_git" ]; then
    say '  Git            ok' '  Git            정상'
  else say '  Git            not on PATH' '  Git            PATH에 없음'; fi
  if [ -z "$need_rg" ]; then
    say '  ripgrep (rg)   ok' '  ripgrep (rg)   정상'
  else say '  ripgrep (rg)   not on PATH' '  ripgrep (rg)   PATH에 없음'; fi
}

manual_help() {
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
  say 'System packages for tomori.vim' 'tomori.vim 시스템 패키지'
  report
  say '' ''
  say 'Command:' '실행할 명령:'
  printf '  %s\n' "$*"
  say '' ''
  say 'This command downloads packages from the configured repositories and changes the
whole system, including any dependencies the package manager selects. The package
manager may ask further questions. The installer cannot undo these changes.' \
    '이 명령은 설정된 저장소에서 패키지를 내려받아 시스템 전체에 설치합니다. 패키지
관리자가 선택한 의존성도 함께 설치되며, 추가 확인을 요청할 수 있습니다. 설치
프로그램은 이 변경을 되돌릴 수 없습니다.'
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
  selection=$(NVIM_LOG_FILE=/dev/null nvim --clean -n -i NONE \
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

probe
if [ -z "$need_nvim$need_git$need_rg" ]; then
  [ "$mode" != nvim ] || exit 0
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
    exit 1
  fi
fi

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

[ -z "$install_nvim" ] || set -- "$@" neovim
[ -z "$need_git" ] || set -- "$@" git
[ -z "$need_rg" ] || set -- "$@" ripgrep
if [ "$(/usr/bin/id -u)" != 0 ]; then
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
PATH=/usr/sbin:/usr/bin:/sbin:/bin "$@" </dev/tty || result=$?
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
