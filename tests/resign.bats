#!/usr/bin/env bats
# The weekly signature changes the three files that hold it in the batch every PC reads. GitHub changes them one call at
# a time and can be gone after any of them: apt must have a good signature to read at every moment, and the next run
# must finish by itself (review of 28 Dec: gh's --clobber deleted all three before it sent any).
# Three jobs do it (.github/workflows/resign-apt.yml), run here as it says them: the one with the key cannot write to the
# repository, and the one that writes checks the signature first and has no key.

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
  echo batch-20261228-1 > "$WORK/first/latest"
  export S="$WORK" FAKE="$WORK/now"
  mkdir -p "$S/secrets" "$S/checkout/packages/roninos-archive-keyring"; cp -r tools "$S/checkout/"
  cp "$WORK/k.pgp" "$S/checkout/packages/roninos-archive-keyring/roninos-archive-keyring.pgp"
  printf '%s' "$APT_SIGNING_KEY" > "$S/secrets/APT_SIGNING_KEY"
  printf '#!/bin/sh\nexit 0\n' > "$S/bin/sudo"      # (the tools are here already)
  # the wait between two tries: when back is there, GitHub is by the end of it
  printf '#!/bin/sh\necho "$1" >> "$STATE/slept"; [ ! -e "$STATE/back" ] || rm -f "${STATE:?}/now/cut"\n' > "$S/bin/sleep"
  chmod +x "$S/bin/"*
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
begin() { # as last week's signing left it, and nothing run yet
  rm -rf "${WORK:?}/now" "${WORK:?}/artifacts" "${WORK:?}/jobs"; rm -f "${WORK:?}"/{results.json,slept,back,who,issues,issues.log}
  mkdir "$WORK/artifacts"; cp -r "$WORK/first" "$WORK/now"; : > "$WORK/now/calls"
}
week() { # [--failed]: the whole workflow, or "Re-run failed jobs"; CUT: where GitHub goes. It went well when put did
  : > "$FAKE/calls"; rm -f "${FAKE:?}/cut"; [ -z "${CUT:-}" ] || echo "$CUT" > "$FAKE/cut"
  : > "$S/log"; run python3 -I tests/fixtures/run-workflow.py .github/workflows/resign-apt.yml "$S" schedule "$@"
  output+=$'\n'$(cat "$S/log"); [ "$status" -eq 0 ] || return 0
  [[ $output == *" put=success say=success"* ]] || status=1
  rm -f "${FAKE:?}/cut"
}
keep() { rm -rf "${WORK:?}/$1"; mkdir "$WORK/$1"; cp -r "$S/now" "$S/artifacts" "$S/results.json" "$WORK/$1/"; }
back_to() { rm -rf "${S:?}/now" "${S:?}/artifacts"; cp -r "$WORK/$1/." "$S/"; }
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
  week; echo "$output"; cat "$FAKE/calls"; [ "$status" -eq 0 ]
  together; [ $(($(signed_at) - was)) -ge $((6 * 86400)) ]
  diff <(sed -E '/^(Date|Valid-Until):/d' "$WORK/site/latest/Release") <(out Release | sed -E '/^(Date|Valid-Until):/d')
  pc "$WORK/pc-plain"; [ ! -e "$S/slept" ]
  # the only files any call touches under a name PCs read are the three of the signature, and each is away for one call
  [ "$(grep -c '^DELETE' "$FAKE/calls")" -eq 3 ]
  [ "$(grep -A1 '^DELETE' "$FAKE/calls" | grep -c '^PATCH')" -eq 3 ]
}

