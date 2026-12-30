#!/bin/sh
# Tests scripts/release and scripts/deploy offline. git, gpg and gh are fakes, so no
# repository, key, credential or network is used. The fake git records how the
# signature is verified; it does not prove that Git accepts a real signature.
set -eu

root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
NVIM_BIN=$(command -v "${NVIM_BIN:-nvim}")
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
trap 'exit 1' HUP INT TERM

mkdir "$scratch/bin" "$scratch/home" "$scratch/dist #1"
dist="$scratch/dist #1"
signers=$scratch/signers
FAKE=$scratch
GITHUB_REPOSITORY=example/repository
HOME=$scratch/home
PATH=$scratch/bin:/usr/bin:/bin
export NVIM_BIN FAKE GITHUB_REPOSITORY HOME PATH
unset GH_TOKEN GITHUB_TOKEN GH_REPO

cat >"$scratch/bin/git" <<'EOF'
#!/bin/sh
[ "$1" != -C ] || shift 2
case "$*" in
  'rev-parse --is-shallow-repository') cat "$FAKE/shallow" ;;
  'tag --list v*') cat "$FAKE/tags" ;;
  'rev-parse --verify --quiet refs/tags/'*) grep -qxF "${4#refs/tags/}" "$FAKE/tags" && echo tag-object ;;
  'cat-file -t tag-object') cat "$FAKE/type" ;;
  'rev-parse --verify HEAD^{commit}') echo head-commit ;;
  'cat-file tag tag-object') cat "$FAKE/object" ;;
  *' verify-tag --raw tag-object')
    [ -f "$GNUPGHOME/imported" ] || exit 1
    printf '%s\n' "$@" >"$FAKE/verify.log"
    cat "$FAKE/status" >&2
    [ ! -e "$FAKE/untrusted" ] ;;
  'diff --quiet HEAD --') [ ! -e "$FAKE/dirty" ] ;;
  'show HEAD:lua/tomori/VERSION') cat "$FAKE/version" ;;
  *) printf 'unexpected git command: %s\n' "$*" >&2; exit 99 ;;
esac
EOF
cat >"$scratch/bin/gpg" <<'EOF'
#!/bin/sh
[ -d "$GNUPGHOME" ] || exit 1
[ ! -e "$GNUPGHOME/imported" ] || exit 1
case " $* " in
  *' --import '*) cmp -s "$FAKE/signers" - || exit 1 ;;
  *) exit 1 ;;
esac
[ ! -e "$FAKE/bad-key" ] || exit 1
: >"$GNUPGHOME/imported"
EOF
cat >"$scratch/bin/gh" <<'EOF'
#!/bin/sh
printf '%s\n' "$@" >"$FAKE/gh.log"
EOF
chmod +x "$scratch/bin/git" "$scratch/bin/gh" "$scratch/bin/gpg"

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  sed 's/^/  | /' "$scratch/output" "$scratch/error" >&2
  exit 1
}

# Describes a valid release of the tag. Further arguments are other tags.
release() {
  tag=$1
  rm -f "$scratch/untrusted" "$scratch/dirty" "$scratch/verify.log" "$scratch/gh.log"
  echo false >"$scratch/shallow"
  echo tag >"$scratch/type"
  printf '%s\n' "$@" >"$scratch/tags"
  printf '%s\n' "${tag#v}" >"$scratch/version"
  printf '%s\n' '-----BEGIN PGP PUBLIC KEY BLOCK-----' 'placeholder' '-----END PGP PUBLIC KEY BLOCK-----' >"$signers"
  printf '%s\n' '[GNUPG:] GOODSIG placeholder' '[GNUPG:] VALIDSIG placeholder' >"$scratch/status"
  printf '%s\n' 'object head-commit' 'type commit' "tag $tag" 'tagger T <t@example.invalid> 0 +0000' '' \
    'Release' '-----BEGIN PGP SIGNATURE-----' 'placeholder' '-----END PGP SIGNATURE-----' >"$scratch/object"
  rm -f "$dist/install.sh" "$dist/install.sh.sha256"
  printf '#!/bin/sh\necho installer\n' >"$dist/install.sh"
  (cd -- "$dist" && sha256sum install.sh >install.sh.sha256)
}

run() {
  script=$1
  shift
  "$root/scripts/$script.sh" "$@" >"$scratch/output" 2>"$scratch/error"
}

accepts() {
  run "$@" || fail "refused: $*"
}

# The expected message proves that the intended check refused the input.
refuses() {
  message=$1
  shift
  ! run "$@" || fail "accepted: $*"
  grep -qF -- "$message" "$scratch/error" || fail "expected \"$message\": $*"
  [ ! -e "$scratch/gh.log" ] || fail "gh was called: $*"
}

prints() {
  accepts release/verify "$tag" "$signers"
  [ "$(cat "$scratch/output")" = "$1" ] || fail "$tag is not $1"
}

# Channels and downgrades
release v1.10.0 v1.9.0 v2.0.0-rc.1 v3 vendor
prints stable
for option in gpg.openpgp.program=gpg gpg.x509.program=false gpg.ssh.program=false; do
  grep -qxF -- "$option" "$scratch/verify.log" || fail "verify-tag lacks $option"
done
for stage in alpha beta.2 rc.1 preview; do
  release "v1.0.0-$stage" v2.0.0
  prints preview
done
release v1.0.0-snapshot.1
prints snapshot
release v1.0.0-nightly
refuses 'no release channel' release/verify "$tag" "$signers"
release v1.9.0 v1.10.0
refuses 'older than the stable release v1.10.0' release/verify "$tag" "$signers"
refuses 'older than the stable release v1.10.0' release/publish "$tag" stable "$dist"
refuses 'older than the stable release v1.10.0' deploy/pages "$tag" stable "$dist" "$scratch/site"

