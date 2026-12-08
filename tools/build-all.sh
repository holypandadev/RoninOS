#!/bin/bash
# Build every package under packages/ into out/debs (inside the build container).
# [deb.*] packages from versions.toml come first, in file order, since others build against them.
set -euo pipefail
cd "$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"
mapfile -t first < <(python3 -c 'import tomllib; print("\n".join(tomllib.load(open("versions.toml","rb")).get("deb", {})))')
order=()
for n in "${first[@]}"; do [ -n "$n" ] && order+=("packages/$n"); done
for d in packages/*/; do
  d=${d%/}; [[ " ${order[*]} " == *" $d "* ]] || order+=("$d")
done
for d in "${order[@]}"; do
  echo "== $d"
  tools/build-package.sh "$d" --out out/debs
done
echo "== mirrored packages"
tools/mirror.sh --out out/debs
