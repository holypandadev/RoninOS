#!/bin/bash
# Deletes old package batches: keeps the one just published and the one people had before it, so "latest"
# has a batch to go back to (tools/keep-batch-latest.sh) if the new one is taken down; when that one is not
# known, the newest other one. Never what a publish that was cut short left: a draft with part of its files,
# or a batch that was never marked latest. The one kept serves no PC:
# apt asks .../releases/latest/download/, which leads to the newest batch alone (21 Dec, a 404 while the
# older batch was still there). What a PC with an older list asks for is carried in the newest batch
# (tools/publish-apt.sh, carry_replaced). The one just published is never deleted,
# whatever its name sorts as (audit 2026-12-15: a batch named with another workflow's run counter
# sorted lowest and was deleted right after it was published). With no other batch there is nothing to
# delete, and that is no failure (a first batch).
#
#   tools/prune-batches.sh <owner/repo> <tag just published> [<tag that was latest before it>]
set -euo pipefail
repo=${1:?owner/repo} keep=${2:?tag just published} back=${3:-}
batches() { # [gh's options]: every batch but the one just published, oldest first
  gh release list -R "$repo" --limit 200 "$@" --json tagName -q '.[].tagName' \
    | { grep -E '^batch-[0-9]{8}-[0-9]+$' || true; } | { grep -vxF "$keep" || true; } | sort -t- -k2,2n -k3,3n
}
every=$(batches); published=$(batches --exclude-drafts)
is_published() { grep -qxF -- "$1" <<<"$published"; }
# (told which one: kept even if the list without drafts came back empty)
[ -n "$back" ] && grep -qxF -- "$back" <<<"$every" || back=$(tail -n 1 <<<"$published")
while read -r old; do
  [ -n "$old" ] && [ "$old" != "$back" ] || continue
  # a draft has no tag yet to clean up
  if is_published "$old"; then gh release delete "$old" -R "$repo" --yes --cleanup-tag
  else gh release delete "$old" -R "$repo" --yes; fi
done <<<"$every"
