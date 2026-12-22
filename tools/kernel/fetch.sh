#!/bin/bash
# Puts the RoninOS kernel packages of this tree's key (tools/kernel/key.sh) into <out>, taken from the
# published RoninOS repository, when its newest batch carries them: kernel.key there names the key they
# were built under, and each package is checked against the sha256 in the repository's signed index.
#   tools/kernel/fetch.sh <out>      exit 0: done; exit 3: not published under this key (build it)
# REPO_URL: the repository (default: the newest batch of the RoninOS releases); REPO_KEYRING: its key (tests).
set -euo pipefail
die() { echo "kernel-fetch: $*" >&2; exit 1; }
out=${1:?usage: tools/kernel/fetch.sh <out>}
root=$(cd "$(dirname "$0")/../.." && pwd)
url=${REPO_URL:-https://github.com/holypandadev/RoninOS/releases/latest/download}
key=$("$root/tools/kernel/key.sh")
w=$(mktemp -d); trap 'rm -rf "$w"' EXIT
# only a clear "no such file" (404; 37 for a file:// one) means not published: a site that does not answer says
# nothing, and taking it for "not published" builds again a kernel people already have
rc=0; code=$(curl -sSfL --retry 3 -o "$w/key" -w '%{http_code}' "$url/kernel.key" 2>"$w/err") || rc=$?
case $rc:$code in
  0:*) pub=$(cat "$w/key") ;;
  22:404|37:*) pub='' ;;
  *) die "cannot tell which kernel is published: $(cat "$w/err")" ;;
esac
[ "$pub" = "$key" ] || { echo "kernel-fetch: the published kernel is ${pub:-none}, this tree's key is $key"; exit 3; }
curl -sSfL --retry 3 -o "$w/InRelease" "$url/InRelease" || die "cannot download InRelease"
gpgv --keyring "${REPO_KEYRING:-$root/packages/roninos-archive-keyring/roninos-archive-keyring.pgp}" --output "$w/Release" "$w/InRelease" 2>/dev/null \
  || die "the repository's InRelease does not verify"
curl -sSfL --retry 3 -o "$w/Packages" "$url/Packages" || die "cannot download Packages"
want=$(awk '$3 == "Packages" && NF == 3 {print $1}' <(sed -n '/^SHA256:/,/^[A-Z]/p' "$w/Release"))
[ "$(sha256sum < "$w/Packages" | cut -c1-64)" = "$want" ] || die "Packages is not the one InRelease lists"
ver=$(awk -F' = ' '$1=="version"{gsub(/"/,"",$2); print $2; exit}' "$root/kernel/kernel.toml")
ver=$ver.$(awk -F' = ' '$1=="revision"{print $2; exit}' "$root/kernel/kernel.toml")-roninos   # as its packages are named
mkdir -p "$out"
for p in "linux-image-$ver" "linux-headers-$ver"; do
  read -r f s < <(awk -v p="$p" '$0=="Package: "p{s=1} s&&/^Filename:/{f=$2} s&&/^SHA256:/{print f, $2; exit}' "$w/Packages")
  [ -n "${f:-}" ] && [ -n "${s:-}" ] || die "the repository has no $p"
  curl -sSfL --retry 3 -o "$out/${f#./}" "$url/${f#./}" || die "cannot download $f"
  echo "$s  $out/${f#./}" | sha256sum -c --quiet - || die "$f is not the one the index lists"
done
echo "$key" > "$out/kernel.key"
echo "kernel-fetch: the published kernel of key $key"
