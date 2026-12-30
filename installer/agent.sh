#!/bin/sh
# Installs the choco-pi coding agent for the current user when it is missing.
# provision.sh runs this file only after the agent was chosen by name.
#
# The source is one fixed commit from one fixed address. The upstream installer is
# compared with a known SHA-256 before it runs, and it gets the same commit. That
# commit then downloads its own pinned Node.js, pnpm and packages. Nothing here
# uses sudo, signs in, or removes files outside its own temporary directory.
#
# Argument: --dry-run for a preview without network access.
# Status: 0 if installed, already present, previewed or cancelled; 1 if refused or
# failed; 2 for wrong arguments.
set -eu

# Mirrors, tokens, Git overrides and Node.js options in the environment could
# redirect a download or reach upstream code, so only these variables are kept.
# This runs before any variable is set here, because names are unset by lookup.
for name in $(env | sed -n 's/^\([A-Za-z_][A-Za-z0-9_]*\)=.*/\1/p'); do
  case $name in
  HOME | PATH | PWD | USER | LOGNAME | SHELL | TERM | TMPDIR | LANG | LC_*) ;;
  http_proxy | https_proxy | all_proxy | no_proxy) ;;
  HTTP_PROXY | HTTPS_PROXY | ALL_PROXY | NO_PROXY) ;;
  SSL_CERT_FILE | SSL_CERT_DIR) ;;
  *) # Some shells export read-only variables, which cannot be unset.
    if (unset "$name") 2>/dev/null; then unset "$name"; fi
    ;;
  esac
done

source_url=https://github.com/TomoriLab/choco-pi.git
commit=b3a3af4e41de2377c712fca915602c94f9953cec
installer_sha256=c5c84a74867eb44c4d045262ae6e93ab9d3927fca78442431ee8e2af619ccef9

case ${LC_ALL:-${LC_MESSAGES:-${LANG:-}}} in
ko*) korean=1 ;;
*) korean= ;;
esac

# Arguments: English text, Korean text.
say() {
  if [ -n "$korean" ]; then printf '%s\n' "$2"; else printf '%s\n' "$1"; fi
}

give_up() {
  say "$1" "$2"
  exit 1
} >&2

dry_run=
case $#:${1:-} in
0:) ;;
1:--dry-run) dry_run=1 ;;
*)
  echo 'Usage: agent.sh [--dry-run]' >&2
  exit 2
  ;;
esac

[ "$(id -u)" != 0 ] || give_up \
  'choco-pi is installed for an ordinary user. Run this without root or sudo. Nothing was installed.' \
  'choco-pi는 일반 사용자 계정에 설치합니다. root나 sudo 없이 실행하십시오. 아무것도 설치하지 않았습니다.'

