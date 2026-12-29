#!/bin/bash
# select-packages.sh FROM TO: copies to TO the packages of packages-under-test.txt, exactly one of each, and writes
# their sums to TO/list.txt
set -euo pipefail
from=${1:?} to=${2:?} names=$(cd "$(dirname "$0")" && pwd)/packages-under-test.txt
mkdir -p "$to"
while read -r name; do
  mapfile -t found < <(find "$from" -name "${name}_*.deb")
  [ "${#found[@]}" = 1 ] || { echo "$name: ${#found[@]} packages, not one"; exit 1; }
  cp "${found[0]}" "$to/"
done < "$names"
cd "$to" && sha256sum -- *.deb | tee list.txt
