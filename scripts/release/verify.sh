#!/bin/sh
# Verifies that HEAD is the release named by a trusted, signed, annotated tag and
# prints its channel. KEYS is an absolute path to armored OpenPGP public keys.
#
# Usage: scripts/release/verify.sh TAG KEYS
set -eu

fail() {
  printf 'error: %s\n' "$1" >&2
  exit 1
}

[ "$#" -eq 2 ] || {
  echo 'usage: verify.sh TAG KEYS' >&2; exit 2
}
tag=$1
keys=$2
root=$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd -P)

# The full version syntax is checked later. This keeps the name safe for Git.
case $tag in
*[!0-9A-Za-z.-]*) fail 'not a release tag' ;;
v[0-9]*) ;;
*) fail 'not a release tag' ;;
esac

case $keys in
/*) ;;
*) fail 'the public keys path must be absolute' ;;
esac
if [ ! -f "$keys" ] || [ -L "$keys" ] || [ ! -s "$keys" ]; then
  fail 'the public keys file is missing, empty or not a regular file'
fi
# A release must not be able to name its own signers.
key_dir=$(CDPATH='' cd -- "$(dirname -- "$keys")" && pwd -P)
case $key_dir/ in
"$root"/*) fail 'the public keys file must be outside the checkout' ;;
esac

cd -- "$root"
export GIT_NO_REPLACE_OBJECTS=1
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
-----BEGIN PGP SIGNATURE-----
'*) ;;
*) fail "$tag has no OpenPGP signature" ;;
esac

# Only the supplied public keys may authorize a release.
GNUPGHOME=$(mktemp -d)
export GNUPGHOME
trap 'rm -rf -- "$GNUPGHOME"' EXIT
trap 'exit 1' HUP INT TERM
cp -- "$keys" "$GNUPGHOME/keys.asc"
LC_ALL=C awk '
  { sub(/\r$/, "") }
  !block && /^-----BEGIN PGP PUBLIC KEY BLOCK-----$/ { block = 1; next }
  block && /^-----END PGP PUBLIC KEY BLOCK-----$/ { block = 0; keys++; next }
  /^-----/ || (!block && /[^[:space:]]/) { exit 1 }
  END { if (block || !keys) exit 1 }
' "$GNUPGHOME/keys.asc" || fail 'expected armored OpenPGP public keys'
printf '%s\n' batch no-autostart no-auto-key-retrieve no-auto-key-import >"$GNUPGHOME/gpg.conf"
gpg --import <"$GNUPGHOME/keys.asc" >/dev/null 2>&1 || fail 'cannot import OpenPGP public keys'

# Git selects the verifier by signature format. Reject expired and revoked
# signatures even if the cryptographic check reports a valid signature.
git -c gpg.openpgp.program=gpg -c gpg.x509.program=false -c gpg.ssh.program=false \
  verify-tag --raw "$object" 2>"$GNUPGHOME/status" ||
  fail "the signature of $tag is not trusted"
awk '
  $1 != "[GNUPG:]" { next }
  $2 == "GOODSIG" { good++ }
  $2 == "VALIDSIG" { valid++ }
  $2 ~ /^(EXPKEYSIG|EXPSIG|REVKEYSIG|BADSIG|ERRSIG|NO_PUBKEY|KEYEXPIRED|SIGEXPIRED|KEYREVOKED)$/ { exit 1 }
  END { if (good != 1 || valid != 1) exit 1 }
' "$GNUPGHOME/status" ||
  fail "the signature of $tag is not trusted"

git diff --quiet HEAD -- || fail 'the checkout has local changes'
version=$(git show HEAD:lua/tomori/VERSION)
[ "v$version" = "$tag" ] || fail "$tag does not match lua/tomori/VERSION"

scripts/release/channel.sh "$tag"
