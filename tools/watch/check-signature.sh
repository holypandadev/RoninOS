#!/bin/bash
# Every RoninOS PC trusts the published package index only until its Valid-Until (30 days after it
# was signed); the resign-apt workflow signs it again every week. If that stopped, every PC would see
# "Release expired" when the date passes: with under 14 days left, an issue says so in time.
#   tools/watch/check-signature.sh <owner/repo>     (gh needs GH_TOKEN)
set -euo pipefail
repo=${1:?owner/repo}
until=$(curl -fsSL "https://github.com/$repo/releases/latest/download/InRelease" | sed -n 's/^Valid-Until: //p')
[ -n "$until" ] || { echo "check-signature: the published index has no Valid-Until" >&2; exit 1; }
left=$(( ($(date -u -d "$until" +%s) - $(date -u +%s)) / 86400 ))
echo "the published packages' signature is valid until $until ($left days)"
[ "$left" -lt 14 ] || exit 0
body="The published package index is valid until $until, $left days from now. The weekly Re-sign packages workflow should have signed it again; after that date every RoninOS PC refuses its updates (\"Release expired\"). Run Re-sign packages by hand and check why it stopped."
n=$(gh issue list -R "$repo" --state open --search 'in:title "Package signature expires soon"' --json number -q '.[0].number')
if [ -n "$n" ]; then gh issue comment "$n" -R "$repo" -b "$body"
else gh issue create -R "$repo" -t "Package signature expires soon" -b "$body"; fi
