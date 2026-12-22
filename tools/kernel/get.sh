#!/bin/bash
# Puts the RoninOS kernel packages of this tree's key into <out> for CI and the ISO, which never build
# it themselves: from the newest published batch when it carries them (tools/kernel/fetch.sh), else as
# the Kernel workflow left them (kernel-<key>, uploaded once two builds were the same files;
# .github/workflows/kernel.yml). What may be published, on main and in the daily check, takes only the
# one main's own run built. A pull request publishes nothing: any run of this repository will do, or
# its own commit's (a fork's that changes the kernel). A branch name proves nothing: a fork's branch can
# be called main too, so the run must be of this repository (audit of PR 85).
# While the Kernel workflow is still building it (about 100 minutes), this waits, up to 2 h 30: the packages
# job of ci.yml ends at 4 hours and its tests need the rest. An error from GitHub is a "not yet".
#   tools/kernel/get.sh <out>      GH_TOKEN, GITHUB_REPOSITORY; SHA: the commit; EVENT: pull_request
#                                  in one, anything else (push, or nothing in the daily check) takes main's
set -euo pipefail
die() { echo "kernel-get: $*" >&2; exit 1; }
out=${1:?usage: tools/kernel/get.sh <out>}
root=$(cd "$(dirname "$0")/../.." && pwd)
key=$("$root/tools/kernel/key.sh")
if "$root/tools/kernel/fetch.sh" "$out"; then exit 0; else [ $? -eq 3 ] || exit 1; fi
repo=${GITHUB_REPOSITORY:?}
# the runs whose kernel may be taken: as artifacts name them, and as the list of runs does
if [ "${EVENT:-}" = pull_request ]; then
  [[ ${SHA:?} =~ ^[0-9a-z]+$ ]] || die "SHA is not a commit: $SHA"
  from=".head_repository_id == .repository_id or .head_sha == \"$SHA\""
  runs=".head_sha == \"$SHA\" or (.head_branch == \"main\" and .head_repository.id == .repository.id)"
else
  from='.head_branch == "main" and .head_repository_id == .repository_id'
  runs='.head_branch == "main" and .head_repository.id == .repository.id'
fi
id='' idle=0 errors=0
# ask <api path> <query>: GitHub's answer, or a failure; the fifth in a row ends the wait
ask() { gh api "$1" -q "$2"; }
again() { errors=$((errors + 1)); [ "$errors" -lt 5 ] || die "GitHub does not answer ($errors errors in a row)"; sleep 120; }
for _ in $(seq 75); do
  id=$(ask "repos/$repo/actions/artifacts?name=kernel-$key&per_page=100" \
         "[.artifacts[] | select(.expired | not) | .workflow_run | select($from)] | first | .id // \"\"") || { again; continue; }
  [ -z "$id" ] || break
  building=$(ask "repos/$repo/actions/workflows/kernel.yml/runs?per_page=100" \
               "[.workflow_runs[] | select(.status != \"completed\") | select($runs)] | first | .id // \"\"") || { again; continue; }
  errors=0
  if [ -n "$building" ]; then
    idle=0; echo "kernel-get: waiting for the Kernel run $building"
  else
    # a few looks: a run may have just started, or ended between the two questions
    idle=$((idle + 1)); [ "$idle" -lt 3 ] || break
  fi
  sleep 120
done
[ -n "$id" ] || die "no kernel of key $key, and no Kernel run building it (.github/workflows/kernel.yml; it may have failed)"
gh run download "$id" -R "$repo" -n "kernel-$key" -D "$out" || die "cannot download kernel-$key from run $id"
(cd "$out" && sha256sum --quiet -c SHA256SUMS) || die "kernel-$key does not match its SHA256SUMS"
[ "$(cat "$out/kernel.key")" = "$key" ] || die "kernel-$key says it is of another key"
rm -f "$out/SHA256SUMS" "$out/build.log"
echo "kernel-get: kernel $key from run $id"
