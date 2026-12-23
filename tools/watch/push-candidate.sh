#!/bin/bash
# The daily check's candidate goes onto its own branch, only on top of the main it was made from.
# If main moved while the check ran (a merge), the candidate would undo what came in meanwhile, and
# GitHub refuses a branch that changes a workflow file: nothing is pushed, nothing fails, and the
# next check starts from the new main (audit 2026-12-16).
#   env: BASE (the commit of main the check started from), BRANCH, REMOTE (URL with its token).
# Commits the staged and changed files (none, when main itself is published again) with out/watch.md as the message; prints branch=<name> when
# it pushed one.
set -euo pipefail
# one check runs at a time (concurrency group "watch"): any watch/ branch left by an earlier one
# (cancelled, or its push of main failed) goes now
git ls-remote "$REMOTE" 'refs/heads/watch/*' | cut -f2 | while read -r old; do
  git push -q "$REMOTE" --delete "$old" && echo "deleted ${old#refs/heads/}, left by an earlier check"
done
now=$(git ls-remote "$REMOTE" refs/heads/main | cut -f1)
[ -n "$now" ] || { echo "push-candidate: cannot read main" >&2; exit 1; }
if [ "$now" != "$BASE" ]; then
  echo "main moved while this check ran (${BASE:0:7} to ${now:0:7}): nothing tried, the next check starts from main"
  exit 0
fi
msg=$(printf 'Update the tested system packages\n\n%s\n' "$(cat out/watch.md 2>/dev/null || true)")
git -c user.name=holypanda.dev -c user.email=239265931+holypandadev@users.noreply.github.com \
  commit -qa --allow-empty -m "$msg"
git push -q "$REMOTE" "HEAD:refs/heads/$BRANCH"
echo "branch=$BRANCH"
