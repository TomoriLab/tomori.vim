#!/bin/sh
# Per-user installer for tomori.vim. All file work is in installer/manager.lua and is
# offline. Only installer/dependencies.sh can install system packages.
set -eu

usage() {
  cat <<'EOF'
Usage: ./install.sh [--tui | --check | --dry-run | --non-interactive]
                    [--profile NAME] [--languages LIST]
                    [--accept-terms] [--accept-license]
       ./install.sh --install-deps [--dry-run] [--languages LIST]

Install this checkout of tomori.vim for the current user. In a terminal, setup
screens are available in Korean and English. Without a terminal, use
--non-interactive with the acceptance options for the documents in this checkout.

  --tui              Open the setup screens; fail if there is no terminal.
  --check            Verify requirements and report conflicts; write nothing.
  --dry-run          Show the installation plan; write nothing.
  --non-interactive  Install without asking for confirmation.
  --profile NAME     minimal    Editor only.
                     developer  All languages.
                     agentic    All languages, choco-pi panel, AI completion.
  --languages LIST   Comma-separated languages, or "none":
                     python,c,cpp,swift,rust,go,typescript
  --accept-terms     State that you have read and accept the terms of use:
                     installer/legal/TERMS.md, in Korean TERMS.ko.md.
  --accept-license   State that you have read and accept LICENSE. Both options
                     work only with --non-interactive, which never implies them.
  --install-deps     Set up missing tools, then stop: first the Neovim, Git and
                     ripgrep system packages on Debian, Ubuntu, Fedora or Arch
                     Linux, or with Homebrew on macOS, then language tools and
                     optional agent tools.
                     Use the active profile, or assume all languages and agent
                     tools if no profile is installed. Even with --languages none,
                     profiles with the agent or AI completion offer choco-pi and
                     keyring tools. Use --dry-run to preview without installing.
                     macOS needs Apple silicon and an existing Homebrew with
                     /opt/homebrew/bin on PATH; Homebrew is not set up for you.
  -h, --help         Show this help.

Without --profile, an update keeps the installed selection and a first
installation uses agentic. --languages replaces only the language list. A
profile makes features available; it does not start or enable them.

Installing tomori.vim uses no network, package manager or sudo. The review and
result pages offer optional tool setup, as does --install-deps. A plain
./install.sh also offers Neovim when it is missing or too old. Tool installation
requires typed confirmation. Enabling language servers (LSP) requires separate
confirmation. The installer does not edit shell files or the existing Neovim
configuration (~/.config/nvim).

If this checkout contains terms of use or LICENSE, each must be accepted before
installation: in the setup screens, or with its option above. The "y" prompt is
not available then.
EOF
}

usage_error() {
  printf 'install.sh: %s\nTry ./install.sh --help\n' "$1" >&2
  exit 2
}

mode=
profile=
languages=
install_deps=
accept_terms=
accept_license=
while [ "$#" -gt 0 ]; do
  option=$1
  shift
  case $option in
  -h | --help)
    usage; exit 0
    ;;
  --tui | --check | --dry-run | --non-interactive)
    [ -z "$mode" ] || [ "$mode" = "${option#--}" ] ||
      usage_error "--$mode and $option cannot be combined"
    mode=${option#--}
    ;;
  --install-deps) install_deps=1 ;;
  --accept-terms) accept_terms=1 ;;
  --accept-license) accept_license=1 ;;
  --profile | --languages)
    [ -n "${1:-}" ] || usage_error "$option needs a value"
    if [ "$option" = --profile ]; then profile=$1; else languages=$1; fi
    shift
    ;;
  --profile=?*) profile=${option#*=} ;;
  --languages=?*) languages=${option#*=} ;;
  --profile= | --languages=) usage_error "${option%=} needs a value" ;;
  *) usage_error "unknown argument: $option" ;;
  esac
done

unset CDPATH
source_dir=$(cd -P -- "$(dirname -- "$0")" && pwd -P)

[ -z "$accept_terms$accept_license" ] || [ "$mode" = non-interactive ] ||
  usage_error '--accept-terms and --accept-license need --non-interactive'

dependencies() {
  /bin/sh "$source_dir/installer/dependencies.sh" "$@"
}

system=$(uname -s 2>/dev/null) || system=

