#!/usr/bin/env bats
# The weekly signature changes the three files that hold it in the batch every PC reads. GitHub changes them one call at
# a time and can be gone after any of them: apt must have a good signature to read at every moment, and the next run
# must finish by itself (review of 28 Dec: gh's --clobber deleted all three before it sent any).

setup_file() {
  export WORK=$(mktemp -d) GNUPGHOME=$(mktemp -d) PORT=8773
  gpg --batch --quiet --pinentry-mode loopback --passphrase '' --quick-gen-key "RoninOS Test Key" ed25519 sign 1d
  export APT_SIGNING_KEY=$(gpg --batch --armor --export-secret-keys)
  gpg --batch --export > "$WORK/k.pgp"; chmod 755 "$WORK"; chmod 644 "$WORK/k.pgp"
  mkdir -p "$WORK/debs" "$WORK/bin" "$WORK/p/DEBIAN" "$WORK/first" "$WORK/now"
  printf 'Package: one\nVersion: 1\nArchitecture: all\nMaintainer: x <x@x>\nDescription: one\n' > "$WORK/p/DEBIAN/control"
  dpkg-deb -b "$WORK/p" "$WORK/debs/one_1_all.deb" >/dev/null
  APT_PUBLISH="local:$WORK/site" tools/publish-apt.sh "$WORK/debs" batch-20261228-1 >/dev/null
  # the batch as it was signed last week, as a release: its files by number
  sign_as "$WORK/site/latest" '7 days ago'
  python3 -I - "$WORK/site/latest" "$WORK/first" <<'PY'
import json, os, shutil, sys
src, out = sys.argv[1:]
a = {str(i): {"name": n, "state": "uploaded"} for i, n in enumerate(sorted(os.listdir(src)), 1)}
for i, x in a.items():
    shutil.copy(f"{src}/{x['name']}", f"{out}/{i}")
json.dump(a, open(f"{out}/assets.json", "w"))
PY
  cp tests/fixtures/fake-release.py "$WORK/bin/gh"; chmod +x "$WORK/bin/gh"
  export FAKE="$WORK/now"
  (exec python3 -I tests/fixtures/fake-release.py serve $PORT >/dev/null 2>&1 3>&-) & echo $! > "$WORK/pid"
  for _ in $(seq 50); do ! (exec 5<>/dev/tcp/127.0.0.1/$PORT) 2>/dev/null || break; sleep 0.1; done
}
teardown_file() {
  kill "$(cat "$WORK/pid")" 2>/dev/null || true
  rm -rf "${WORK:?}" "${GNUPGHOME:?}"
}