@test "the job with the key cannot write and asks GitHub nothing; the one that writes has no key" {
  begin
  # each program says which job it ran in and whether the key was in reach: its own environment, or what started it
  mkdir "$WORK/real"; mv "$S/bin/gh" "$WORK/real/gh"
  for t in gh gpg gpgv apt-ftparchive; do
    cat > "$S/bin/$t" <<SH
#!/bin/bash
p=\$\$ key=no
while [ "\$p" -gt 1 ] && [ "\$p" != "\$RUNNER" ]; do
  ! grep -qz '^APT_SIGNING_KEY=.' "/proc/\$p/environ" || key=KEY
  p=\$(sed -n 's/^PPid:[[:space:]]*//p' "/proc/\$p/status")
done
echo "\$JOB $t \$key" >> "\$STATE/who"
[ $t = gh ] && exec "$WORK/real/gh" "\$@"; exec /usr/bin/$t "\$@"
SH
    chmod +x "$S/bin/$t"
  done
  week; for t in gh gpg gpgv apt-ftparchive; do rm "${S:?}/bin/$t"; done; mv "$WORK/real/gh" "$S/bin/gh"
  echo "$output"; sort "$S/who" | uniq -c; [ "$status" -eq 0 ]; together
  [ "$(grep ' KEY$' "$S/who" | cut -d' ' -f1 | sort -u)" = sign ]
  ! grep '^sign gh ' "$S/who" || false
  ! grep -E '^(fetch|put) gpg ' "$S/who" || false
  grep -q '^fetch gpgv no$' "$S/who"; grep -q '^put gpgv no$' "$S/who"; [ ! -e "$FAKE/refused" ]
  ! grep -rlF "PRIVATE KEY BLOCK" "$S/jobs" "$S/artifacts" "$S/log" "$FAKE" || false
  # what only GitHub enforces, as written
  f=.github/workflows/resign-apt.yml; job() { awk -v j="  $1:" '$0 == j { s = 1; print; next } s && /^  [a-z]/ { exit } s' "$f"; }
  can() { job "$1" | awk '/^    permissions:$/ { s = 1; next } s && /^      / { print $1 $2; next } { s = 0 }' | tr '\n' ' '; }
  [ "$(can fetch)" = "contents:read " ]; [ "$(can sign)" = "contents:read " ]; [ "$(can put)" = "contents:write " ]
  [ "$(grep -c 'secrets\.' $f)" -eq 1 ]; job sign | grep -q 'secrets\.APT_SIGNING_KEY'
  [ "$(grep -c '^    environment: ' $f)" -eq 1 ]; job sign | grep -qx '    environment: release'
  ! job sign | grep -E 'github\.token|GH_TOKEN' || false
  sed -n '/^permissions:/,/^concurrency:/p' $f | grep -qx '  contents: read'
  # one at a time, and never while a batch is being published
  for w in $f .github/workflows/publish.yml; do sed -n '/^concurrency:/,/^jobs:/p' $w | grep -qx '  group: publish'; done
}

@test "GitHub gone before, in the middle of or after any call: apt always has a good signature, and the next run finishes" {
  begin; week; [ "$status" -eq 0 ]; calls=$(wc -l < "$FAKE/calls"); cp "$FAKE/calls" "$WORK/all"
  [ "$calls" -ge 10 ]; bad=0; states=0; none=0
  begin; pc "$WORK/pc-old"; cp -r "$WORK/pc-old" "$WORK/pc-start"
  for n in $(seq "$calls"); do
    for how in before half after; do
      what=$(sed -n "${n}p" "$WORK/all"); [ $how != half ] || [[ $what == POST* ]] || continue
      begin; CUT=$n:$how week; states=$((states + 1)); where="$n:$how $what"
      [ "$status" -ne 0 ] || { echo "$where: it said it went well"; bad=1; }
      [ -e "$S/issues" ] || { echo "$where: nobody was told"; bad=1; }
      # a PC that read the list before, and a new one
      rm -rf "${WORK:?}/pc-old" "${WORK:?}/pc-new"; cp -r "$WORK/pc-start" "$WORK/pc-old"
      pc "$WORK/pc-old" || { echo "$where: a PC with the list before cannot update"; bad=1; }
      pc "$WORK/pc-new" || { echo "$where: a new PC cannot update"; bad=1; }
      names | grep -q '^InRelease uploaded' || none=$((none + 1))
      keep cut
      # whatever it left, its failed jobs run again finish it, and so does a new run
      for again in --failed ""; do
        [ -n "$again" ] || [[ $what != GET* ]] || continue
        back_to cut; week $again; [ "$status" -eq 0 ] || { echo "$where: the next run ($again): $output"; bad=1; }
        together || { echo "$where: after the next run ($again): $(names)"; bad=1; }
        pc "$WORK/pc-old" || { echo "$where: after the next run ($again), the same PC cannot update"; bad=1; }
      done
    done
  done
  echo "$calls calls, $states cuts, $none with no InRelease"
  [ "$bad" = 0 ]
  # that is one place: the old InRelease gone and the new one not yet under its name
  [ "$none" -eq 2 ]
}

@test "the run that finishes a cut one can be cut as well, wherever the first one was" {
  begin; week; cp "$FAKE/calls" "$WORK/all"; bad=0; twice=0
  # only the calls that change a name PCs read leave them something else to read
  for first in $(grep -nE '^(DELETE|PATCH)' "$WORK/all" | cut -d: -f1); do
    begin; CUT=$first:after week; [ "$status" -ne 0 ]; keep once
    for again in --failed ""; do
      back_to once; week $again; [ "$status" -eq 0 ]; together; cp "$FAKE/calls" "$WORK/next"
      for n in $(grep -nE '^(DELETE|PATCH)' "$WORK/next" | cut -d: -f1); do
        rm -rf "${WORK:?}/pc-new"; back_to once
        CUT=$n:after week $again; twice=$((twice + 1)); where="$(sed -n "${first}p" "$WORK/all"), then ($again) $(sed -n "${n}p" "$WORK/next")"
        [ "$status" -ne 0 ] || { echo "$where: it said it went well"; bad=1; }
        pc "$WORK/pc-new" || { echo "$where: a PC cannot update"; bad=1; }
        week --failed; [ "$status" -eq 0 ] && together || { echo "$where: the next run: $output $(names)"; bad=1; }
      done
    done
  done
  echo "$twice double cuts"; [ "$twice" -ge 50 ]; [ "$bad" = 0 ]
}

