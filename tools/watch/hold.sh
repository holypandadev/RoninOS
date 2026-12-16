#!/bin/bash
# The daily check's "hold" step: a candidate failed, so nothing is published; say what was held back,
# on the open "Update held back" issue or a new one, with the commit the candidate branch was at; then
# that branch is deleted (the commit and the run's logs stay on GitHub).
#   env: ONLY (the part tried on its own, or empty), PARTS (comma list), DETECT, ISO, TESTS (job results),
#        BRANCH (candidate branch), GITHUB_SERVER_URL, GITHUB_REPOSITORY, GITHUB_RUN_ID; gh needs GH_TOKEN.
set -euo pipefail
run="$GITHUB_SERVER_URL/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID"
# detect itself failed, before any candidate existed: no new version was tested, so none is blamed
if [ "${DETECT:-}" = failure ] && [ -z "${BRANCH:-}" ]; then
  body="The daily check stopped before any new version was tested: nothing was published, and no part
is held back. It tries again on its next run. What went wrong is in the log of its first job: $run"
  n=$(gh issue list --state open --search 'in:title "Daily check stopped"' --json number -q '.[0].number')
  if [ -n "$n" ]; then gh issue comment "$n" -b "$body"
  else gh issue create -t "Daily check stopped before testing anything" -b "$body"; fi
  exit 0
fi
sha=""
case ${BRANCH:-} in watch/*) sha=$(gh api "repos/$GITHUB_REPOSITORY/git/ref/heads/$BRANCH" -q .object.sha || true) ;; esac
alone=""
if [ -z "${ONLY:-}" ] && [[ ${PARTS:-} == *,* ]]; then alone=" (each part is now tried on its own)"; fi
body="Nothing was published: people keep the versions tested before.

- Held back: ${ONLY:-${PARTS:-the whole candidate}}$alone
- Install and Nvidia tests: ${TESTS:-}
- ISO build and boot: ${ISO:-}
- Candidate: \`${BRANCH:-}\` at ${sha:-(unknown commit)}
- Run: $run"
n=$(gh issue list --state open --search 'in:title "Update held back"' --json number -q '.[0].number')
if [ -n "$n" ]; then gh issue comment "$n" -b "$body"
else gh issue create -t "Update held back: a new version failed the daily check" -b "$body"; fi
case ${BRANCH:-} in watch/*) gh api -X DELETE "repos/$GITHUB_REPOSITORY/git/refs/heads/$BRANCH" ;; esac
