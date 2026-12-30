#!/bin/sh
# Verifies that HEAD is the release named by a trusted, signed, annotated tag and
# prints its channel. SIGNERS is an absolute path to an SSH allowed signers file.
#
# Usage: scripts/release/verify.sh TAG SIGNERS
set -eu

fail() {
  printf 'error: %s\n' "$1" >&2
  exit 1
}

[ "$#" -eq 2 ] || {
  echo 'usage: verify.sh TAG SIGNERS' >&2; exit 2
}
tag=$1
signers=$2
root=$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd -P)

# The full version syntax is checked later. This keeps the name safe for Git.
case $tag in
*[!0-9A-Za-z.-]*) fail 'not a release tag' ;;
v[0-9]*) ;;
*) fail 'not a release tag' ;;
esac

case $signers in
/*) ;;
*) fail 'the allowed signers path must be absolute' ;;
esac
[ -f "$signers" ] && [ ! -L "$signers" ] && [ -s "$signers" ] ||
  fail 'the allowed signers file is missing, empty or not a regular file'
# A release must not be able to name its own signers.
case $(CDPATH='' cd -- "$(dirname -- "$signers")" && pwd -P)/ in
"$root"/*) fail 'the allowed signers file must be outside the checkout' ;;
esac

cd -- "$root"
object=$(git rev-parse --verify --quiet "refs/tags/$tag") || fail "tag not found: $tag"
[ "$(git cat-file -t "$object")" = tag ] || fail "$tag is not an annotated tag"
head=$(git rev-parse --verify 'HEAD^{commit}')
content=$(git cat-file tag "$object")

# The signed name prevents an old signed tag from being reused under a new name.
case $content in
"object $head
type commit
tag $tag
"*) ;;
*) fail "the tag object does not name $tag at HEAD" ;;
esac
case $content in
*'
-----BEGIN SSH SIGNATURE-----
'*) ;;
*) fail "$tag has no SSH signature" ;;
esac
# Git chooses the verifier from the tag, so the other formats are disabled.
git -c gpg.openpgp.program=false -c gpg.x509.program=false \
  -c gpg.ssh.program=ssh-keygen -c "gpg.ssh.allowedSignersFile=$signers" \
  -c gpg.minTrustLevel=fully verify-tag "$object" >&2 ||
  fail "the signature of $tag is not trusted"

git diff --quiet HEAD -- || fail 'the checkout has local changes'
version=$(git show HEAD:lua/tomori/VERSION)
[ "v$version" = "$tag" ] || fail "$tag does not match lua/tomori/VERSION"

scripts/release/channel.sh "$tag"
