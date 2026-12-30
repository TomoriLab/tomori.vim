#!/bin/sh
# Build dist/install.sh, the public single-file installer, and its SHA-256 file.
# It is a different program from install.sh in the checkout, which it contains.
# The same sources and tools always produce the same bytes. Nothing is downloaded.
# This maintainer tool needs GNU tar, gzip, coreutils, sed and find.
set -eu
unset CDPATH TAR_OPTIONS GZIP POSIXLY_CORRECT
export LC_ALL=C

die() {
  printf 'build.sh: %s\n' "$1" >&2
  exit "${2:-1}"
}

[ "$#" -le 1 ] || die 'usage: sh scripts/installer/build.sh [OUTPUT_DIRECTORY]' 2
case ${1-} in
-*) die 'usage: sh scripts/installer/build.sh [OUTPUT_DIRECTORY]' 2 ;;
esac

root=$(cd -P -- "$(dirname -- "$0")/../.." && pwd -P)
output=$(realpath -m -- "${1:-"$root/dist"}")

# The output has the same name as the install.sh of a checkout and must never
# replace one, so only an earlier output of this script can be overwritten.
case $output/ in
"$root"/dist/*) ;;
"$root"/*) die "inside the checkout, only dist can hold the output: $output" ;;
esac
target=$output/install.sh
if [ -L "$target" ] || [ -e "$target" ]; then
  if [ -L "$target" ] || [ ! -f "$target" ] || ! grep -q "^payload_sha256='" "$target"; then
    die "refusing to replace a file that this script did not build: $target"
  fi
fi
mkdir -p -- "$output"
cd -- "$root"

work=$(mktemp -d "$output/.build-installer.XXXXXX")
trap 'rm -rf -- "$work"' EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

# Setup asks for acceptance only of the documents it finds, so a public installer
# without them would silently skip that step.
required='LICENSE installer/legal/TERMS.md installer/legal/TERMS.ko.md
install.sh init.lua bin/tomorivictl installer/agreements.lua
installer/dependencies.sh installer/manager.lua installer/semver.lua
installer/provision.sh installer/toolchain.lua installer/tui.lua
installer/agent.sh installer/enable.lua installer/update.lua
lua/tomori/VERSION lua/tomori/init.lua'

# A link could pull a file from outside the repository into a public download.
links=$(find bin installer lua -type l)
[ -z "$links" ] || die "symbolic links are not packaged: $links"
unsafe=$(find lua/tomori -name '*[!A-Za-z0-9_.-]*')
[ -z "$unsafe" ] || die "unsupported file name: $unsafe"

{
  for path in $required; do
    if [ -L "$path" ]; then
      die "symbolic links are not packaged: $path"
    elif [ ! -f "$path" ]; then
      die "missing file: $path"
    fi
    # Whitespace alone counts as empty.
    grep -q '[^[:space:]]' "$path" || die "empty file: $path"
    printf '%s\n' "$path"
  done
  # Hidden files and directories are editor or tool state.
  find lua/tomori -name '.*' -prune -o -type f \
    \( -name '*.lua' -o -name '*.sh' -o -name '*.ts' \) -print
} >"$work/unsorted"
sort -u "$work/unsorted" >"$work/files"

# A new kind of runtime file must be allowed above, so its absence is reported.
find bin installer lua ! -type d | sort | comm -23 - "$work/files" |
  sed 's/^/build.sh: warning: not packaged: /' >&2

# The copies have fixed modes, whatever the checkout and umask are.
mkdir "$work/source"
while IFS= read -r path; do
  case $path in
  install.sh | bin/tomorivictl) mode=755 ;;
  *) mode=644 ;;
  esac
  install -D -m "$mode" -- "$path" "$work/source/$path"
done <"$work/files"

# The installer compares its unpacked files with this list, which omits itself.
(cd -- "$work/source" && find . -type f -exec sha256sum {} +) >"$work/unsorted"
sort "$work/unsorted" >"$work/source/SHA256SUMS"
chmod 644 "$work/source/SHA256SUMS"
echo SHA256SUMS >>"$work/files"

tar --create --file="$work/payload.tar" --directory="$work/source" --format=ustar \
  --owner=0 --group=0 --numeric-owner --mtime='2000-01-01 00:00:00 UTC' \
  --no-recursion --verbatim-files-from --files-from="$work/files"
gzip -n -9 "$work/payload.tar"
base64 "$work/payload.tar.gz" >"$work/payload"
digest=$(sha256sum <"$work/payload.tar.gz")
digest=${digest%% *}

sed -e "s/@PAYLOAD_SHA256@/$digest/" \
  -e '/^@PAYLOAD_BASE64@$/{
r /dev/stdin
d
}' scripts/installer/install.sh.in <"$work/payload" >"$work/install.sh"
sh -n "$work/install.sh"
(cd -- "$work" && sha256sum install.sh >install.sh.sha256)
chmod 755 "$work/install.sh"
chmod 644 "$work/install.sh.sha256"

mv -fT -- "$work/install.sh" "$output/install.sh"
mv -fT -- "$work/install.sh.sha256" "$output/install.sh.sha256"
printf 'Built %s\n' "$output/install.sh"
