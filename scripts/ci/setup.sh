#!/bin/sh
# Check the runner's ShellCheck if requested, then install Neovim. ShellCheck is
# checked only on Linux, where the static checks run.
# Usage: setup.sh [shellcheck] neovim
set -eu

neovim_version=v0.12.7

die() {
  printf 'setup.sh: %s\n' "$1" >&2
  exit 1
}

: "${RUNNER_TEMP:?}" "${GITHUB_PATH:?}" "${GH_TOKEN:?}"
system=$(uname -s)-$(uname -m)
case $system in
Linux-x86_64) platform=linux-x86_64 ;;
Darwin-arm64) platform=macos-arm64 ;;
*) die 'only x86-64 Linux and Apple Silicon macOS are supported' ;;
esac

if [ "${1:-}" = shellcheck ] && [ "$system" = Linux-x86_64 ]; then
  shift
  version=$(shellcheck --version | awk '/^version:/ {print $2}')
  if [ -z "$version" ] || ! dpkg --compare-versions "$version" ge 0.9.0; then
    die 'the runner must provide ShellCheck 0.9.0 or newer'
  fi
  printf 'ShellCheck %s\n' "$version"
fi
if [ "$#" -ne 1 ] || [ "$1" != neovim ]; then
  die 'usage: setup.sh [shellcheck] neovim'
fi

tools=$RUNNER_TEMP/tools
mkdir -- "$tools"
asset=nvim-$platform.tar.gz
digest=$(gh api "repos/neovim/neovim/releases/tags/$neovim_version" \
  --jq ".assets[] | select(.name == \"$asset\") | .digest")
digest=${digest#sha256:}
case $digest in
'' | *[!0-9a-f]*) die "GitHub reports no SHA-256 digest for $asset" ;;
esac
[ "${#digest}" -eq 64 ] || die "GitHub reports no SHA-256 digest for $asset"
gh release download "$neovim_version" --repo "neovim/neovim" --pattern "$asset" --dir "$tools"
case $system in
Linux-*) set -- sha256sum ;;
*) set -- shasum -a 256 ;;
esac
printf '%s  %s\n' "$digest" "$tools/$asset" | "$@" --check --strict -
tar -xf "$tools/$asset" -C "$tools"
directory=$tools/nvim-$platform/bin
"$directory/nvim" --version | grep -Fx "NVIM $neovim_version" ||
  die "Neovim is not $neovim_version"
printf '%s\n' "$directory" >>"$GITHUB_PATH"
