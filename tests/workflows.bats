#!/usr/bin/env bats
# Every workflow is a file GitHub accepts, with expressions and job outputs that exist (audit 9,
# 16 Dec: a step name with ": " made publish.yml invalid, and the tests that cut steps out of it
# with sed passed). actionlint is pinned in tools/dev/Dockerfile.

@test "every workflow passes actionlint" {
  command -v actionlint            # missing is a failure, not a skip
  run actionlint -shellcheck= .github/workflows/*.yml
  echo "$output"
  [ "$status" -eq 0 ]
}

@test "a step that only reports to an issue never stops the job it is in" {
  # audit 10 (16 Dec): a GitHub error on the Firefox or desktop-parts issue stopped the daily check
  # before it pushed the day's candidate. Jobs whose whole work is the issue (alert, hold, signature)
  # are left out: their failure is the report.
  run python3 - <<'PY'
import re, sys
bad = []
for wf, jobs in ((".github/workflows/watch.yml", ("detect",)), (".github/workflows/publish.yml", ("publish",))):
    job = None; step = []
    def done(step):
        text = "\n".join(l.split("#")[0] for l in step)       # a comment says nothing
        if job in jobs and re.search(r"tools/issue\.sh|gh issue ", text) \
           and not re.search(r"^\s+continue-on-error: true\s*$", text, re.M):
            bad.append(f"{wf} {job}: {step[0].strip()}")
    for line in open(wf).read().splitlines() + ["  end:"]:
        m = re.match(r"^  ([A-Za-z0-9_-]+):\s*$", line)
        if m or re.match(r"^      - ", line):
            if step: done(step)
            step = [line] if not m else []
            if m: job = m.group(1)
        elif step:
            step.append(line)
print("\n".join(bad)); sys.exit(1 if bad else 0)
PY
  echo "$output"
  [ "$status" -eq 0 ]
}

# a fake gh with the open issues in $b/issues/<n> (first line: the title), as in apt-repo.bats
fake_issue_gh() {  # a fake gh with the open issues in $b/issues/<n> (first line: the title)
  mkdir -p "$b/issues"
  cat > "$b/gh" <<'SH'
#!/bin/bash
d=$(dirname "$0"); echo "$*" >> "$d/gh-calls"
case "$1 $2" in
  "issue list") q=""; while [ $# -gt 0 ]; do [ "$1" != -q ] || q=$2; shift; done
                for f in "$d"/issues/*; do [ -e "$f" ] || continue
                  jq -n --arg t "$(head -n1 "$f")" --argjson n "${f##*/}" '{number: $n, title: $t}'; done \
                | jq -s . | jq -r "$q" ;;
  "issue edit") cp "$d/issues/$3" "$d/x"; { head -n1 "$d/x"; cat "$5"; } > "$d/issues/$3" ;;
  "issue create") n=$(( $(ls "$d/issues" | sort -n | tail -n1 || echo 0) + 1 )); { echo "$4"; cat "$6"; } > "$d/issues/$n"; echo "https://x/$n" ;;
  "issue close") mv "$d/issues/$3" "$d/closed-$3" ;;
  "api "*/jobs) q=""; while [ $# -gt 0 ]; do [ "$1" != -q ] || q=$2; shift; done
                jq -r "$q" "$d/jobs.json" ;;
  *) ;;
esac
SH
  chmod +x "$b/gh"
}

gate_step() {
  sed -n '/- name: The tested commit is main.s newest, and CI passed on it/,/^  publish:/p' .github/workflows/publish.yml \
    | sed -n '/run: |/,$p' | sed '1d' | sed '/^  [a-z]/,$d' | sed 's/^          //'
}

