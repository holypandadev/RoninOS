#!/bin/bash
# Build every package under packages/ into out/debs (inside the build container).
set -euo pipefail
cd "$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"
for d in packages/*/; do
  echo "== ${d%/}"
  tools/build-package.sh "${d%/}" --out out/debs
done
echo "== mirrored packages"
tools/mirror.sh --out out/debs
