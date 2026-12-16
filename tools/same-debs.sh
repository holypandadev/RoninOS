#!/bin/bash
# Before a batch is signed: every package in it must be, byte for byte, the one the package tests ran
# on (CI's packages job builds them apart from the ISO's debs job; audit 9, 16 Dec).
#   tools/same-debs.sh <packages to publish> <packages the tests ran on>
set -euo pipefail
pub=$1 tested=$2
shopt -s nullglob
debs=("$pub"/*.deb)
[ ${#debs[@]} -gt 0 ] || { echo "same-debs: no package in $pub" >&2; exit 1; }
bad=0
for f in "${debs[@]}"; do
  n=${f##*/}
  if [ ! -f "$tested/$n" ]; then
    echo "same-debs: $n was not among the packages the tests ran on" >&2; bad=1
  elif ! cmp -s "$f" "$tested/$n"; then
    echo "same-debs: $n differs from the one the tests ran on" >&2; bad=1
  fi
done
[ "$bad" = 0 ] || { echo "same-debs: not published: these are not the tested packages" >&2; exit 1; }
echo "same-debs: all ${#debs[@]} packages are the ones the tests ran on"