case ${HOME:-} in
*'
'* | / | '') home_ok= ;;
/*) home_ok=1 ;;
*) home_ok= ;;
esac
if [ -z "$home_ok" ] || [ ! -d "$HOME" ] || [ ! -w "$HOME" ]; then
  give_up 'HOME must be the absolute path of a writable directory. Nothing was installed.' \
    'HOME은 쓰기 가능한 디렉터리의 절대 경로여야 합니다. 아무것도 설치하지 않았습니다.'
fi
agent_home=$HOME/.choco-pi
bin_dir=$HOME/.local/bin
launcher=$bin_dir/choco-pi

# Prints the path of an installed choco-pi, or fails.
find_agent() {
  found=$(command -v choco-pi 2>/dev/null) || found=
  if [ -z "$found" ] && [ -f "$launcher" ] && [ -x "$launcher" ]; then found=$launcher; fi
  [ -n "$found" ] && printf '%s\n' "$found"
}

# Upstream would adopt an existing checkout or write through a link. Such paths
# belong to the user, so they are reported and left alone.
refuse_conflicts() {
  for path in "$agent_home" "$launcher"; do
    if [ -e "$path" ] || [ -L "$path" ]; then
      give_up "$path already exists, but no working choco-pi was found. Inspect it and move it away before trying again. Nothing was changed." \
        "$path 경로가 이미 있지만 실행 가능한 choco-pi를 찾지 못했습니다. 내용을 확인하고 다른 곳으로 옮긴 뒤 다시 시도하십시오. 아무것도 변경하지 않았습니다."
    fi
  done
  for path in "$HOME/.local" "$bin_dir"; do
    if [ -L "$path" ] || { [ -e "$path" ] && { [ ! -d "$path" ] || [ ! -w "$path" ]; }; }; then
      give_up "$path must be a writable directory and not a symbolic link. Nothing was changed." \
        "$path 경로는 심볼릭 링크가 아닌 쓰기 가능한 디렉터리여야 합니다. 아무것도 변경하지 않았습니다."
    fi
  done
}

# Finds what upstream needs before anything is downloaded. Git older than 2.32
# would silently ignore the settings that isolate it.
check_requirements() {
  system=$(uname -s)-$(uname -m)
  case $system in
  Linux-x86_64 | Linux-amd64 | Linux-aarch64 | Linux-arm64) ;;
  Darwin-arm64) ;;
  Darwin-*)
    # A shell translated by Rosetta also reports x86_64.
    give_up 'On macOS, choco-pi is installed here only on Apple Silicon and in a terminal that does not use Rosetta. Nothing was installed.' \
      'macOS에서는 Apple Silicon에서 Rosetta를 사용하지 않는 터미널로만 choco-pi를 설치할 수 있습니다. 아무것도 설치하지 않았습니다.'
    ;;
  *)
    give_up 'choco-pi supports only x64 and arm64 Linux and Apple Silicon macOS here. Nothing was installed.' \
      '여기서는 x64와 arm64 Linux, Apple Silicon macOS에만 choco-pi를 설치할 수 있습니다. 아무것도 설치하지 않았습니다.'
    ;;
  esac
  checksum=sha256sum
  case $system in
  Darwin-*)
    command -v sha256sum >/dev/null 2>&1 || checksum=shasum
    # Without Apple's developer tools, this git only opens an installation dialog.
    if [ "$(command -v git)" = /usr/bin/git ]; then
      developer=$(/usr/bin/xcode-select -p 2>/dev/null) || developer=
      if [ -z "$developer" ] || [ ! -x "$developer/usr/bin/git" ]; then
        give_up \
          "Git is missing. Run xcode-select --install to install Apple's command line tools, then try again. Nothing was installed." \
          'Git이 없습니다. xcode-select --install로 Apple 명령줄 도구를 설치한 뒤 다시 시도하십시오. 아무것도 설치하지 않았습니다.'
      fi
    fi
    ;;
  *)
    # A musl loader may be present on a glibc system, so glibc itself is looked for.
    getconf GNU_LIBC_VERSION >/dev/null 2>&1 || give_up \
      'choco-pi needs a Linux system based on glibc. Nothing was installed.' \
      'choco-pi에는 glibc 기반 Linux 시스템이 필요합니다. 아무것도 설치하지 않았습니다.'
    ;;
  esac
  missing=
  for tool in git tar "$checksum" mktemp; do
    command -v "$tool" >/dev/null 2>&1 || missing="$missing $tool"
  done
  command -v curl >/dev/null 2>&1 || command -v wget >/dev/null 2>&1 || missing="$missing curl"
  [ -z "$missing" ] || give_up "These programs are missing:$missing. Nothing was installed." \
    "다음 프로그램이 없습니다:$missing. 아무것도 설치하지 않았습니다."
  version=$(git --version 2>/dev/null </dev/null) || version=
  version=${version#git version }
  major=${version%%.*}
  minor=${version#*.}
  minor=${minor%%[!0-9]*}
  case $major:$minor in
  *[!0-9:]* | :* | *:) major=0 minor=0 ;;
  esac
  [ "$major" -gt 2 ] || { [ "$major" -eq 2 ] && [ "$minor" -ge 32 ]; } ||
    give_up 'Git 2.32 or later is needed. Nothing was installed.' \
      'Git 2.32 이상이 필요합니다. 아무것도 설치하지 않았습니다.'
}

show_plan() {
  say 'choco-pi coding agent' 'choco-pi 코딩 에이전트'
  say "  Source     $source_url
  Commit     $commit
  Installer  install.sh, SHA-256 $installer_sha256
  Files      $agent_home
  Command    $launcher" \
    "  소스         $source_url
  커밋         $commit
  설치 스크립트  install.sh, SHA-256 $installer_sha256
  파일         $agent_home
  명령         $launcher"
  say '' ''
  say 'Command:' '실행할 명령:'
  say "  sh install.sh --source $source_url --rev $commit --home $agent_home --bin-dir $bin_dir" \
    "  sh install.sh --source $source_url --rev $commit --home $agent_home --bin-dir $bin_dir"
  say '' ''
  say 'This downloads the choco-pi repository from github.com and packages from
registry.npmjs.org. Node.js comes from nodejs.org if version 24 or later is missing.
The downloaded code runs with all permissions of this user account. The checksum
shows that the installer is the expected file, not that the software is safe.
The agent itself can run commands and edit files when it is used. Signing in is
left to the user. A failed installation may leave files in the directory above.' \
    'github.com에서 choco-pi 저장소를, registry.npmjs.org에서 패키지를 내려받습니다.
Node.js 24 이상이 없으면 nodejs.org에서 Node.js도 내려받습니다. 내려받은 코드는 현재
사용자 계정의 모든 권한으로 실행됩니다. 체크섬은 설치 스크립트가 예상한 파일임을
확인할 뿐 소프트웨어의 안전성을 보장하지 않습니다. 에이전트는 사용 중에 명령을
실행하고 파일을 수정할 수 있습니다. 로그인은 사용자가 직접 해야 합니다. 설치에
실패하면 위 디렉터리에 파일이 남을 수 있습니다.'
}

if found=$(find_agent); then
  say "choco-pi is already installed: $found" "choco-pi가 이미 설치되어 있습니다: $found"
  exit 0
fi
refuse_conflicts
check_requirements

if [ -n "$dry_run" ]; then
  show_plan
  say 'Preview only; nothing was installed.' '미리보기이므로 아무것도 설치하지 않았습니다.'
  exit 0
fi

# Redirected output or input must not hide the preview or supply the answer.
if ! { [ -t 0 ] && [ -t 1 ] && (: </dev/tty >/dev/tty) 2>/dev/null; }; then
  give_up 'Installing choco-pi needs a controlling terminal. Nothing was installed.' \
    'choco-pi를 설치하려면 제어 터미널이 필요합니다. 아무것도 설치하지 않았습니다.'
fi
{
  show_plan
  if [ -n "$korean" ]; then
    printf '\n계속하려면 install을 입력하십시오: '
  else printf '\nType install to continue: '; fi
} >/dev/tty
answer=
IFS= read -r answer </dev/tty || answer=
if [ "$answer" != install ]; then
  say 'Cancelled; choco-pi was not installed.' '취소했습니다. choco-pi를 설치하지 않았습니다.'
  exit 0
fi
# The prompt may have been open for a long time.
refuse_conflicts

case ${TMPDIR:-} in
/*) ;;
*) unset TMPDIR ;;
esac
work=$(mktemp -d "${TMPDIR:-/tmp}/tomori-agent.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
mkdir "$work/home"
cd /

# These settings also reach the Git commands of the upstream installer: no user or
# system configuration, hooks, credential helpers, prompts, redirects or protocols
# other than HTTPS.
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_SYSTEM=/dev/null GIT_CONFIG_GLOBAL=/dev/null
export GIT_ATTR_NOSYSTEM=1 GIT_TERMINAL_PROMPT=0 GIT_ALLOW_PROTOCOL=https
export GIT_CONFIG_COUNT=4
export GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0=/dev/null
export GIT_CONFIG_KEY_1=credential.helper GIT_CONFIG_VALUE_1=
export GIT_CONFIG_KEY_2=http.followRedirects GIT_CONFIG_VALUE_2=false
export GIT_CONFIG_KEY_3=http.sslVerify GIT_CONFIG_VALUE_3=true

# The empty HOME keeps ~/.netrc out of reach.
fetch_git() {
  HOME=$work/home git "$@" </dev/null
}

# Fetches one commit without its history or files. The only file that is needed
# is then downloaded by cat-file.
fetch_installer() {
  fetch_git init --quiet --template= --initial-branch=main "$work/source" &&
    fetch_git -C "$work/source" remote add origin "$source_url" &&
    fetch_git -C "$work/source" fetch --quiet --no-tags --depth=1 --filter=blob:none origin "$commit" &&
    [ "$(fetch_git -C "$work/source" rev-parse --verify FETCH_HEAD)" = "$commit" ] &&
    fetch_git -C "$work/source" cat-file blob "$commit:install.sh" >"$work/install.sh"
}

say 'Downloading the installer...' '설치 스크립트를 내려받는 중...'
fetch_installer || give_up \
  'The pinned installer could not be downloaded. Nothing was installed.' \
  '지정된 커밋의 설치 스크립트를 내려받지 못했습니다. 아무것도 설치하지 않았습니다.'
case $checksum in
shasum) set -- shasum -a 256 ;;
*) set -- sha256sum ;;
esac
actual=$("$@" <"$work/install.sh") || actual=
actual=${actual%% *}
[ "$actual" = "$installer_sha256" ] || give_up \
  'The installer does not match its known SHA-256. It was not run, and nothing was installed.' \
  '설치 스크립트가 알려진 SHA-256과 일치하지 않습니다. 실행하지 않았으며 아무것도 설치하지 않았습니다.'
refuse_conflicts

# An interrupt stops the upstream installer, but the result is still checked.
trap : INT
result=0
sh "$work/install.sh" --source "$source_url" --rev "$commit" \
  --home "$agent_home" --bin-dir "$bin_dir" </dev/null || result=$?
trap 'exit 130' INT

if [ "$result" -eq 0 ]; then
  head=$(git -C "$agent_home/app" rev-parse --verify HEAD 2>/dev/null </dev/null) || head=
  if [ "$head" = "$commit" ] && [ -f "$launcher" ] && [ -x "$launcher" ]; then
    say "choco-pi is installed: $launcher
To sign in, start choco-pi and enter /login." \
      "choco-pi를 설치했습니다: $launcher
로그인하려면 choco-pi를 실행하고 /login을 입력하십시오."
    exit 0
  fi
  say 'The choco-pi installer finished, but the expected commit or command is missing.' \
    'choco-pi 설치 스크립트는 완료되었지만 예상한 커밋이나 명령을 확인할 수 없습니다.' >&2
else
  say "The choco-pi installer failed with status $result." \
    "choco-pi 설치 스크립트가 상태 $result(으)로 실패했습니다." >&2
fi
give_up "Nothing was removed. Check the messages above, then inspect $agent_home and $launcher.
Move away what remains there before trying again." \
  "아무것도 제거하지 않았습니다. 위의 메시지를 확인한 뒤 $agent_home 및 $launcher 경로를
살펴보십시오. 남은 파일을 다른 곳으로 옮긴 후 다시 시도하십시오."
