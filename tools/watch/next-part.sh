#!/bin/bash
# What the daily check tries next after a run (.github/workflows/watch.yml). A candidate that
# failed with several parts in it (an Nvidia branch, backports, an app ...) is
# tried again one part at a time, each on its own run from the newest main, one after the other:
# a part that passes is published, so one bad part holds back only itself.
#
#   tools/watch/next-part.sh <this run's part or ''> <queued parts a,b,c or ''> <parts file> <success|failure>
#
# KERNEL (env): the newer kernels the check saw, if any: kernel-series (a new series), kernel (RoninOS's; with the
# new one published before it, it finds nothing left to do). Each goes last, in a candidate of its own, whatever
# happened to the others; once a day at most, since one that fails would be built again at each check
# (about 100 minutes on two runners). A cancelled run was no try: GitHub keeps one run waiting per group and
# drops it when another check comes. Reads the check's own runs with gh.
#
# UNPUBLISHED (env): not empty when main has packages that never reached people.
#
# Prints "<next part> <the rest, comma-separated>", or nothing when there is nothing to try.
set -euo pipefail
only=$1 queue=$2 parts=$3 result=$4
if [ -n "$only" ]; then
  [ -n "$queue" ] || exit 0
  echo "${queue%%,*} $( [[ $queue == *,* ]] && echo "${queue#*,}" )"
  exit 0
fi
list=()
if [ "$result" = failure ]; then
  mapfile -t list < <(grep -v '^$' "$parts" | awk '!seen[$0]++')
  [ "${#list[@]}" -ge 2 ] || list=()
fi
# main has packages nobody got (tools/watch/unpublished.sh) and the candidate that would have taken them
# along failed: main as it is goes out first. When that very one failed, the next check tries again
if [ "$result" = failure ] && [ -n "${UNPUBLISHED:-}" ] && ! grep -qx republish "$parts"; then list=(republish "${list[@]}"); fi
for part in ${KERNEL:-}; do
  tried=$(gh run list -R "$GITHUB_REPOSITORY" -w watch.yml -L 100 --json displayTitle,createdAt,conclusion \
    -q '[.[] | select((.displayTitle | endswith("('"$part"')")) and .conclusion != "cancelled" and (.createdAt | fromdate) > now - 72000)] | length') || tried=unknown
  if [ "$tried" = 0 ]; then list+=("$part"); else echo "$part was tried today already ($tried)" >&2; fi
done
[ "${#list[@]}" -ge 1 ] || exit 0
rest=$(IFS=,; echo "${list[*]:1}")
echo "${list[0]} $rest"
