#!/bin/bash
# The daily check's release step: main moves forward to the tested candidate, which then goes.
# Only forward: if main moved while the candidate was tested, nothing is published, the candidate's
# branch is deleted so none is left behind (fifth audit, 15 Dec), and the step fails; the next check
# starts again from main. Run inside a clone of main.
#   env: REMOTE (URL with its token), BRANCH (the candidate), ONLY (the part tried on its own, or
#        empty), GITHUB_SERVER_URL, GITHUB_REPOSITORY, GITHUB_RUN_ID; gh needs GH_TOKEN.
set -euo pipefail
git fetch -q "$REMOTE" "refs/heads/$BRANCH"
git merge -q --ff-only FETCH_HEAD || {
  echo "main moved while the candidate was tested: nothing published, the next check starts from main"
  git push -q "$REMOTE" --delete "refs/heads/$BRANCH"
  exit 1
}
run="$GITHUB_SERVER_URL/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID"
# main takes only commits whose CI passed; this run's own CI jobs (tests / leaks ...) did
for c in leaks tool-tests packages; do
  gh api -X POST "repos/$GITHUB_REPOSITORY/statuses/$(git rev-parse HEAD)" -f state=success \
    -f context="$c" -f target_url="$run" -f description="Passed in the daily check" >/dev/null
done
git push -q "$REMOTE" HEAD:refs/heads/main || {
  echo "main moved just before it was moved to the candidate: nothing published, the next check starts from main"
  git push -q "$REMOTE" --delete "refs/heads/$BRANCH"
  exit 1
}
[ -z "${GITHUB_OUTPUT:-}" ] || echo "commit=$(git rev-parse HEAD)" >> "$GITHUB_OUTPUT"
# main has moved: from here on nothing may fail this step, or the publish that follows would not run
# (eighth audit, 16 Dec). What cannot be done is said, and a later check or a person finishes it.
git push -q "$REMOTE" --delete "refs/heads/$BRANCH" \
  || echo "could not delete the branch $BRANCH: the next check deletes it"
held=$(gh issue list --state open --search 'in:title "Update held back"' --json number,title \
  -q '.[] | select(.title | startswith("Update held back")) | .number') \
  || { echo "could not read the open \"Update held back\" issues: settle them by hand"; held=""; }
for n in $held; do
  # a part alone passed: the issue stays open for the parts still held back
  if [ -n "${ONLY:-}" ]; then
    gh issue comment "$n" -b "Published on its own: $ONLY ($run)" || echo "could not comment on issue #$n"
  else
    gh issue close "$n" -c "A later check passed: published by $run" || echo "could not close issue #$n"
  fi
done
"$(dirname "$0")/../issue.sh" close "Daily check could not publish a tested update" "Published by $run" \
  || echo "could not close the \"Daily check could not publish a tested update\" issue"
exit 0
