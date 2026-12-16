#!/bin/bash
# One open issue per subject, kept current: tools/issue.sh open "<title>" <body file>
# updates the open issue with that exact title (or creates it); tools/issue.sh close "<title>" "<why>"
# closes it if one is open. gh needs GH_TOKEN and GH_REPO.
set -euo pipefail
what=$1 title=$2
n=$(gh issue list --state open --search "in:title \"$title\"" --json number,title \
  -q ".[] | select(.title == \"$title\") | .number" | head -n 1)
case $what in
  open)
    if [ -n "$n" ]; then gh issue edit "$n" -F "$3" >/dev/null; echo "updated #$n: $title"
    else gh issue create -t "$title" -F "$3"; fi ;;
  close)
    [ -z "$n" ] || { gh issue close "$n" -c "$3" >/dev/null; echo "closed #$n: $title"; } ;;
  *) echo "usage: tools/issue.sh open|close <title> <body file | why>" >&2; exit 2 ;;
esac