# Checks --languages without Neovim, which may not be installed yet, and puts the
# names in the order used by profiles. An empty value stays empty.
normalize_languages() {
  case $languages in '' | none) return ;; esac
  rest=$languages,
  while [ -n "$rest" ]; do
    name=${rest%%,*}
    rest=${rest#*,}
    case $name in
    python | c | cpp | swift | rust | go | typescript) ;;
    *) usage_error "unknown language: \"$name\"" ;;
    esac
  done
  requested=,$languages,
  languages=
  for name in python c cpp swift rust go typescript; do
    case $requested in *",$name,"*) languages=${languages:+$languages,}$name ;; esac
  done
}

if [ -n "$install_deps" ]; then
  exclusive='--install-deps can be combined only with --dry-run and --languages'
  [ -z "$profile" ] || usage_error "$exclusive"
  normalize_languages
  case $mode in
  dry-run) dependencies dry-run "$languages" ;;
  '')
    if [ ! -t 0 ] || [ ! -t 1 ]; then
      usage_error '--install-deps needs a terminal for input and output'
    fi
    dependencies install "$languages"
    ;;
  *) usage_error "$exclusive" ;;
  esac
  exit
fi

check_nvim=
if [ -t 0 ] && [ -t 1 ]; then
  # A dumb terminal cannot draw screens, so it gets the plain prompt.
  if [ -z "$mode" ] && [ "${TERM:-dumb}" != dumb ]; then
    mode=tui
    # The setup screens need Neovim, so it is offered before they open.
    check_nvim=nvim
  fi
elif [ "$mode" = tui ]; then
  usage_error '--tui needs a terminal for input and output'
fi
# On macOS, every other mode also checks the processor and Neovim, but offers nothing.
[ "$system" != Darwin ] || check_nvim=${check_nvim:-check}
[ -z "$check_nvim" ] || dependencies "$check_nvim" || exit 1

if ! command -v nvim >/dev/null 2>&1; then
  echo 'install.sh: Neovim 0.12 or later is required, but nvim is not on PATH.' >&2
  echo 'Run ./install.sh --install-deps in a terminal, or install Neovim manually.' >&2
  exit 1
fi

export NVIM_LOG_FILE=/dev/null

set --
[ -z "$profile" ] || set -- "$@" "profile=$profile"
[ -z "$languages" ] || set -- "$@" "languages=$languages"

manager() {
  nvim -n -i NONE -u NONE -l "$source_dir/installer/manager.lua" "$@"
}

refuse_document() {
  printf 'install.sh: %s; nothing was written.\n' "$1" >&2
  exit 1
}

# Arguments: the document, its option, and 1 if that option was given. A dangling
# link counts as a document so that it cannot bypass this check.
require_acceptance() {
  [ -e "$source_dir/$1" ] || [ -L "$source_dir/$1" ] || return 0
  if [ -z "$3" ]; then
    echo "Read $1, then run ./install.sh --tui in a terminal or use --non-interactive $2." >&2
    refuse_document "$1 has not been accepted"
  fi
  # The setup screens apply the same rules to what can be read and accepted.
  nvim -n -i NONE -u NONE -l - "$source_dir/installer/agreements.lua" "$source_dir/$1" <<'EOF' ||
local ok, document = pcall(function() return dofile(arg[1]).read(arg[2]) end)
vim.cmd.cquit(ok and document.status == 'present' and 0 or 1)
EOF
    refuse_document "$1 is not a regular, readable text file and cannot be accepted"
}

if [ "$mode" != tui ]; then
  case $mode in
  '' | non-interactive)
    require_acceptance installer/legal/TERMS.md --accept-terms "$accept_terms"
    require_acceptance installer/legal/TERMS.ko.md --accept-terms "$accept_terms"
    require_acceptance LICENSE --accept-license "$accept_license"
    ;;
  esac
  exec nvim -n -i NONE -u NONE -l "$source_dir/installer/manager.lua" \
    install "${mode:-interactive}" "$source_dir" "$@"
fi

manager validate "$@"
export TOMORI_SETUP_PROFILE="$profile" TOMORI_SETUP_LANGUAGES="$languages"
result=0
nvim --clean --noplugin -n -u "$source_dir/installer/tui.lua" || result=$?
# The setup screens disappear on exit, so the outcome is repeated here. Success
# has its own status because an unexpected exit from Neovim also returns 0.
case $result in
10) manager status ;;
42)
  # The result page can request the tools of the profile that was just installed.
  manager status
  dependencies install
  ;;
0) echo 'Cancelled; nothing was written.' ;;
*)
  echo 'install.sh: setup did not finish. Run ./install.sh --check for details.' >&2
  exit 1
  ;;
esac
