#!/bin/bash
# Copy every upstream .deb listed under [mirror.<name>] in versions.toml (or $VERSIONS_FILE)
# into the output directory, unchanged, after checking its sha256.
#
#   tools/mirror.sh [--out DIR]     (default DIR: out/debs)
set -euo pipefail

die() { echo "mirror: $*" >&2; exit 1; }
out=out/debs
case ${1:-} in
  --out) [ $# -eq 2 ] || die "usage: $0 [--out DIR]"; out=$2 ;;
  "") ;;
  *) die "usage: $0 [--out DIR]" ;;
esac
root=$(git -C "$(dirname "$0")" rev-parse --show-toplevel)
versions=${VERSIONS_FILE:-$root/versions.toml}
mkdir -p "$out"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT

python3 - "$versions" <<'EOF' |
import sys, tomllib
for name, e in tomllib.load(open(sys.argv[1], "rb")).get("mirror", {}).items():
    print(name, e["url"], e["sha256"], sep="\t")
EOF
while IFS=$'\t' read -r name url sum; do
  f="$tmp/${url##*/}"
  curl -fsSL "$url" -o "$f" || die "cannot download $url"
  echo "$sum  $f" | sha256sum -c --quiet - >/dev/null 2>&1 || die "checksum mismatch for $name ($url)"
  mv "$f" "$out/"
  echo "${url##*/}"
done
