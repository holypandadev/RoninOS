#!/bin/bash
# The published RoninOS repository's index into <dir>: Release, checked against the repository's key, and Packages,
# checked against Release. Signed in InRelease or, when there is none, in Release.gpg, as apt reads them: InRelease is
# away for a moment every week, or until the next try when that is cut (tools/publish-apt.sh, replace_on_github).
#   tools/kernel/index.sh <dir>      exit 0: done; exit 3: nothing is published there
# REPO_URL: the repository (default: the newest batch of the RoninOS releases); REPO_KEYRING: its key (tests).
set -euo pipefail
die() { echo "repository index: $*" >&2; exit 1; }
d=${1:?usage: tools/kernel/index.sh <dir>}
root=$(cd "$(dirname "$0")/../.." && pwd)
url=${REPO_URL:-https://github.com/holypandadev/RoninOS/releases/latest/download}
keyring=${REPO_KEYRING:-$root/packages/roninos-archive-keyring/roninos-archive-keyring.pgp}
there() { # <name>: it is in <dir>; only a clear "no such file" (404; 37 for a file:// one) means it is not published
  local rc=0 code; code=$(curl -sSfL --retry 3 -o "$d/$1" -w '%{http_code}' "$url/$1" 2>"$d/err") || rc=$?
  case $rc:$code in
    0:*) ;;
    22:404|37:*) return 1 ;;
    *) die "cannot download $1: $(cat "$d/err")" ;;
  esac
}
if there InRelease; then
  gpgv --keyring "$keyring" --output "$d/Release" "$d/InRelease" 2>/dev/null || die "the repository's InRelease does not verify"
elif there Release; then
  there Release.gpg || die "the repository's Release has no signature"
  gpgv --keyring "$keyring" "$d/Release.gpg" "$d/Release" 2>/dev/null || die "the repository's Release does not verify"
else
  echo "repository index: nothing is published at $url" >&2; exit 3
fi
curl -sSfL --retry 3 -o "$d/Packages" "$url/Packages" || die "cannot download Packages"
want=$(awk '$3 == "Packages" && NF == 3 {print $1}' <(sed -n '/^SHA256:/,/^[A-Z]/p' "$d/Release"))
[ "$(sha256sum < "$d/Packages" | cut -c1-64)" = "$want" ] || die "Packages is not the one Release lists"