@test "run again days later, a signature never goes over a later one nor on another batch" {
  # it was signed, and GitHub was gone when it was to be put there
  begin; week; put=$(($(grep -n '^POST' "$FAKE/calls" | head -n1 | cut -d: -f1))); gap=$(grep -n '^DELETE InRelease$' "$FAKE/calls" | cut -d: -f1)
  begin; CUT=$put:before week; [ "$status" -ne 0 ]; keep old
  /bin/sleep 1.1; begin; week; [ "$status" -eq 0 ]; later=$(signed_at); keep new
  # a later one is out, whole: nothing changes, and it went well
  back_to old; rm -rf "${S:?}/now"; cp -r "$WORK/new/now" "$S/now"
  week --failed; echo "$output"; [ "$status" -eq 0 ]; [[ $output == *"was signed again later: nothing to do"* ]]
  [ "$(signed_at)" = "$later" ]; ! grep -v '^GET' "$FAKE/calls" || false
  # the later one was cut while InRelease changed: the old one says so and changes nothing, and that one's own jobs finish
  begin; CUT=$gap:after week; [ "$status" -ne 0 ]; ! names | grep '^InRelease ' || false; keep gap
  back_to old; rm -rf "${S:?}/now"; cp -r "$WORK/gap/now" "$S/now"
  week --failed; echo "$output"; [ "$status" -ne 0 ]; [[ $output == *"a later signature of batch-20261228-1 was cut half way"* ]]
  ! grep -v '^GET' "$FAKE/calls" || false; pc "$WORK/pc-gap"
  back_to gap; week --failed; [ "$status" -eq 0 ]; together
  # a newer batch is out, signed when it was published
  back_to old; echo batch-20261229-1 > "$S/now/latest"; cp "$S/now/assets.json" "$WORK/before"
  week --failed; echo "$output"; [ "$status" -eq 0 ]; [[ $output == *"batch-20261229-1 is out now"* ]]
  ! grep -v '^GET' "$FAKE/calls" || false; cmp "$WORK/before" "$FAKE/assets.json"
  # something else is the latest: that is no reason to call it done
  for t in batch-20261227-1 roninos-1.0-iso; do
    back_to old; echo $t > "$S/now/latest"; week --failed; [ "$status" -ne 0 ]; [[ $output == *"$t is the latest now, not batch-20261228-1"* ]]
    ! grep -v '^GET' "$FAKE/calls" || false
  done
}

@test "a signature is put there only if the key PCs trust made it, for what is out" {
  begin; week; [ "$status" -eq 0 ]; put() { : > "$FAKE/calls"; env -u APT_SIGNING_KEY FAKE="$FAKE" APT_KEYRING="$WORK/k.pgp" PATH="$S/bin:$PATH" bash -c 'exec "$@"' _ tools/publish-apt.sh --resign-put "$@"; }
  refused() { # <why>: the three in $WORK/bad are not put there, and nothing changes
    begin; run put "$WORK/bad" batch-20261228-1; echo "$output"; [ "$status" -ne 0 ] && [[ $output == *"$1"* ]] && ! grep -v '^GET' "$FAKE/calls"
  }
  new() { rm -rf "${WORK:?}/bad"; mkdir "$WORK/bad"; cp "$WORK/site/latest/Release" "$WORK/bad/"; "$@"; }
  # it is what put_again takes, when it is good
  new sign_as "$WORK/bad" now; begin; run put "$WORK/bad" batch-20261228-1; echo "$output"; [ "$status" -eq 0 ]; together
  # another key's
  other() { (export GNUPGHOME="$WORK/other"; mkdir -m 700 "$GNUPGHOME"; gpg --batch --quiet --pinentry-mode loopback --passphrase '' --quick-gen-key other ed25519 sign 1d; sign_as "$1" now); }
  new other "$WORK/bad"; refused "not signed with the key RoninOS PCs trust"
  # two signings mixed; another batch's; other lists under this batch's name; one file more
  new sign_as "$WORK/bad" now; cp "$WORK/bad/InRelease" "$WORK/i1"; sign_as "$WORK/bad" '1 day ago'; cp "$WORK/i1" "$WORK/bad/InRelease"; refused "not of the same lists"
  new sed -i 's/batch-20261228-1/batch-20261227-9/' "$WORK/bad/Release"; sign_as "$WORK/bad" now; refused "the signature is not batch-20261228-1's"
  new sed -i 's/ Packages$/ Packages.other/' "$WORK/bad/Release"; sign_as "$WORK/bad" now; refused "is not what this signs"
  new sign_as "$WORK/bad" now; cp "$WORK/site/latest/Packages" "$WORK/bad/"; refused "must have just these"
  # nor what another job of the run changed on the way
  put_at=$(begin; week; grep -n '^POST' "$FAKE/calls" | head -n1 | cut -d: -f1)
  begin; CUT=$put_at:before week; sign_as "$S/artifacts/resign-signed" '1 day ago'; week --failed
  echo "$output"; [ "$status" -ne 0 ]; [[ $output == *"is not what the job before made"* ]]; ! grep -v '^GET' "$FAKE/calls" || false
}

