#!/bin/bash
# Every RoninOS PC reads its updates from https://github.com/<repo>/releases/latest/download/, so
# the release GitHub calls "latest" must be a package batch. If another release took it (an ISO
# published without --latest=false, say), give it back to the newest batch.
#
#   tools/keep-batch-latest.sh <owner/repo>      (run by .github/workflows/keep-latest.yml)
set -euo pipefail
repo=${1:?owner/repo}
# One answer for both questions. GitHub not answering says nothing: taken for "no latest", the newest batch by name
# would get it, which may be one no PC has read, or one still going up (a draft)
said=$(gh release list -R "$repo" --limit 200 --json tagName,isLatest,isDraft -q '.[] | "\(.tagName) \(.isLatest) \(.isDraft)"') \
  || { echo "keep-batch-latest: GitHub did not say what is out: nothing was changed" >&2; exit 1; }
latest=$(awk '$2 == "true" {print $1}' <<<"$said")
[[ $latest =~ ^batch-[0-9]{8}-[0-9]+$ ]] && { echo "latest is $latest"; exit 0; }
newest=$(awk '$1 ~ /^batch-[0-9]+-[0-9]+$/ && $3 == "false" {print $1}' <<<"$said" | sort -t- -k2,2n -k3,3n | tail -n 1)
[ -n "$newest" ] || { echo "keep-batch-latest: no package batch to mark latest" >&2; exit 1; }
gh release edit "$newest" -R "$repo" --latest
echo "latest was ${latest:-nothing}; now $newest"
