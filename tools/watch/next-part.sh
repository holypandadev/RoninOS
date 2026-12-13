#!/bin/bash
# What the daily check tries next after a run (.github/workflows/watch.yml). A candidate that
# failed with several parts in it (an Nvidia branch, backports, an app, the base image ...) is
# tried again one part at a time, each on its own run from the newest main, one after the other:
# a part that passes is published, so one bad part holds back only itself.
#
#   tools/watch/next-part.sh <this run's part or ''> <queued parts a,b,c or ''> <parts file> <success|failure>
#
# Prints "<next part> <the rest, comma-separated>", or nothing when there is nothing to try.
set -euo pipefail
only=$1 queue=$2 parts=$3 result=$4
if [ -n "$only" ]; then
  [ -n "$queue" ] || exit 0
  echo "${queue%%,*} $( [[ $queue == *,* ]] && echo "${queue#*,}" )"
  exit 0
fi
[ "$result" = failure ] || exit 0
mapfile -t list < <(grep -v '^$' "$parts" | awk '!seen[$0]++')
[ "${#list[@]}" -ge 2 ] || exit 0
rest=$(IFS=,; echo "${list[*]:1}")
echo "${list[0]} $rest"