@test "the gate takes CI's newest run on the commit, one run by hand included, and waits while it runs" {
  # audit 10 (16 Dec): a publish refused because CI's and the ISO's packages differ is redone by
  # running CI and ISO by hand on main; the gate only looked at CI's runs from a push
  b=$(mktemp -d)
  cat > "$b/gh" <<'SH'
#!/bin/bash
d=$(dirname "$0"); url=$2; q=$4
case "$url" in
  */commits/main) echo '{"sha":"abc"}' | jq -r "$q" ;;
  *ci.yml/runs*)
    n=$(( $(cat "$d/calls" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$d/calls"
    s=in_progress c=null; [ "$n" -lt 2 ] || { s=completed c='"success"'; }
    runs='[{"id":4,"event":"pull_request","status":"completed","conclusion":"failure"},
           {"id":3,"event":"workflow_dispatch","status":"'$s'","conclusion":'$c'},
           {"id":1,"event":"push","status":"completed","conclusion":"success"}]'
    # the API filters by event when asked to
    [[ $url != *event=push* ]] || runs=$(jq '[.[] | select(.event == "push")]' <<<"$runs")
    jq -n --argjson r "$runs" '{workflow_runs: $r}' | jq -r "$q" ;;
esac
SH
  printf '#!/bin/sh\necho "slept $1" >> "$(dirname "$0")/slept"\n' > "$b/sleep"
  chmod +x "$b/gh" "$b/sleep"
  out=$(mktemp)
  run env PATH="$b:$PATH" GITHUB_REPOSITORY=o/r GITHUB_OUTPUT="$out" SHA=abc bash -e -c "$(gate_step)"
  echo "$output"; cat "$out"; [ "$status" -eq 0 ]
  [ "$(cat "$out")" = run=3 ]
  [ "$(wc -l < "$b/slept")" = 1 ]
  grep -q '^  workflow_dispatch:' .github/workflows/ci.yml        # CI can be run by hand
}

@test "a publish refused because CI's and the ISO's packages differ says what to do" {
  b=$(mktemp -d); fake_issue_gh
  d=$(mktemp -d); mkdir -p "$d/tools"; cp tools/issue.sh "$d/tools/"
  alert=$(sed -n '/- name: Say that publishing failed/,$p' .github/workflows/publish.yml | sed -n '/run: |/,$p' | sed '1d' | sed 's/^          //')
  # a job that never started has no steps (the daily check's hold and next, skipped)
  jobs() { jq -n --arg c "$1" '{jobs: [{name: "hold"}, {name: "publish", steps: [{name: "Set up job", conclusion: "success"},
            {name: "Every package is the one the tests ran on", conclusion: $c}]}]}' > "$b/jobs.json"; }
  jobs failure
  (cd "$d" && env PATH="$b:$PATH" GITHUB_SERVER_URL=https://github.com GITHUB_REPOSITORY=o/r GITHUB_RUN_ID=8 bash -e -c "$alert")
  grep -q "not the same files" "$b/issues/1"
  grep -q "publishes main again by itself" "$b/issues/1"   # nobody has to (tools/watch/unpublished.sh)
  jobs success
  (cd "$d" && env PATH="$b:$PATH" GITHUB_SERVER_URL=https://github.com GITHUB_REPOSITORY=o/r GITHUB_RUN_ID=9 bash -e -c "$alert")
  ! grep -q "not the same files" "$b/issues/1" || false
  # GitHub not answering: the plain message, still one issue
  rm "$b/jobs.json"
  (cd "$d" && env PATH="$b:$PATH" GITHUB_SERVER_URL=https://github.com GITHUB_REPOSITORY=o/r GITHUB_RUN_ID=10 bash -e -c "$alert")
  [ "$(ls "$b/issues" | wc -l)" = 1 ]; grep -q "publishes main again by itself" "$b/issues/1"
  # the step's name in the alert is the step's name in the job, and the alert may read the run
  grep -q '      - name: Every package is the one the tests ran on$' .github/workflows/publish.yml
  sed -n '/^  alert:/,$p' .github/workflows/publish.yml | grep -q 'actions: read'
}

# --- 16 Dec: Docker Hub refused GitHub's runners the base image three times in 20 minutes
# (429, then "authentication required"); the ISO never got built.
pull_base_fake() { # $1: which registries answer (hub ecr gcr), $2: images already here
  fake=$(mktemp -d)
  cat > "$fake/docker" <<SH
#!/bin/bash
echo "\$*" >> "$fake/calls"
case "\$1 \$2" in
  "image inspect") for h in $2; do [[ \$3 == "\$h"* ]] && exit 0; done; exit 1 ;;
  "pull -q") for r in $1; do
      case "\$r:\$3" in hub:debian:*|ecr:public.ecr.aws/*|gcr:mirror.gcr.io/*) exit 0 ;; esac
    done; exit 1 ;;
esac
exit 1
SH
  chmod +x "$fake/docker"
}
pull_base() { PATH="$fake:$PATH" RONINOS_PULL_WAIT=0 tools/pull-base; }

@test "the base image comes from Docker Hub, or the same digest from Amazon's or Google's copy" {
  ref=$(cat tools/base-image); digest=${ref#*@}
  pull_base_fake "hub ecr gcr" ""
  run pull_base
  [ "$status" -eq 0 ]; [ "$output" = "$ref" ]
  pull_base_fake "ecr gcr" ""
  run pull_base
  [ "$status" -eq 0 ]; [ "$output" = "public.ecr.aws/docker/library/debian@$digest" ]
  [ "$(grep -c "^pull -q $ref\$" "$fake/calls")" -ge 2 ]            # Docker Hub was tried again first
  pull_base_fake "gcr" ""
  run pull_base
  [ "$status" -eq 0 ]; [ "$output" = "mirror.gcr.io/library/debian@$digest" ]
  # never a name without the digest: the content is the one pinned
  ! grep -qvE "@$digest\$" <(sed -n 's/^pull -q //p' "$fake/calls") || false
}

@test "an image already here is used without asking a registry; none answering fails the step" {
  ref=$(cat tools/base-image)
  pull_base_fake "" "$ref"
  run pull_base
  [ "$status" -eq 0 ]; [ "$output" = "$ref" ]
  ! grep -q '^pull' "$fake/calls" || false
  pull_base_fake "" ""
  run pull_base
  [ "$status" -ne 0 ]
  [[ $output == *"could not pull"* ]]
}

@test "every container RoninOS builds in starts from tools/pull-base" {
  ! grep -n 'cat tools/base-image\|cat "$root/tools/base-image"' .github/workflows/*.yml tools/build/run.sh tools/dev/run.sh || false
  [ "$(cat .github/workflows/iso.yml .github/workflows/iso-build.yml | grep -c '"$(tools/pull-base)"')" -eq 4 ]
  grep -q 'base=$("$root/tools/pull-base")' tools/build/run.sh
  grep -q 'base=$("$root/tools/pull-base")' tools/dev/run.sh
  # a change to it runs the ISO workflow too
  [ "$(grep -c '"tools/pull-base"' .github/workflows/iso.yml)" -eq 2 ]
}

@test "the install tests wait only for the release ISO, the boot tests only for the self-test one (audit 21 Dec)" {
  w=.github/workflows/iso.yml
  job() { sed -n "/^  $1:\$/,/^  [a-z-]*:\$/p" "$w" | sed '$d'; }
  job install-test | grep -qx '    needs: iso-release'
  sed -n '/^  boot-test:$/,$p' "$w" | grep -qx '    needs: iso-selftest'
  for v in release selftest; do
    job "iso-$v" | grep -qx '    needs: debs'
    job "iso-$v" | grep -qx '    uses: ./.github/workflows/iso-build.yml'
    job "iso-$v" | grep -qx "      variant: $v"
    job "iso-$v" | grep -qx '      ref: ${{ inputs.ref }}'
  done
  ! grep -q '^  iso:$' "$w" || false
  # a change to how the ISO is built runs the ISO workflow, on main and in pull requests
  [ "$(grep -c '".github/workflows/iso-build.yml"' "$w")" -eq 2 ]
  # the build runs only when called (from iso.yml), from the caller's commit
  b=.github/workflows/iso-build.yml
  grep -qx '  workflow_call:' "$b"
  ! grep -qE '^  (push|pull_request|schedule|workflow_dispatch):' "$b" || false
  grep -q 'ref: ${{ inputs.ref }}' "$b"
}

@test "the ISO build shows the size of the system's image, and its warning when it gets close to 4 GiB" {
  show=$(grep -oE 'grep -E "[^"]+" build\.log' .github/workflows/iso-build.yml)
  [ -n "$show" ]
  d=$(mktemp -d)
  # what the script says, as it says it
  size=3950000000 limit=$((4 << 30)) room=$((200 << 20)) turn=1 spare=32 empty=211 W=$d
  declared() { echo "$size"; }
  { echo "P: Begin"; eval "$(grep -E '^ *(echo "installed-system: (turn|stopped|the image is \$size)|\[ .* \|\| echo "::warning::)' live/installed-system.sh)"; echo "P: End"; } > "$d/build.log"
  cat "$d/build.log"
  size=4200000000; eval "$(grep '::warning::installed-system:' live/installed-system.sh)" >> "$d/build.log"
  # the desktop's code not compiled stops no build, so it is seen here or nowhere
  ( tmp=$d; echo why > "$d/log"; eval "$(grep '^failed() ' live/config/hooks/normal/9200-roninos-shell-cache.hook.chroot)"; failed shell ) >> "$d/build.log" 2>/dev/null
  run bash -c "cd '$d' && $show"
  echo "$output"
  rm -rf "$d"
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 5 ]
  grep -qx 'installed-system: the image is 3950000000 bytes, 328 MiB under 4 GiB' <<<"$output"
  grep -qx '::warning::installed-system: the image is close to 4 GiB: 4200000000 bytes' <<<"$output"
  grep -qx "::warning::shell-cache: the shell's code was not compiled, its first start is slower" <<<"$output"
}

@test "the install tests work on the runner's second disk when it has room, and free the first one only when not (audit 21 Dec)" {
  # freeing the first disk took 74 to 205 s of each install test
  s=$(sed -n '/^  install-test:$/,/^  boot-test:$/p' .github/workflows/iso.yml)
  grep -q 'df --output=avail -B1G /mnt' <<<"$s"
  grep -q 'ln -s /mnt/out out' <<<"$s"
  grep -q 'sudo rm -rf /usr/share/dotnet /usr/local/lib/android /opt/ghc /opt/hostedtoolcache' <<<"$s"
  # the container sees the same folder as out/, wherever it is
  grep -q -- '-v "$(realpath out):/src/out"' <<<"$s"
}

@test "the build cache CI saves keeps only the entries this build used, never a half-written one" {
  # 17 Dec: build cache; without this it would grow with every entry any build ever made
  s=$(sed -n '/- name: Keep in the build cache only what this build used/,/- name: Save the build cache/p' .github/workflows/ci.yml \
    | sed -n '/run: |/,$p' | sed '1d;$d' | sed 's/^          //')
  [ -n "$s" ]
  w=$(mktemp -d); b=$(mktemp -d)
  printf '#!/bin/sh\nexec "$@"\n' > "$b/sudo"; chmod +x "$b/sudo"
  mkdir -p "$w/out/deb-cache/old" "$w/out/deb-cache/used" "$w/out/deb-cache/.new.x1"
  touch "$w/out/deb-cache/old/used"; sleep 1; touch "$w/out/build-start"; sleep 1
  touch "$w/out/deb-cache/used/used"
  (cd "$w" && PATH="$b:$PATH" bash -euo pipefail -c "$s")
  [ -d "$w/out/deb-cache/used" ]
  [ ! -e "$w/out/deb-cache/old" ]
  [ ! -e "$w/out/deb-cache/.new.x1" ]
  # the first run has no cache at all
  w2=$(mktemp -d); mkdir -p "$w2/out"; touch "$w2/out/build-start"
  (cd "$w2" && PATH="$b:$PATH" bash -euo pipefail -c "$s")
}

@test "only main's own builds save the build cache; the ISO and the daily check only read it" {
  # review 17 Dec: a daily-check candidate runs CI in main's name with new upstream sources; had it
  # saved, a rejected candidate could have left packages that main's next build took and published
  [ "$(grep -c 'actions/cache/save@' .github/workflows/ci.yml)" -eq 1 ]
  sed -n '/- name: Save the build cache/,/uses:/p' .github/workflows/ci.yml \
    | grep -qx "        if: github.event_name == 'push' && github.ref == 'refs/heads/main'"
  sed -n '/- name: Keep in the build cache only what this build used/,/run:/p' .github/workflows/ci.yml \
    | grep -qx "        if: github.event_name == 'push' && github.ref == 'refs/heads/main'"
  for w in .github/workflows/*.yml; do
    [ "$w" = .github/workflows/ci.yml ] && continue
    ! grep -q 'actions/cache/save@\|actions/cache@' "$w" || false
  done
  # every build that sets the cache restores it first
  for w in ci iso watch; do grep -q 'actions/cache/restore@' ".github/workflows/$w.yml"; done
}

ci_step_run() { # <step name>: the run: | script of that step of ci.yml, as GitHub runs it
  awk -v n="- name: $1" '
    index($0, n) { s = 1; next }
    s && /^ *- name:/ { exit }
    s && /^ *run: \|$/ { r = 1; next }
    r && /^          / { print substr($0, 11); next }
    r && /^ *$/ { print ""; next }
    r { exit }' .github/workflows/ci.yml
}

# the build cache hid a package that was not the same file each build (audit 18 Dec; tests/build.bats)
@test "pull requests build the packages twice; main and the ISO do not" {
  # the step that makes the list, run as GitHub runs it (bash -eo pipefail), in a repository with a
  # base and a pull request that changes package a
  script=$(ci_step_run "The packages this pull request changes")
  [ -n "$script" ]
  r=$(mktemp -d); mkdir -p "$r/tools" "$r/packages/a"; cp tools/changed-packages.sh "$r/tools/"
  echo 1 > "$r/packages/a/f"; printf '[pkg.zed]\nversion = "1"\n' > "$r/versions.toml"
  git -C "$r" init -q; git -C "$r" add -A; git -C "$r" -c user.name=t -c user.email=t@t commit -qm base
  base=$(git -C "$r" rev-parse HEAD); echo 2 > "$r/packages/a/f"
  git -C "$r" -c user.name=t -c user.email=t@t commit -qam pr
  run_step() { (cd "$r" && rm -f out && BASE=$1 GITHUB_OUTPUT=out bash --noprofile --norc -eo pipefail -c "$script" >/dev/null 2>&1; cat out); }
  [ "$(run_step "$base")" = "list=a" ]
  # a base that cannot be fetched or read: all, never none (review 18 Dec)
  [ "$(run_step 0000000000000000000000000000000000000000)" = "list=all" ]
  # the list tool failing outright: all as well
  printf '#!/bin/sh\nexit 3\n' > "$r/tools/changed-packages.sh"
  [ "$(run_step "$base")" = "list=all" ]
  # What follows is the workflow's wiring, which only GitHub runs: read from ci.yml.
  # only on pull requests, from their base, and the build reads the list
  run awk '/- name: The packages this pull request changes/ { s = 1 } s && /- name: Build all packages/ { exit } s' .github/workflows/ci.yml
  [[ $output == *"if: github.event_name == 'pull_request'"* ]]
  [[ $output == *"id: changed"* ]]
  [[ $output == *'BASE: ${{ github.event.pull_request.base.sha }}'* ]]
  run awk '/- name: Build all packages/ { s = 1; next } s && /- name:/ { exit } s' .github/workflows/ci.yml
  [[ $output == *"RONINOS_REPRO_CHECK: \${{ steps.changed.outputs.list }}"* ]]
  # a build that hangs does not hold the runner for six hours
  run awk '/^  build:/ { s = 1; next } s && /^  [a-z]/ { exit } s' .github/workflows/ci.yml
  [[ $output == *"timeout-minutes: "* ]]
  [[ $output == *"RONINOS_DEB_CACHE: out/deb-cache"* ]]
  ! grep -q RONINOS_REPRO_CHECK .github/workflows/iso.yml || false
}

@test "the package tests split into groups leave none out, and the check main asks for is red unless all passed" {
  ci=.github/workflows/ci.yml
  job() { awk -v j="  $1:" '$0 == j { s = 1; print; next } s && /^  [a-z]/ { exit } s' "$ci"; }
  job package-tests > "$BATS_TEST_TMPDIR/tests"
  groups=$(sed -n 's/^ *group: \[\(.*\)\]$/\1/p' "$BATS_TEST_TMPDIR/tests" | tr -d ',')
  [ -n "$groups" ]
  # every step after the download names groups that exist, and every group has a step
  steps=$(sed '1,/download-artifact@/d' "$BATS_TEST_TMPDIR/tests" | grep -c '^      - ')
  sed -n "s/^        if: .*matrix\.group == '\([a-z0-9-]*\)'.*/\1/p; s/^        if: startsWith(matrix\.group, '\([a-z]*\)')$/\1/p" "$BATS_TEST_TMPDIR/tests" > "$BATS_TEST_TMPDIR/named"
  [ "$(wc -l < "$BATS_TEST_TMPDIR/named")" -eq "$steps" ]
  while read -r g; do [[ " $groups " == *" $g "* ]] || { echo "no group $g"; false; }; done < "$BATS_TEST_TMPDIR/named"
  for g in $groups; do grep -qx "$g" "$BATS_TEST_TMPDIR/named" || [[ $g == nvidia-* ]] || { echo "nothing runs in $g"; false; }; done
  # no test file is forgotten: CI runs each one (the ISO's are run by iso.yml)
  for f in tests/*.bats; do
    grep -qF "$f" "$ci" .github/workflows/iso.yml tools/build-iso.sh 2>/dev/null || { echo "$f runs nowhere"; false; }
  done
  # the two halves of nvidia.bats are the whole file, and neither is empty
  all=$(bats --count tests/nvidia.bats); a=$(bats --count --filter-tags second-half tests/nvidia.bats); b=$(bats --count --filter-tags '!second-half' tests/nvidia.bats)
  [ "$a" -gt 0 ]
  [ "$b" -gt 0 ]
  [ $((a + b)) -eq "$all" ]
  # they lean on what the test before left installed: the second half is one run of tests at the file's
  # end, and starts with the one that puts its driver in (cut in two places, both halves failed)
  [ "$(grep -A1 -xF '# bats test_tags=second-half' tests/nvidia.bats | grep -c '^@test ')" -eq "$a" ]
  [ "$(sed -n '/^# bats test_tags=second-half$/,$p' tests/nvidia.bats | grep -c '^@test ')" -eq "$a" ]
  grep -qF "TAGS: \${{ matrix.group == 'nvidia-second-half' && 'second-half' || '!second-half' }}" "$BATS_TEST_TMPDIR/tests"
  # "packages" is the check main's ruleset asks for: it always runs, and only two successes make it pass
  job packages > "$BATS_TEST_TMPDIR/last"
  grep -qx '    if: always()' "$BATS_TEST_TMPDIR/last"
  grep -qx '    needs: \[build, package-tests\]' "$BATS_TEST_TMPDIR/last"
  script=$(ci_step_run "The packages were built and every group of their tests passed")
  [ -n "$script" ]
  BUILD=success TESTS=success bash --noprofile --norc -eo pipefail -c "$script"
  for r in "failure skipped" "success failure" "success cancelled" "success skipped" "skipped skipped" "cancelled success"; do
    read -r x y <<<"$r"
    ! BUILD=$x TESTS=$y bash --noprofile --norc -eo pipefail -c "$script" || { echo "passes with $r"; false; }
  done
}

@test "CI runs the firewall's rules against real packets (audit 18 Dec)" {
  run awk '/- name: The firewall against real packets/ { s = 1; next } s && /- name:/ { exit } s' .github/workflows/ci.yml
  [[ $output == *"sudo tests/firewall-netns.sh packages/roninos-desktop/files/firewall-setup"* ]]
  # the step run with a sudo that only notes what it was asked: apt's lists are read before installing
  # (a runner image's lists can be days old, and the install then fails with 404)
  f=$(mktemp -d); printf '#!/bin/sh\necho "$*" >> %s/sudo.log\n' "$f" > "$f/sudo"; chmod +x "$f/sudo"
  PATH="$f:$PATH" bash --noprofile --norc -eo pipefail -c "$(ci_step_run "The firewall against real packets")"
  cat "$f/sudo.log"
  [ "$(sed -n 1p "$f/sudo.log")" = "apt-get update -qq" ]
  [[ $(sed -n 2p "$f/sudo.log") == "apt-get install "* ]]
}

@test "the nvidia-udev step keeps git's history and hooks read-only, as tools/build/run.sh does, and its file's header says the same command (audit of PR 74)" {
  # run with a docker that only notes its arguments: the privileged container gets the checkout,
  # but .git and the hooks git runs from it (core.hooksPath) only read-only
  f=$(mktemp -d); printf '#!/bin/sh\nfor a; do echo "$a"; done > %s/docker.args\n' "$f" > "$f/docker"; chmod +x "$f/docker"
  PATH="$f:$PATH" bash --noprofile --norc -eo pipefail -c "$(ci_step_run "The Nvidia persistence daemon's udev rule, through udevadm test on a simulated driver and card")"
  cat "$f/docker.args"
  grep -qx -- "$PWD:/src" "$f/docker.args"
  grep -qx -- "$PWD/.git:/src/.git:ro" "$f/docker.args"
  grep -qx -- "$PWD/tools/hooks:/src/tools/hooks:ro" "$f/docker.args"
  grep -qx -- --privileged "$f/docker.args"
  mv "$f/docker.args" "$f/ci.args"
  PATH="$f:$PATH" bash --noprofile --norc -eo pipefail -c "$(sed -n 's/^#   \(docker run .*nvidia-udev\.bats\)$/\1/p' tests/nvidia-udev.bats)"
  diff "$f/ci.args" "$f/docker.args"
}

@test "a pull request takes a kernel already built twice the same under its key, only from this repository; main never does" {
  f=.github/workflows/kernel.yml t=$BATS_TEST_TMPDIR; mkdir -p "$t/bin"
  # the step's own commands: from its "run: |" to the next step
  sed -n '/^        id: tested$/,/^      - name:/p' "$f" | sed -n '/^        run: |$/,/^      - name:/p' | sed '1d;$d;s/^          //' > "$t/step.sh"
  grep -q 'gh api' "$t/step.sh"
  # gh api ... -q FILTER, over a list of artifacts
  cat > "$t/bin/gh" <<'SH'
#!/bin/bash
while [ $# -gt 0 ]; do [ "$1" = -q ] && q=$2; shift; done
exec jq -r "$q" "$ARTIFACTS"
SH
  chmod +x "$t/bin/gh"
  ask() { : > "$t/out"; PATH="$t/bin:$PATH" ARTIFACTS="$t/a.json" GITHUB_OUTPUT="$t/out" GITHUB_REPOSITORY=o/r KEY=k PR="$1" bash -eo pipefail "$t/step.sh" >/dev/null; cat "$t/out"; }
  art() { echo "{\"expired\":$1,\"workflow_run\":{\"id\":$2,\"repository_id\":1,\"head_repository_id\":$3}}"; }
  echo "{\"artifacts\":[$(art true 5 1),$(art false 6 2),$(art false 7 1)]}" > "$t/a.json"
  [ "$(ask true)" = run=7 ]          # not the expired one, not a fork's
  [ "$(ask false)" = run= ]          # main and the rest build
  echo "{\"artifacts\":[$(art false 6 2)]}" > "$t/a.json"
  [ "$(ask true)" = run= ]
  # only then are the two builds skipped, and what is taken is checked before it is passed on
  job() { sed -n "/^  $1:\$/,/^  [a-z-]*:\$/p" "$f"; }
  job build | grep -qxF "    if: needs.key.outputs.published != 'true' && needs.key.outputs.tested == ''"
  job tested | grep -qxF "    if: needs.key.outputs.published != 'true' && needs.key.outputs.tested != ''"
  job tested | grep -q 'sha256sum -c SHA256SUMS'
  job tested | grep -qF '[ "$(cat out/kernel/kernel.key)" = "$KEY" ] ||'
  job tested | grep -qxF '          name: kernel-${{ needs.key.outputs.key }}'
}

@test "main's one kernel build is compared with the pull request's, and a change to that check runs the ISO that publishes it" {
  # main's first own kernel was right and still refused (run 51001034030): download-artifact makes a
  # folder for each artifact of a pattern only when it finds more than one, and main builds one
  t=$BATS_TEST_TMPDIR; mkdir -p "$t/bin"
  python3 - "$t" <<'PY'
import re, sys
t = sys.argv[1]
job = open(".github/workflows/kernel.yml").read().split("\n  same:\n")[1]
steps = re.split(r"\n      - ", job)[1:]
with open(f"{t}/downloads", "w") as f:
    for s in steps:
        if "actions/download-artifact@" in s:
            f.write("|".join((re.findall(rf"^{k}: (.*)$", s, re.M) or [""])[0]
                             for k in (" +name", " +pattern", " +path", " +if")) + "\n")
step = [s for s in steps if "tools/kernel/same.sh" in s]
assert len(step) == 1
open(f"{t}/step.sh", "w").write(re.sub(r"^ {10}", "", step[0].split("        run: |\n")[1], flags=re.M))
# only an ISO run publishes: a change to how the kernel is built must have one
on = open(".github/workflows/iso.yml").read().split("\nworkflow_dispatch:")[0].split("\npermissions:")[0]
assert on.count('".github/workflows/kernel.yml"') == 2
PY
  # the artifacts of a run, and the action's own rule for where each one goes (v8.0.2, download-artifact.ts)
  art() { mkdir -p "$1"; echo "$2" > "$1/k.deb"; echo k > "$1/kernel.key"; (cd "$1" && sha256sum k.deb > SHA256SUMS); }
  download() {
    local n p d c i a found
    while IFS='|' read -r n p d c; do
      i=0
      for a in "$@"; do
        n=${n//"\${{ fromJSON(needs.key.outputs.copies)[$i] }}"/$a}; d=${d//"\${{ fromJSON(needs.key.outputs.copies)[$i] }}"/$a}
        i=$((i + 1))
      done
      if [ -n "$c" ]; then [ "$c" = 'fromJSON(needs.key.outputs.copies)[1] != null' ]; [ $# -gt 1 ] || continue; fi
      n=${n//'${{ needs.key.outputs.key }}'/k} p=${p//'${{ needs.key.outputs.key }}'/k} d=${d//'${{ needs.key.outputs.key }}'/k}
      if [ -n "$n" ]; then mkdir -p "$d"; cp "$t/run/$n"/* "$d/"
      else
        found=("$t/run/"$p)
        for a in "${found[@]}"; do
          if [ ${#found[@]} -eq 1 ]; then mkdir -p "$d"; cp "$a"/* "$d/"; else mkdir -p "$d/${a##*/}"; cp "$a"/* "$d/${a##*/}/"; fi
        done
      fi
    done < "$t/downloads"
  }
  cat > "$t/bin/gh" <<'SH'
