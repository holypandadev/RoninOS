#!/bin/bash
# Copy every upstream .deb listed under [mirror.<name>] or in a [mirrorset.<name>] list in
# versions.toml (or $VERSIONS_FILE)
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

python3 - "$versions" "$root" <<'EOF' |
import sys, tomllib
import os
data = tomllib.load(open(sys.argv[1], "rb"))
for name, e in data.get("mirror", {}).items():
    print(name, e["url"], e["sha256"], sep="\t")
# [mirrorset.<name>]: many .debs (e.g. one Nvidia driver branch), "url sha256 [anything]" per line of `list`
for name, e in data.get("mirrorset", {}).items():
    path = e["list"] if os.path.isabs(e["list"]) else os.path.join(sys.argv[2], e["list"])
    for line in open(path):
        if line.strip() and not line.startswith("#"):
            url, sha = line.split()[:2]
            print(name, url, sha, sep="\t")
EOF
while IFS=$'\t' read -r name url sum; do
  f="$tmp/${url##*/}"
  "$root/tools/fetch-pinned" "$url" "$f" || die "cannot download $url"
  echo "$sum  $f" | sha256sum -c --quiet - >/dev/null 2>&1 || die "checksum mismatch for $name ($url)"
  mv "$f" "$out/"
  echo "${url##*/}"
done
