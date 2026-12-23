#!/bin/bash
# Every RoninOS PC reads its updates from https://github.com/<repo>/releases/latest/download/, so
# the release GitHub calls "latest" must be a package batch. If another release took it (an ISO
# published without --latest=false, say), give it back to the newest batch.
#
#   tools/keep-batch-latest.sh <owner/repo>      (run by .github/workflows/keep-latest.yml)
set -euo pipefail
repo=${1:?owner/repo}
latest=$(gh release view -R "$repo" --json tagName -q .tagName 2>/dev/null || true)
[[ $latest =~ ^batch-[0-9]{8}-[0-9]+$ ]] && { echo "latest is $latest"; exit 0; }
# (not a draft: a publish that was cut short left it, with part of its files)
newest=$(gh release list -R "$repo" --limit 200 --exclude-drafts --json tagName -q '.[].tagName' \
  | grep -E '^batch-[0-9]{8}-[0-9]+$' | sort -t- -k2,2n -k3,3n | tail -n 1)
[ -n "$newest" ] || { echo "keep-batch-latest: no package batch to mark latest" >&2; exit 1; }
gh release edit "$newest" -R "$repo" --latest
echo "latest was ${latest:-nothing}; now $newest"