#!/bin/bash
if [ "$1" = api ]; then echo 5; exit; fi
while [ $# -gt 0 ]; do [ "$1" = -D ] && d=$2; shift; done
mkdir -p "$d" && cp "$PR_KERNEL"/* "$d/"
SH
  chmod +x "$t/bin/gh"; root=$PWD
  same() {
    rm -rf "$t/w"; mkdir -p "$t/w"; ln -s "$root/tools" "$t/w/tools"; cd "$t/w"; m=$1; shift; download "$@"
    PATH="$t/bin:$PATH" PR_KERNEL="$t/pr" KEY=k MAIN=$m GITHUB_REPOSITORY=o/r run bash -e "$t/step.sh"; cd "$root"
  }
  art "$t/pr" same; art "$t/run/kernel-k-main" same
  same true main; echo "$output"; [ "$status" -eq 0 ]; cmp "$t/w/out/kernel/k.deb" "$t/pr/k.deb"
  art "$t/run/kernel-k-main" other
  same true main; [ "$status" -ne 0 ]; [ ! -e "$t/w/out/kernel" ]
  rm -r "$t/run"; art "$t/run/kernel-k-a" same; art "$t/run/kernel-k-b" same
  same false a b; echo "$output"; [ "$status" -eq 0 ]; [ -e "$t/w/out/kernel/k.deb" ]
  art "$t/run/kernel-k-b" other
  same false a b; [ "$status" -ne 0 ]; [ ! -e "$t/w/out/kernel" ]
}
