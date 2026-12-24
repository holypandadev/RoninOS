#!/bin/bash
# The published RoninOS repository's index into <dir>: InRelease, checked against the repository's key, and
# Packages, checked against InRelease.
#   tools/kernel/index.sh <dir>      exit 0: done; exit 3: nothing is published there
# REPO_URL: the repository (default: the newest batch of the RoninOS releases); REPO_KEYRING: its key (tests).
set -euo pipefail
die() { echo "repository index: $*" >&2; exit 1; }
d=${1:?usage: tools/kernel/index.sh <dir>}
root=$(cd "$(dirname "$0")/../.." && pwd)
url=${REPO_URL:-https://github.com/holypandadev/RoninOS/releases/latest/download}
# only a clear "no such file" (404; 37 for a file:// one) means nothing is published
rc=0; code=$(curl -sSfL --retry 3 -o "$d/InRelease" -w '%{http_code}' "$url/InRelease" 2>"$d/err") || rc=$?
case $rc:$code in
  0:*) ;;
  22:404|37:*) echo "repository index: nothing is published at $url" >&2; exit 3 ;;
  *) die "cannot download InRelease: $(cat "$d/err")" ;;
esac
gpgv --keyring "${REPO_KEYRING:-$root/packages/roninos-archive-keyring/roninos-archive-keyring.pgp}" --output "$d/Release" "$d/InRelease" 2>/dev/null \
  || die "the repository's InRelease does not verify"
curl -sSfL --retry 3 -o "$d/Packages" "$url/Packages" || die "cannot download Packages"
want=$(awk '$3 == "Packages" && NF == 3 {print $1}' <(sed -n '/^SHA256:/,/^[A-Z]/p' "$d/Release"))
[ "$(sha256sum < "$d/Packages" | cut -c1-64)" = "$want" ] || die "Packages is not the one InRelease lists"