@test "with no InRelease, only what Release.gpg signs is signed again" {
  begin; i=$(jq -r 'to_entries[] | select(.value.name == "Release") | .key' "$FAKE/assets.json")
  jq 'map_values(select(.name != "InRelease"))' "$FAKE/assets.json" > "$WORK/x"; cp "$WORK/x" "$FAKE/assets.json"
  sed -i 's/^Label: .*/Label: Other/' "$FAKE/$i"; cp "$FAKE/assets.json" "$WORK/before"
  week; echo "$output"; [ "$status" -ne 0 ]; [[ $output == *"does not check out"* ]]; [[ $output == *"sign=skipped put=skipped"* ]]
  cmp "$WORK/before" "$FAKE/assets.json"
  # nor when there is no signature at all
  jq 'map_values(select(.name != "Release.gpg"))' "$FAKE/assets.json" > "$WORK/x"; cp "$WORK/x" "$FAKE/assets.json"; cp "$WORK/x" "$WORK/before"
  week; echo "$output"; [ "$status" -ne 0 ]; [[ $output == *"no signature to check against"* ]]
  cmp "$WORK/before" "$FAKE/assets.json"
}

@test "the job with the key signs only what that key signed before" {
  # were the job before to hand it anything else, digest and all
  begin; week; [ "$status" -eq 0 ]; d=$WORK/lists; cp -r "$S/artifacts/resign-lists" "$d"
  sign() { rm -rf "${WORK:?}/signed"; run tools/publish-apt.sh --resign-sign "$d" "$WORK/signed" "${1:-batch-20261228-1}"; echo "$output"; }
  sign; [ "$status" -eq 0 ]
  sign batch-20261229-1; [ "$status" -ne 0 ]
  printf '\nPackage: evil\n' >> "$d/Packages"; sign; [ "$status" -ne 0 ]; [[ $output == *"changed since it was signed"* ]]
  cp "$S/artifacts/resign-lists/Packages" "$d/"; sed -i 's/^Label: .*/Label: Other/' "$d/InRelease"
  sign; [ "$status" -ne 0 ]; [[ $output == *"does not check out with the signing key"* ]]
  cp "$S/artifacts/resign-lists/InRelease" "$d/"; echo x > "$d/Sources"; sign; [ "$status" -ne 0 ]; [ -z "$(ls -A "$WORK/signed")" ]
}

@test "the weekly run tries again by itself, says once that it could not, and the issue goes once it could" {
  begin; week; cp "$FAKE/calls" "$WORK/all"
  # GitHub back within the wait: the same run ends well, from wherever it was
  for n in 1 $(grep -nE '^(POST|DELETE|PATCH)' "$WORK/all" | cut -d: -f1); do
    begin; touch "$S/back"; CUT=$n:after week; [ "$status" -eq 0 ]; together; [ "$(cat "$S/slept")" = 60 ]; [ ! -e "$S/issues" ]
  done
  # not back: three tries, and one issue, kept until it could
  begin; CUT=1:before week; [ "$status" -ne 0 ]; [ "$(grep -c ^GET "$FAKE/calls")" -eq 3 ]; [[ $output == *"fetch=failure sign=skipped put=skipped say=success"* ]]
  CUT=1:before week; [ "$status" -ne 0 ]; [ "$(grep -c '^issue create' "$S/issues.log")" = 1 ]; grep -q '^issue edit' "$S/issues.log"
  grep -q 'actions/runs/1' "$S/issues"; grep -q 'reading what is out: failure' "$S/issues"
  week --failed; [ "$status" -eq 0 ]; together; [ ! -e "$S/issues" ]; grep -q '^issue close' "$S/issues.log"
  # the job that says it has no key
  ! sed -n '/^  say:/,$p' .github/workflows/resign-apt.yml | grep -E 'secrets\.|environment:' || false
}
