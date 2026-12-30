#!/bin/sh
# Stop when the tag is no longer the object that verify_tag.sh accepted. A job
# can wait days for approval, and the tag could be moved in the meantime.
#
# Usage: check_tag.sh TAG_OBJECT
set -eu

die() {
  printf 'check_tag.sh: %s\n' "$1" >&2
  exit 1
}

if [ "$#" -ne 1 ] || [ -z "$1" ]; then
  die 'usage: check_tag.sh TAG_OBJECT'
fi
tag=refs/tags/$GITHUB_REF_NAME
[ "$(git rev-parse --verify "$tag")" = "$1" ] || die "$GITHUB_REF_NAME changed after verification"
[ "$(git rev-parse --verify HEAD)" = "$(git rev-parse --verify "$tag^{commit}")" ] ||
  die "the checkout is not $GITHUB_REF_NAME"
