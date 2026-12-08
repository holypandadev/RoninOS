#!/bin/bash
# Run a command inside the RoninOS dev container with the repo mounted at /src.
set -euo pipefail
root=$(git -C "$(dirname "$0")" rev-parse --show-toplevel)
docker build -q -t roninos-dev "$root/tools/dev" >/dev/null 2>&1 || docker build -t roninos-dev "$root/tools/dev" >&2
priv=()
[ -d "$HOME/.config/roninos" ] && priv=(-v "$HOME/.config/roninos:/private:ro")
extra=()
for m in ${EXTRA_MOUNTS:-}; do extra+=(-v "$m:ro"); done
exec docker run --rm --user "$(id -u):$(id -g)" -v "$root:/src" "${priv[@]}" "${extra[@]}" -w /src -e HOME=/tmp roninos-dev "$@"
