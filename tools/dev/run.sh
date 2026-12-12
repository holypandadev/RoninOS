#!/bin/bash
# Run a command inside the RoninOS dev container with the repo mounted at /src.
set -euo pipefail
# A git hook sets GIT_DIR; ask git about this script's checkout without it.
root=$(cd "$(dirname "$0")" && env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE git rev-parse --show-toplevel)
base=$(cat "$root/tools/base-image")
docker build -q --build-arg BASE="$base" -t roninos-dev "$root/tools/dev" >/dev/null 2>&1 || docker build --build-arg BASE="$base" -t roninos-dev "$root/tools/dev" >&2
priv=()
[ -d "$HOME/.config/roninos" ] && priv=(-v "$HOME/.config/roninos:/private:ro")
extra=()
for m in ${EXTRA_MOUNTS:-}; do extra+=(-v "$m:ro"); done
# A git worktree keeps its history in the main checkout's .git: mount that too, at the same path.
common=$(env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE git -C "$root" rev-parse --path-format=absolute --git-common-dir)
[ "$common" = "$root/.git" ] || extra+=(-v "$common:$common")
exec docker run --rm --user "$(id -u):$(id -g)" -v "$root:/src" "${priv[@]}" "${extra[@]}" -w /src -e HOME=/tmp roninos-dev "$@"
