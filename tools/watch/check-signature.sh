#!/bin/bash
# Every RoninOS PC trusts the published package index only until its Valid-Until (30 days after it
# was signed); the resign-apt workflow signs it again every week. If that stopped, every PC would see
# "Release expired" when the date passes: with under 14 days left, an issue says so in time.
#   tools/watch/check-signature.sh <owner/repo>     (gh needs GH_TOKEN)
set -euo pipefail
repo=${1:?owner/repo}
# (Release when InRelease is not there, as apt does: the signing changes it last, tools/publish-apt.sh)
at=https://github.com/$repo/releases/latest/download
until=$({ curl -fsSL "$at/InRelease" || curl -fsSL "$at/Release"; } | sed -n 's/^Valid-Until: //p')
[ -n "$until" ] || { echo "check-signature: the published index has no Valid-Until" >&2; exit 1; }
left=$(( ($(date -u -d "$until" +%s) - $(date -u +%s)) / 86400 ))
echo "the published packages' signature is valid until $until ($left days)"
export GH_REPO=$repo
t="Package signature expires soon"
if [ "$left" -ge 14 ]; then
  "$(dirname "$0")/../issue.sh" close "$t" "Signed again: valid until $until ($left days)."
  exit 0
fi
f=$(mktemp)
echo "The published package index is valid until $until, $left days from now. The weekly Re-sign packages workflow should have signed it again; after that date every RoninOS PC refuses its updates (\"Release expired\"). Run Re-sign packages by hand and check why it stopped." > "$f"
"$(dirname "$0")/../issue.sh" open "$t" "$f"
