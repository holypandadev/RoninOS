#!/bin/bash
# Puts the RoninOS kernel packages of this tree's key into <out> for CI and the ISO, which never build
# it themselves: from the newest published batch when it carries them (tools/kernel/fetch.sh), else as
# the Kernel workflow left them (kernel-<key>, the build that passed .github/workflows/kernel.yml):
# main's own run of it on main and in the daily check; in a pull request, main's or this commit's,
# waited for while it builds (two builds take about 100 minutes).
#   tools/kernel/get.sh <out>      GH_TOKEN, GITHUB_REPOSITORY; SHA: the commit; EVENT (above)
set -euo pipefail
die() { echo "kernel-get: $*" >&2; exit 1; }
out=${1:?usage: tools/kernel/get.sh <out>}
root=$(cd "$(dirname "$0")/../.." && pwd)
key=$("$root/tools/kernel/key.sh")
if "$root/tools/kernel/fetch.sh" "$out"; then exit 0; else [ $? -eq 3 ] || exit 1; fi
repo=${GITHUB_REPOSITORY:?}
# main's own kernel of this key, already built and checked
art() { gh api "repos/$repo/actions/artifacts?name=kernel-$key&per_page=100" -q "[.artifacts[] | select(.expired | not) | $1] | first | .workflow_run.id"; }
id=$(art 'select(.workflow_run.head_branch == "main")')
# else this commit's own Kernel run (main's after a merge, or a pull request's that changes the kernel):
# waited for, up to 5 hours. EVENT: push on main, pull_request in one; the daily check takes main's only.
if { [ -z "$id" ] || [ "$id" = null ]; } && [ -n "${EVENT:-}" ]; then
  for _ in $(seq 150); do
    run=$(gh api "repos/$repo/actions/workflows/kernel.yml/runs?head_sha=${SHA:?}&per_page=20" \
            -q "[.workflow_runs[] | select(.event == \"$EVENT\")] | first | \"\(.status) \(.conclusion) \(.id)\"")
    case "$run" in
      "completed success "*) id=${run##* }; break ;;
      completed*) die "the Kernel workflow did not pass on $SHA: $run" ;;
      ""|null*) die "no published kernel and no Kernel run of key $key on $SHA" ;;
    esac
    sleep 120
  done
fi
{ [ -n "$id" ] && [ "$id" != null ]; } || die "no kernel of key $key: main's Kernel run builds it (.github/workflows/kernel.yml)"
gh run download "$id" -R "$repo" -n "kernel-$key" -D "$out" || die "cannot download kernel-$key from run $id"
(cd "$out" && sha256sum --quiet -c SHA256SUMS) || die "kernel-$key does not match its SHA256SUMS"
[ "$(cat "$out/kernel.key")" = "$key" ] || die "kernel-$key says it is of another key"
rm -f "$out/SHA256SUMS" "$out/build.log"
echo "kernel-get: kernel $key from run $id"
