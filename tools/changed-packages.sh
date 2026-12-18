#!/bin/bash
# The packages a pull request changes, for RONINOS_REPRO_CHECK (tools/build-package.sh builds those
# twice and compares the files): those whose folder under packages/ changed, and those whose
# versions.toml entry changed, since <base>. "all" when a build tool changed (it may change any
# package's files) or when <base> cannot be read: never none by mistake.
#   tools/changed-packages.sh <base commit>
set -uo pipefail
base=${1:?base commit}
cd "$(git -C "$(dirname "$0")" rev-parse --show-toplevel)" || { echo all; exit 0; }
files=$(git diff --name-only "$base" HEAD 2>/dev/null) || { echo all; exit 0; }
if grep -qxE 'tools/build-package\.sh|tools/build/Dockerfile|tools/build/refused-backports|tools/fetch-pinned|tools/base-image' <<<"$files"; then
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
for kind, entries in new.items():
    if isinstance(entries, dict):
        for name, e in entries.items():
            if old.get(kind, {}).get(name) != e:
                print(name)' "$old" versions.toml
  fi
} | sort -u | paste -sd ' ' -