sign_as() { # <dir> <when>: its three files, dated then
  local at; at=$(date -u -d "$2" +%s)
  sed -i -e "s/^Date: .*/Date: $(date -u -d "@$at" '+%a, %d %b %Y %H:%M:%S +0000')/" \
    -e "s/^Valid-Until: .*/Valid-Until: $(date -u -d "@$((at + 30 * 86400))" '+%a, %d %b %Y %H:%M:%S +0000')/" "$1/Release"
  gpg --batch --yes --clearsign -o "$1/InRelease" "$1/Release"
  gpg --batch --yes -abs -o "$1/Release.gpg" "$1/Release"
}
begin() { rm -rf "${WORK:?}/now"; cp -r "$WORK/first" "$WORK/now"; : > "$WORK/now/calls"; }
resign() { : > "$FAKE/calls"; PATH="$WORK/bin:$PATH" APT_GITHUB_REPO=o/r run tools/publish-apt.sh --resign "${1:-latest}"; }
names() { jq -r '.[] | "\(.name) \(.state)"' "$FAKE/assets.json" | LC_ALL=C sort; }
out() { # <name>: that file, as it is out now
  local i; i=$(jq -r --arg n "$1" 'to_entries[] | select(.value.name == $n and .value.state == "uploaded") | .key' "$FAKE/assets.json")
  [ -n "$i" ] && cat "$FAKE/$i"
}
pc() { # <its folder>: a PC's apt update; it must end well and have read the packages
  mkdir -p "$1/lists/partial" "$1/cache/archives/partial"
  echo "deb [signed-by=$WORK/k.pgp] http://127.0.0.1:$PORT/o/r/releases/latest/download/ ./" > "$1/list"; chmod -R a+rX "$1"
  apt-get update -o Dir::State::Lists="$1/lists" -o Dir::Cache="$1/cache" -o Dir::Etc::sourcelist="$1/list" \
    -o Dir::Etc::sourceparts=- -o APT::Update::Error-Mode=any > "$1/said" 2>&1 \
    && ls "$1"/lists/*_Packages* >/dev/null || { cat "$1/said"; return 1; }
}
together() { # the three are there, whole, good, of the same lists and date, and nothing is left over
  out InRelease > "$WORK/i" && out Release > "$WORK/r" && out Release.gpg > "$WORK/g" || return 1
  gpgv -q --keyring "$WORK/k.pgp" --output "$WORK/said" "$WORK/i" 2>/dev/null && gpgv -q --keyring "$WORK/k.pgp" "$WORK/g" "$WORK/r" 2>/dev/null || return 1
  cmp "$WORK/said" "$WORK/r" || return 1
  diff <(jq -r '.[] | "\(.name) \(.state)"' "$WORK/first/assets.json" | LC_ALL=C sort) <(names)
}
signed_at() { date -u -d "$(out InRelease | sed -n 's/^Date: //p')" +%s; }

@test "signing again changes the date and nothing else, and leaves nothing behind" {
  begin; was=$(signed_at)
  resign; echo "$output"; cat "$FAKE/calls"; [ "$status" -eq 0 ]
  together; [ $(($(signed_at) - was)) -ge $((6 * 86400)) ]
  diff <(sed -E '/^(Date|Valid-Until):/d' "$WORK/site/latest/Release") <(out Release | sed -E '/^(Date|Valid-Until):/d')
  pc "$WORK/pc-plain"
  # the only files any call touches under a name PCs read are the three of the signature, and each is away for one call
  [ "$(grep -c '^DELETE' "$FAKE/calls")" -eq 3 ]
  [ "$(grep -A1 '^DELETE' "$FAKE/calls" | grep -c '^PATCH')" -eq 3 ]
}

@test "GitHub gone before, in the middle of or after any call: apt always has a good signature, and the next run finishes" {
  begin; resign; [ "$status" -eq 0 ]; calls=$(wc -l < "$FAKE/calls"); cp "$FAKE/calls" "$WORK/all"
  [ "$calls" -ge 10 ]; bad=0; states=0; none=0
  begin; pc "$WORK/pc-old"; cp -r "$WORK/pc-old" "$WORK/pc-start"
  for n in $(seq "$calls"); do
    for how in before half after; do
      [ $how != half ] || sed -n "${n}p" "$WORK/all" | grep -q ^POST || continue
      begin; CUT=$n:$how resign; states=$((states + 1))
      where="$n:$how $(sed -n "${n}p" "$FAKE/calls")"
      [ "$status" -ne 0 ] || { echo "$where: it said it went well"; bad=1; }
      # a PC that read the list before, and a new one
      rm -rf "${WORK:?}/pc-old" "${WORK:?}/pc-new"; cp -r "$WORK/pc-start" "$WORK/pc-old"
      pc "$WORK/pc-old" || { echo "$where: a PC with the list before cannot update"; bad=1; }
      pc "$WORK/pc-new" || { echo "$where: a new PC cannot update"; bad=1; }
      names | grep -q '^InRelease uploaded' || none=$((none + 1))
      # and whatever it left, the next run finishes, once
      resign; [ "$status" -eq 0 ] || { echo "$where: the next run: $output"; bad=1; }
      together || { echo "$where: after the next run: $(names)"; bad=1; }
      pc "$WORK/pc-old" || { echo "$where: after the next run, the same PC cannot update"; bad=1; }
    done
  done
  echo "$calls calls, $states cuts, $none with no InRelease"
  [ "$bad" = 0 ]
  # that is one place: the old InRelease gone and the new one not yet under its name
  [ "$none" -eq 2 ]
}

@test "the run that finishes a cut one can be cut as well, wherever the first one was" {
  begin; resign; cp "$FAKE/calls" "$WORK/all"; bad=0; twice=0
  # only the calls that change a name PCs read leave them something else to read
  for first in $(grep -nE '^(DELETE|PATCH)' "$WORK/all" | cut -d: -f1); do
    begin; CUT=$first:after resign; [ "$status" -ne 0 ]
    rm -rf "${WORK:?}/cut"; cp -r "$WORK/now" "$WORK/cut"
    resign; [ "$status" -eq 0 ]; together; cp "$FAKE/calls" "$WORK/next"
    for n in $(grep -nE '^(DELETE|PATCH)' "$WORK/next" | cut -d: -f1); do
      rm -rf "${WORK:?}/now" "${WORK:?}/pc-new"; cp -r "$WORK/cut" "$WORK/now"
      CUT=$n:after resign; twice=$((twice + 1)); where="$(sed -n "${first}p" "$WORK/all"), then $(sed -n "${n}p" "$WORK/next")"
      [ "$status" -ne 0 ] || { echo "$where: it said it went well"; bad=1; }
      pc "$WORK/pc-new" || { echo "$where: a PC cannot update"; bad=1; }
      resign; [ "$status" -eq 0 ] && together || { echo "$where: the next run: $output $(names)"; bad=1; }
    done
  done
  echo "$twice double cuts"; [ "$twice" -ge 36 ]; [ "$bad" = 0 ]
}

@test "with no InRelease, only what Release.gpg signs is signed again" {
  begin; i=$(jq -r 'to_entries[] | select(.value.name == "Release") | .key' "$FAKE/assets.json")
  jq 'map_values(select(.name != "InRelease"))' "$FAKE/assets.json" > "$WORK/x"; cp "$WORK/x" "$FAKE/assets.json"
  sed -i 's/^Label: .*/Label: Other/' "$FAKE/$i"; cp "$FAKE/assets.json" "$WORK/before"
  resign; echo "$output"; [ "$status" -ne 0 ]; [[ $output == *"does not check out"* ]]
  cmp "$WORK/before" "$FAKE/assets.json"
  # nor when there is no signature at all
  jq 'map_values(select(.name != "Release.gpg"))' "$FAKE/assets.json" > "$WORK/x"; cp "$WORK/x" "$FAKE/assets.json"; cp "$WORK/x" "$WORK/before"
  resign; echo "$output"; [ "$status" -ne 0 ]; [[ $output == *"no signature to check against"* ]]
  cmp "$WORK/before" "$FAKE/assets.json"
}

