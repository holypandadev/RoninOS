#!/bin/bash
# Two builds of the RoninOS kernel are the same files, byte for byte; if not, which files inside differ.
#   tools/kernel/same.sh <dir> <dir>
set -euo pipefail
a=$1 b=$2
cat "$a/SHA256SUMS"
if cmp "$a/SHA256SUMS" "$b/SHA256SUMS" && (cd "$a" && sha256sum --quiet -c SHA256SUMS) && (cd "$b" && sha256sum --quiet -c SHA256SUMS); then
  echo "the same, byte for byte"; exit 0
fi
diff "$a/SHA256SUMS" "$b/SHA256SUMS" || true
x=$(mktemp -d)
for d in "$a"/*.deb; do
  n=${d##*/}; [ -f "$b/$n" ] || { echo "== $n: only in $a"; continue; }
  cmp -s "$d" "$b/$n" && continue
  dpkg-deb -R "$d" "$x/a"; dpkg-deb -R "$b/$n" "$x/b"
  echo "== $n: files that differ"
  diff <(cd "$x/a" && find . -type f -exec sha256sum {} + | sort -k2) <(cd "$x/b" && find . -type f -exec sha256sum {} + | sort -k2) | grep '^[<>]' | head -n 80 || true
  rm -rf "$x/a" "$x/b"
done
exit 1
