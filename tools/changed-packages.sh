#!/bin/bash
# The packages a pull request changes, for RONINOS_REPRO_CHECK (tools/build-package.sh builds those
# twice and compares the files): those whose folder under packages/ changed, and those whose
# versions.toml entry changed, since <base>. "all" when a build tool changed (it may change any
# package's files) or when <base> cannot be read: never none by mistake.
#   tools/changed-packages.sh <base commit>
set -uo pipefail
base=${1:?base commit}
cd "$(git -C "$(dirname "$0")" rev-parse --show-toplevel)" || { echo all; exit 0; }
# both sides of a move (--no-renames lists the old path and the new one), and every path as it is:
# -z, so git does not quote one with non-ASCII characters ("packages/b/caf\303\251")
files=$(git diff --no-renames --name-only -z "$base" HEAD 2>/dev/null | tr '\0' '\n'; exit "${PIPESTATUS[0]}") \
  || { echo all; exit 0; }
if grep -qxE 'tools/build-package\.sh|tools/build/.*|tools/fetch-pinned|tools/base-image|tools/pull-base' <<<"$files"; then
  echo all; exit 0
fi
old=$(mktemp); trap 'rm -f "$old"' EXIT
{
  sed -n 's|^packages/\([^/]*\)/.*|\1|p' <<<"$files"
  if grep -qx versions.toml <<<"$files"; then
    git show "$base:versions.toml" > "$old" 2>/dev/null || : > "$old"
    python3 -I -c '
import sys, tomllib
old, new = (tomllib.load(open(f, "rb")) for f in sys.argv[1:3])
# added, changed or removed
for kind in set(old) | set(new):
    o, n = old.get(kind, {}), new.get(kind, {})
    if isinstance(o, dict) and isinstance(n, dict):
        for name in set(o) | set(n):
            if o.get(name) != n.get(name):
                print(name)' "$old" versions.toml
  fi
} | sort -u | paste -sd ' ' -
