#!/bin/bash
# Run a command inside the RoninOS package build container (as root) with the repo at /src.
set -euo pipefail
root=$(git -C "$(dirname "$0")" rev-parse --show-toplevel)
docker build -q -t roninos-build "$root/tools/build" >/dev/null 2>&1 || docker build -t roninos-build "$root/tools/build" >&2
tty=(); [ -t 0 ] && tty=(-t)
exec docker run --rm "${tty[@]}" -v "$root:/src" -w /src -e HOST_UID="$(id -u)" -e HOST_GID="$(id -g)" roninos-build "$@"