# Tag verification
release v1.0.0
refuses 'usage:' release/verify "$tag"
refuses 'tag not found' release/verify v1.0.1 "$signers"
for bad in '' 1.0.0 --help 'v1.0.0;id' 'v1.0.0
v2.0.0' 'v1/../x'; do
  refuses 'not a release tag' release/verify "$bad" "$signers"
done
release v1.0
refuses 'not a release tag' release/verify "$tag" "$signers"
release v1.0.0
echo commit >"$scratch/type"
refuses 'not an annotated tag' release/verify "$tag" "$signers"
release v1.0.0
sed -i 's/^tag .*/tag v0.9.0/' "$scratch/object"
refuses 'does not name v1.0.0 at HEAD' release/verify "$tag" "$signers"
release v1.0.0
sed -i 's/^object .*/object other-commit/' "$scratch/object"
refuses 'does not name v1.0.0 at HEAD' release/verify "$tag" "$signers"
release v1.0.0
sed -i '/PGP SIGNATURE/d' "$scratch/object"
refuses 'no OpenPGP signature' release/verify "$tag" "$signers"
release v1.0.0
sed -i 's/PGP SIGNATURE/SSH SIGNATURE/g' "$scratch/object"
refuses 'no OpenPGP signature' release/verify "$tag" "$signers"
release v1.0.0
for result in EXPKEYSIG EXPSIG REVKEYSIG BADSIG ERRSIG NO_PUBKEY; do
  printf '[GNUPG:] %s placeholder\n[GNUPG:] VALIDSIG placeholder\n' "$result" >"$scratch/status"
  refuses 'is not trusted' release/verify "$tag" "$signers"
done
: >"$scratch/status"
refuses 'is not trusted' release/verify "$tag" "$signers"
release v1.0.0
: >"$scratch/untrusted"
refuses 'is not trusted' release/verify "$tag" "$signers"
release v1.0.0
: >"$scratch/dirty"
refuses 'local changes' release/verify "$tag" "$signers"
release v1.0.0
echo 1.0.1 >"$scratch/version"
refuses 'does not match lua/tomori/VERSION' release/verify "$tag" "$signers"
release v1.0.0
echo true >"$scratch/shallow"
refuses 'full checkout' release/verify "$tag" "$signers"

# OpenPGP trust anchors
release v1.0.0
refuses 'must be absolute' release/verify "$tag" signers
refuses 'outside the checkout' release/verify "$tag" "$root/lua/tomori/VERSION"
ln -s "$signers" "$scratch/link"
refuses 'not a regular file' release/verify "$tag" "$scratch/link"
: >"$signers"
refuses 'empty' release/verify "$tag" "$signers"
echo 'ssh-ed25519 placeholder' >"$signers"
refuses 'armored OpenPGP public keys' release/verify "$tag" "$signers"
release v1.0.0
: >"$scratch/bad-key"
refuses 'cannot import' release/verify "$tag" "$signers"
rm "$scratch/bad-key"

# Artifacts
release v1.0.0
refuses 'belongs to the stable channel' release/publish "$tag" preview "$dist"
echo 'echo changed' >>"$dist/install.sh"
refuses 'does not match install.sh.sha256' release/publish "$tag" stable "$dist"
refuses 'does not match install.sh.sha256' deploy/pages "$tag" stable "$dist" "$scratch/site"
[ ! -e "$scratch/site" ] || fail 'a site was made from a changed installer'
release v1.0.0
sed -i 's/install.sh/..\/signers/' "$dist/install.sh.sha256"
refuses 'does not match install.sh.sha256' release/publish "$tag" stable "$dist"
release v1.0.0
(cd -- "$dist" && sha256sum "$signers" >>install.sh.sha256)
refuses 'does not match install.sh.sha256' release/publish "$tag" stable "$dist"
release v1.0.0
rm "$dist/install.sh"
ln -s "$signers" "$dist/install.sh"
refuses 'not a regular file' release/publish "$tag" stable "$dist"
release v1.0.0
rm "$dist/install.sh.sha256"
refuses 'install.sh.sha256 is missing' release/publish "$tag" stable "$dist"

# Publication
published() {
  accepts release/publish "$tag" "$1" "$dist"
  shift
  printf '%s\n' release create "$tag" install.sh install.sh.sha256 --repo example/repository \
    --verify-tag --title "$tag" --generate-notes "$@" | cmp -s - "$scratch/gh.log" ||
    fail "wrong gh arguments for $tag"
}
release v1.0.0
published stable --latest
release v1.0.0-rc.1
published preview --prerelease --latest=false
release v1.0.0-snapshot
published snapshot --prerelease --latest=false

# Deployment
release v1.0.0-rc.1
refuses 'only stable' deploy/pages "$tag" preview "$dist" "$scratch/site"
refuses 'belongs to the preview channel' deploy/pages "$tag" stable "$dist" "$scratch/site"
release v1.0.0
accepts deploy/pages "$tag" stable "$dist" "$scratch/site"
[ "$(cd -- "$scratch/site" && find . -type f | LC_ALL=C sort | tr '\n' ' ')" = \
  './.nojekyll ./CNAME ./install.sh ./install.sh.sha256 ' ] || fail 'wrong site files'
cmp -s "$dist/install.sh" "$scratch/site/install.sh" || fail 'the site has another installer'
[ "$(cat "$scratch/site/CNAME")" = neovim.tomori.dev ] || fail 'wrong domain'
echo keep >"$scratch/site/marker"
refuses 'site' deploy/pages "$tag" stable "$dist" "$scratch/site"
[ -e "$scratch/site/marker" ] || fail 'an existing site was removed'

echo 'ok - release and deployment scripts'