@test "the weekly run tries again by itself, says once that it could not, and the issue goes once it could" {
  w=.github/workflows/resign-apt.yml; b=$(mktemp -d); d=$(mktemp -d); mkdir -p "$d/tools" "$b/issues"
  run_of() { sed -n "/- name: $1/,\$p" $w | sed -n '/run: |/,$p' | sed 1d | sed '/^  [a-z]/,$d' | sed 's/^          //'; }
  printf '#!/bin/sh\necho "$1" >> "%s/slept"\n' "$b" > "$b/sleep"
  printf '#!/bin/sh\necho x >> "%s/tried"; [ "$(wc -l < "%s/tried")" -ge "$OK_AT" ]\n' "$b" "$b" > "$d/tools/publish-apt.sh"
  chmod +x "$b/sleep" "$d/tools/publish-apt.sh"
  step=$(run_of "Sign the latest batch again"); [ -n "$step" ]
  (cd "$d" && OK_AT=3 PATH="$b:$PATH" bash -e -c "$step"); [ "$(wc -l < "$b/tried")" = 3 ]
  rm "$b/tried"; (cd "$d" && OK_AT=1 PATH="$b:$PATH" bash -e -c "$step"); [ "$(wc -l < "$b/tried")" = 1 ]
  rm "$b/tried"; ! (cd "$d" && OK_AT=9 PATH="$b:$PATH" bash -e -c "$step") || false
  # one issue, kept, and closed
  cp tools/issue.sh "$d/tools/"
  cat > "$b/gh" <<'SH'
#!/bin/bash
d=$(dirname "$0"); echo "$*" >> "$d/gh-calls"
case "$1 $2" in
  "issue list") [ ! -e "$d/issues/1" ] || echo 1 ;;
  "issue create") echo "$4" > "$d/issues/1"; cat "$6" >> "$d/issues/1" ;;
  "issue close") rm "$d/issues/$3" ;;
esac
SH
  chmod +x "$b/gh"; say=$(run_of "One issue while the packages are not signed again"); [ -n "$say" ]
  said() { (cd "$d" && env PATH="$b:$PATH" RUNNER_TEMP="$b" RESULT="$1" GITHUB_SERVER_URL=https://github.com GITHUB_REPOSITORY=o/r GITHUB_RUN_ID=8 bash -e -c "$say"); }
  said failure; said cancelled; [ "$(grep -c '^issue create' "$b/gh-calls")" = 1 ]
  grep -q 'actions/runs/8' "$b/issues/1"; said success; [ ! -e "$b/issues/1" ]
  # the job that says it has no key
  ! sed -n '/^  say:/,$p' $w | grep -E 'secrets\.|environment:' || false
}
