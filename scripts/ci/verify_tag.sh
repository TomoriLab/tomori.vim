#!/bin/sh
# Verify the signed tag that the release workflow was started on. Writes the
# step outputs "channel" and "tag_object".
#
# TOMORI_GPG_PUBLIC_KEYS holds armored OpenPGP public keys.
# DEPLOY_PAGES is "true" when the website was requested.
set -eu

die() {
  printf 'verify_tag.sh: %s\n' "$1" >&2
  exit 1
}

[ "${GITHUB_REF_TYPE:-}" = tag ] || die 'start the release workflow on a v* tag, not on a branch'
[ -n "${TOMORI_GPG_PUBLIC_KEYS:-}" ] ||
  die 'the repository variable TOMORI_GPG_PUBLIC_KEYS is not set'

head=$(git rev-parse --verify HEAD)
[ "$head" = "$(git rev-parse --verify "$GITHUB_SHA^{commit}")" ] ||
  die 'the checkout is not the commit of this workflow run'

keys=$(mktemp "$RUNNER_TEMP/release-keys.XXXXXXXX")
trap 'rm -f -- "$keys"' EXIT
trap 'exit 1' HUP INT TERM
printf '%s\n' "$TOMORI_GPG_PUBLIC_KEYS" >"$keys"
channel=$(sh scripts/release/verify.sh "$GITHUB_REF_NAME" "$keys")
case $channel in
stable) ;;
preview | snapshot)
  # Rejected here, because a later failure would follow a published release.
  [ "${DEPLOY_PAGES:-}" != true ] || die "the website serves stable releases only, not $channel"
  ;;
*) die 'scripts/release/verify.sh returned an unknown channel' ;;
esac

tag_object=$(git rev-parse --verify "refs/tags/$GITHUB_REF_NAME")
printf 'channel=%s\ntag_object=%s\n' "$channel" "$tag_object" >>"$GITHUB_OUTPUT"
printf 'Verified %s (%s) at %s\n' "$GITHUB_REF_NAME" "$channel" "$head"
