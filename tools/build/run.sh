#!/bin/bash
# Run a command inside the RoninOS package build container (as root) with the repo at /src.
set -euo pipefail
root=$(cd "$(dirname "$0")" && env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE git rev-parse --show-toplevel)
base=$(cat "$root/tools/base-image")
docker build -q --build-arg BASE="$base" -t roninos-build "$root/tools/build" >/dev/null 2>&1 || docker build --build-arg BASE="$base" -t roninos-build "$root/tools/build" >&2
tty=(); [ -t 0 ] && tty=(-t)
# The git history is read-only in there: a build runs as root, and a hook or config written into it
# would run on this machine the next time git is used. A git worktree keeps its history in the main
# checkout's .git: that is mounted at the same path.
git=(); common=$(env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE git -C "$root" rev-parse --path-format=absolute --git-common-dir)
if [ "$common" = "$root/.git" ]; then git=(-v "$common:/src/.git:ro"); else git=(-v "$common:$common:ro"); fi
exec docker run --rm "${tty[@]}" --security-opt no-new-privileges -v "$root:/src" "${git[@]}" -w /src \
  -e HOST_UID="$(id -u)" -e HOST_GID="$(id -g)" roninos-build "$@"
