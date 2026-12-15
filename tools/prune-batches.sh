#!/bin/bash
# Deletes old package batches: keeps the one just published and the newest other one (a PC that read
# the index a moment before the switch still finds its files). The one just published is never deleted,
# whatever its name sorts as (audit 2026-12-15: a batch named with another workflow's run counter
# sorted lowest and was deleted right after it was published). With no other batch there is nothing to
# delete, and that is no failure (a first batch).
#
#   tools/prune-batches.sh <owner/repo> <tag just published>
set -euo pipefail
repo=${1:?owner/repo} keep=${2:?tag just published}
gh release list -R "$repo" --limit 200 --json tagName -q '.[].tagName' \
  | { grep -E '^batch-[0-9]{8}-[0-9]+$' || true; } | { grep -vxF "$keep" || true; } \
  | sort -t- -k2,2n -k3,3n | head -n -1 \
  | while read -r old; do gh release delete "$old" -R "$repo" --yes --cleanup-tag; done
