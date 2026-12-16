#!/bin/bash
# Print the mirror list (one "url sha256 version" per line) of Firefox: the browser and every one of
# its language packs, at one version (the newest release when none is given), from Mozilla's own
# apt repository. RoninOS serves them from its own signed repository ([mirrorset.firefox]).
# The chain of trust: InRelease must carry a good signature from the key kept here, and only what
# that signature covers is read; each Packages index must match its sha256 there, and each .deb's
# sha256 comes from that index.
#
#   tools/firefox/make-list.sh [version] > mirror/firefox.list
#   MOZILLA_REPO, MOZILLA_KEYRING: another repository and key (tests)
# Exit 3: the repository did not answer. Exit 1: what it served cannot be trusted, or has no Firefox.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
repo=${MOZILLA_REPO:-https://packages.mozilla.org/apt}
keyring=${MOZILLA_KEYRING:-$here/mozilla-repo.gpg}
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
get() { curl -fsSL --retry 3 "$1" -o "$2" || { echo "make-list: cannot download $1" >&2; exit 3; }; }
get "$repo/dists/mozilla/InRelease" "$t/InRelease"
gpgv --keyring "$keyring" --output "$t/Release" "$t/InRelease" 2>/dev/null \
  || { echo "make-list: InRelease is not signed with Mozilla's key" >&2; exit 1; }
for a in amd64 all; do
  get "$repo/dists/mozilla/main/binary-$a/Packages" "$t/Packages-$a"
  sum=$(sha256sum "$t/Packages-$a" | cut -d' ' -f1)
  grep -qE "^ $sum +[0-9]+ main/binary-$a/Packages$" "$t/Release" \
    || { echo "make-list: the $a index does not match the signed InRelease" >&2; exit 1; }
done
python3 -I "$here/pick.py" "$t/Packages-amd64" "$t/Packages-all" "$repo" "${1:-}"
