#!/usr/bin/env bats
# The daily check moves the RoninOS kernel by itself (tools/watch/kernel.py), by the rules the owner approved
# on 21 Dec: which release and when, from faked kernel.org, CachyOS and Debian answers.

setup() { W=$(mktemp -d); }
teardown() { rm -rf "$W"; }

# due <pinned version> <pinned tag> <today> <python list of (tag, day)>: the tag to move to, or nothing
due() {
  python3 -I - "$1" "$2" "$3" "$4" <<'PY'
import sys, datetime; sys.path.insert(0, 'tools/watch'); import kernel
day = lambda s: datetime.datetime.fromisoformat(s + 'T12:00:00+00:00')
have, tag, now, tags = sys.argv[1:]
print(kernel.due(have, tag, [(t, day(d)) for t, d in eval(tags)], day(now)) or '')
PY
}

@test "a new release of the kernel's series is taken once CachyOS's tag for it is 3 days old" {
  t="[('cachyos-7.3.10-1','2026-12-20'),('cachyos-7.3.11-1','2026-12-25')]"
  [ -z "$(due 7.3.10 cachyos-7.3.10-1 2026-12-27 "$t")" ]
  [ "$(due 7.3.10 cachyos-7.3.10-1 2026-12-28 "$t")" = cachyos-7.3.11-1 ]
}

@test "a second revision of the same release starts the 3 days again, from it" {
  t="[('cachyos-7.3.11-1','2026-12-25'),('cachyos-7.3.11-2','2026-12-27')]"
  [ -z "$(due 7.3.10 cachyos-7.3.10-1 2026-12-28 "$t")" ]
  [ "$(due 7.3.10 cachyos-7.3.10-1 2026-12-30 "$t")" = cachyos-7.3.11-2 ]
  # the release before it, settled, does not wait for the newest one
  t="[('cachyos-7.3.11-1','2026-12-20'),('cachyos-7.3.12-1','2026-12-27')]"
  [ "$(due 7.3.10 cachyos-7.3.10-1 2026-12-28 "$t")" = cachyos-7.3.11-1 ]
  # a second revision of the release RoninOS has counts too
  [ "$(due 7.3.10 cachyos-7.3.10-1 2026-12-28 "[('cachyos-7.3.10-2','2026-12-22')]")" = cachyos-7.3.10-2 ]
}

@test "a new series comes in at its third release, never earlier, and never a release candidate or an older series" {
  t="[('cachyos-7.4.0-1','2026-12-21'),('cachyos-7.4.2-1','2027-01-10'),('cachyos-7.5-rc1-1','2027-01-01'),('cachyos-6.18.80-1','2027-01-01')]"
  [ -z "$(due 7.3.10 cachyos-7.3.10-1 2027-01-20 "$t")" ]
  [ "$(due 7.3.10 cachyos-7.3.10-1 2027-01-20 "[('cachyos-7.3.12-1','2027-01-10'),('cachyos-7.4.3-1','2027-01-15')]")" = cachyos-7.4.3-1 ]
  # 7.4.3 not settled yet: the series RoninOS has goes on
  [ "$(due 7.3.10 cachyos-7.3.10-1 2027-01-16 "[('cachyos-7.3.12-1','2027-01-10'),('cachyos-7.4.3-1','2027-01-15')]")" = cachyos-7.3.12-1 ]
}

# choose <today> <tags> <series Debian has>: the tag, then what a person has to know
choose() {
  python3 -I - "$1" "$2" "$3" <<'PY'
import sys, datetime; sys.path.insert(0, 'tools/watch'); import kernel
day = lambda s: datetime.datetime.fromisoformat(s + 'T12:00:00+00:00')
now, tags, has = sys.argv[1:]
kernel.debian_config = lambda series: ('u', 'n', 's') if series in has.split() else None
tag, why = kernel.choose('7.3.10', 'cachyos-7.3.10-1', [(t, day(d)) for t, d in eval(tags)], day(now))
print(tag or '-'); print(why or '-')
PY
}

@test "a new series Debian has no config of yet does not stop the one RoninOS has, and is said (review 23 Dec)" {
  t="[('cachyos-7.3.14-1','2027-01-10'),('cachyos-7.4.3-1','2027-01-10')]"
  run choose 2027-01-20 "$t" ""; echo "$output"; [ "$status" -eq 0 ]
  [ "${lines[0]}" = cachyos-7.3.14-1 ]
  [[ ${lines[1]} == "kernel: 7.4.3-1 is ready"*"Debian"*"7.4"*"7.3 series goes on"* ]]
  # nothing newer in its own series: nothing to move to, still said
  run choose 2027-01-20 "[('cachyos-7.4.3-1','2027-01-10')]" ""
  [ "${lines[0]}" = - ]
  [[ ${lines[1]} == *"Debian"* ]]
  # two series ahead, the first of them ready: that one
  run choose 2027-03-20 "[('cachyos-7.3.14-1','2027-01-10'),('cachyos-7.4.9-1','2027-03-10'),('cachyos-7.5.3-1','2027-03-10')]" 7.4
  [ "${lines[0]}" = cachyos-7.4.9-1 ]
  # Debian has it: it comes in, nothing to say; and Debian is not asked for a release of the same series
  run choose 2027-01-20 "$t" 7.4
  [ "$output" = $'cachyos-7.4.3-1\n-' ]
  run choose 2027-01-20 "[('cachyos-7.3.14-1','2027-01-10')]" ""
  [ "$output" = $'cachyos-7.3.14-1\n-' ]
}

@test "what keeps a new series out is said on the kernel's issue, with whether the one RoninOS has still gets fixes" {
  # kernel.py leaves it before upstream.py makes the report, and its move takes the same choice
  w=.github/workflows/watch.yml
  [ "$(grep -n 'tools/watch/kernel.py ||' $w | cut -d: -f1)" -lt "$(grep -n 'tools/watch/upstream.py versions.toml' $w | cut -d: -f1)" ]
  grep -q '= choose(k\["linux"\]' tools/watch/kernel.py
  root=$PWD; mkdir -p "$W/out"; echo 'kernel: cachyos-7.4.3-1 is ready' > "$W/out/kernel-waits"; cd "$W"
  report() { python3 -I - "$root" "$1" <<'PY'
import sys, json; sys.path.insert(0, sys.argv[1] + '/tools/watch'); import upstream as u
def get(url, accept=None):
    if 'kernel.org' in url: return json.dumps({'releases': [{'version': '7.3.14', 'iseol': sys.argv[2] == 'ended'}]}).encode()
    return json.dumps([{'tag_name': t, 'published_at': '2026-12-20T00:00:00Z'} for t in ('cachyos-7.3.14-1', 'cachyos-7.4.3-1')]).encode()
u.get = get
open('k', 'w').write('[linux]\nversion = "7.3.14"\n')
print('\n'.join(u.kernel_report('k')))
PY
  }
  [ "$(report goes-on)" = 'kernel: cachyos-7.4.3-1 is ready' ]
  [ "$(report ended)" = $'kernel: cachyos-7.4.3-1 is ready\nkernel: the 7.3 series gets no more fixes from kernel.org (pinned: 7.3.14)' ]
  rm out/kernel-waits
  [ -z "$(report ended)" ]
}

# A tree with the kernel's files, a signing key of the test's own, and the downloads of <version> faked
tree() { # <version>
  git ls-files -z kernel tools/kernel tools/base-image packages/linux-roninos tools/watch versions.toml | xargs -0 cp --parents -t "$W"
  cp tools/watch/kernel.py "$W/tools/watch/"
  mkdir -p "$W/web" "$W/gpg"; chmod 700 "$W/gpg"
  gpg -q --homedir "$W/gpg" --batch --passphrase '' --quick-gen-key 'test <t@t>' ed25519 sign never 2>/dev/null
  rm "$W"/kernel/keys/*.asc
  for r in kernel cachyos; do gpg --homedir "$W/gpg" --armor --export > "$W/kernel/keys/$r-TEST.asc"; done
  mkdir "$W/linux-$1"; echo hi > "$W/linux-$1/Makefile"
  touch -d '2026-12-24 10:00:00 UTC' "$W/linux-$1/Makefile" "$W/linux-$1"
  tar -C "$W" -cf "$W/web/linux-$1.tar" "linux-$1"
  gpg -q --homedir "$W/gpg" --batch --armor --detach-sign -o "$W/web/linux-$1.tar.sign" "$W/web/linux-$1.tar"
  xz "$W/web/linux-$1.tar"; echo cachy > "$W/web/cachyos-$1-1.tar.gz"
  gpg -q --homedir "$W/gpg" --batch --armor --detach-sign -o "$W/web/cachyos-$1-1.tar.gz.asc" "$W/web/cachyos-$1-1.tar.gz"
  printf 'config of 7.4\n' > "$W/web/linux-base-7.4.3-amd64_7.4.3-1_amd64.deb"
  # the published repository, with the kernel people have
  mkdir -p "$W/repo" "$W/h/DEBIAN"; printf 'Package: linux-headers-7.3.9.1-roninos\nVersion: 1\nArchitecture: amd64\nMaintainer: t <t@t>\nDescription: t\n' > "$W/h/DEBIAN/control"
  dpkg-deb -b "$W/h" "$W/repo/linux-headers-7.3.9.1-roninos_1_amd64.deb" >/dev/null
  sed -i 's/^Package: .*/Package: linux-headers-roninos\nDepends: linux-headers-7.3.9.1-roninos (= 1)/' "$W/h/DEBIAN/control"
  dpkg-deb -b "$W/h" "$W/repo/linux-headers-roninos_1_amd64.deb" >/dev/null
  (cd "$W/repo" && apt-ftparchive packages . > Packages && apt-ftparchive release . > Release && gpg -q --homedir "$W/gpg" --batch --clearsign -o InRelease Release)
  gpg --homedir "$W/gpg" --export > "$W/repo.pgp"; export REPO_URL="file://$W/repo" REPO_KEYRING="$W/repo.pgp"
  git -C "$W" init -q; git -C "$W" add kernel tools packages versions.toml; git -C "$W" -c user.name=t -c user.email=t@t commit -qm base
}
move() { # <version>
  (cd "$W" && python3 -I - "$1" "$W/web" <<'PY'
import sys, os; sys.dont_write_bytecode = True; sys.path.insert(0, 'tools/watch'); import kernel
version, web = sys.argv[1:]
kernel.get = lambda url, accept=None: open(os.path.join(web, os.path.basename(url)), 'rb').read()
deb = 'linux-base-7.4.3-amd64_7.4.3-1_amd64.deb'
kernel.debian_config = lambda series: ('http://d/' + deb, '7.4.3-amd64', kernel.sha(kernel.get(deb)))
kernel.upstream.registry_digest = lambda *a: 'sha256:' + 'e' * 64
kernel.move(f'cachyos-{version}-1')
PY
  )
}
toml() { python3 -I -c "import tomllib; print(tomllib.load(open('$W/kernel/kernel.toml','rb'))['$1']['$2'])"; }

@test "moving the kernel: its files checked against their signatures, pinned by sha256, the packages renamed, a new key" {
  tree 7.3.11; k0=$("$W/tools/kernel/key.sh"); conf=$(toml config sha256)
  run move 7.3.11; echo "$output"; [ "$status" -eq 0 ]
  [ "$(toml linux version)" = 7.3.11 ]
  [ "$(toml linux url)" = https://cdn.kernel.org/pub/linux/kernel/v7.x/linux-7.3.11.tar.xz ]
  [ "$(toml linux sha256)" = "$(sha256sum < "$W/web/linux-7.3.11.tar.xz" | cut -c1-64)" ]
  [ "$(date -u -d "$(toml linux date)" +%FT%T)" = 2026-12-24T10:00:00 ]
  [ "$(toml cachyos tag)" = cachyos-7.3.11-1 ]
  [ "$(toml cachyos sha256)" = "$(sha256sum < "$W/web/cachyos-7.3.11-1.tar.gz" | cut -c1-64)" ]
  [ "$(toml package revision)" = 1 ]
  [ "$(toml config sha256)" = "$conf" ]     # the same series: the same config
  [ "$(ls "$W/kernel/signatures" | tr '\n' ' ')" = "cachyos-7.3.11-1.tar.gz.asc linux-7.3.11.tar.sign " ]
  grep -q '^Depends: ${misc:Depends}, linux-image-7.3.11.1-roninos (= 7.3.11-1)$' "$W/packages/linux-roninos/debian/control"
  grep -q '^Depends: ${misc:Depends}, linux-headers-7.3.11.1-roninos (= 7.3.11-1)$' "$W/packages/linux-roninos/debian/control"
  [ "$(dpkg-parsechangelog -l "$W/packages/linux-roninos/debian/changelog" -S Version)" = 7.3.11-1 ]
  grep -q "@sha256:$(printf 'e%.0s' $(seq 64))$" "$W/tools/base-image"
  # the drivers' modules are built for the kernel people had until now too (tools/kernel/previous.sh)
  grep -q "download/linux-headers-7.3.9.1-roninos_1_amd64.deb\", sha256 = \"$(sha256sum < "$W/repo/linux-headers-7.3.9.1-roninos_1_amd64.deb" | cut -c1-64)\", dest = \"fetched/linux-headers-previous.deb\"" "$W/versions.toml"
  # what push-candidate.sh commits (git commit -a) has the new signatures too
  run git -C "$W" diff --quiet; [ "$status" -eq 1 ]
  git -C "$W" -c user.name=t -c user.email=t@t commit -qam moved
  git -C "$W" ls-files --error-unmatch kernel/signatures/linux-7.3.11.tar.sign kernel/signatures/cachyos-7.3.11-1.tar.gz.asc
  [ "$("$W/tools/kernel/key.sh")" != "$k0" ]
}

@test "a published repository that does not answer stops no new kernel: the drivers keep the kernel before they had" {
  tree 7.3.11; export REPO_URL=http://127.0.0.1:9     # nobody listens there
  run move 7.3.11; echo "$output"; [ "$status" -eq 0 ]
  [[ $output == *"stays as it was pinned"* ]]
  [ "$(toml linux version)" = 7.3.11 ]
  git -C "$W" diff --quiet -- versions.toml
}

@test "a new series takes Debian's config of that series" {
  tree 7.4.3; run move 7.4.3; echo "$output"; [ "$status" -eq 0 ]
  [ "$(toml config url)" = http://d/linux-base-7.4.3-amd64_7.4.3-1_amd64.deb ]
  [ "$(toml config path)" = usr/lib/modules/7.4.3-amd64/config ]
}

@test "a kernel, or CachyOS's changes, signed by a key we do not have move nothing" {
  tree 7.3.11
  for f in linux-7.3.11.tar.sign cachyos-7.3.11-1.tar.gz.asc; do
    cp "$W/web/$f" "$W/kept"
    rm -rf "$W/other"; mkdir -m 700 "$W/other"
    gpg -q --homedir "$W/other" --batch --passphrase '' --quick-gen-key 'other <o@o>' ed25519 sign never 2>/dev/null
    echo x | gpg -q --homedir "$W/other" --batch --armor --detach-sign > "$W/web/$f"
    run move 7.3.11; echo "$output"; [ "$status" -ne 0 ]
    [[ $output == *"signature"* ]]
    [ -z "$(git -C "$W" status --porcelain -- kernel tools packages)" ]
    cp "$W/kept" "$W/web/$f"
  done
}

# next <only> <queue> <parts> <result> <kernel runs in the last 20 h>
next() {
  mkdir -p "$W/bin"; printf '#!/bin/sh\n[ %s = fails ] && exit 1\necho %s\n' "$5" "$5" > "$W/bin/gh"; chmod +x "$W/bin/gh"
  printf '%s\n' $3 > "$W/parts"
  PATH="$W/bin:$PATH" GITHUB_REPOSITORY=o/r KERNEL=cachyos-7.3.11-1 tools/watch/next-part.sh "$1" "$2" "$W/parts" "$4"
}

@test "a newer kernel is tried last and alone, whatever happened to the day's other updates, once a day" {
  [ "$(next '' '' 'zed uv' success 0)" = "kernel " ]
  [ "$(next '' '' '' success 0)" = "kernel " ]
  [ "$(next '' '' 'zed uv' failure 0)" = "zed uv,kernel" ]
  [ "$(next '' '' 'zed' failure 0)" = "kernel " ]
  [ "$(next zed uv,kernel zed failure 0)" = "uv kernel" ]
  [ "$(next uv kernel uv success 0)" = "kernel " ]
  # tried already, or GitHub does not say: the next day's check
  [ -z "$(next '' '' 'zed uv' success 1)" ]
  [ -z "$(next '' '' 'zed uv' success fails)" ]
  [ "$(next '' '' 'zed uv' failure 1)" = "zed uv" ]
}

@test "a kernel run that was cancelled was no try: GitHub drops a waiting run when another check comes" {
  command -v jq >/dev/null
  mkdir -p "$W/bin"
  cat > "$W/bin/gh" <<'SH'
#!/bin/bash
while [ $# -gt 0 ]; do [ "$1" = -q ] && q=$2; shift; done
jq -r "$q" "$RUNS"
SH
  chmod +x "$W/bin/gh"; export RUNS=$W/runs.json; printf 'zed\n' > "$W/parts"
  run_of() { printf '{"displayTitle":"%s","conclusion":"%s","createdAt":"%s"}' "$1" "$2" "$(date -u -d "$3" +%Y-%m-%dT%H:%M:%SZ)"; }
  try() { PATH="$W/bin:$PATH" GITHUB_REPOSITORY=o/r KERNEL=cachyos-7.3.11-1 tools/watch/next-part.sh '' '' "$W/parts" success; }
  K="Daily update check (kernel)"
  echo "[$(run_of "$K" cancelled '-2 hours'), $(run_of "$K" failure '-30 hours'), $(run_of 'Daily update check (zed)' failure '-1 hour')]" > "$RUNS"
  [ "$(try)" = "kernel " ]
  # one that failed, passed or is still going was a try
  for c in failure success ""; do
    echo "[$(run_of "$K" cancelled '-1 hour'), $(run_of "$K" "$c" '-2 hours')]" > "$RUNS"
    [ -z "$(try)" ] || { echo "tried again after: $c"; false; }
  done
}

@test "the daily check builds the candidate's kernel with the Kernel workflow, on main, where its CI and ISO look for it" {
  python3 -I - <<'PY'
import re
w = open('.github/workflows/watch.yml').read()
assert 'tools/watch/kernel.py move' in w
assert 'KERNEL: ${{ needs.detect.outputs.kernel }}' in w
# next-part.sh tells the kernel's runs by this title
assert "run-name: Daily update check${{ inputs.only && format(' ({0})', inputs.only) || '' }}" in w
# started by a small job with that permission alone and no code of the candidate's: detect builds every
# package, so it cannot start workflows
job = lambda n: re.search(r'\n  ' + n + r':\n(.*?)(?=\n  \S|\Z)', w, re.S).group(1)
assert re.search(r'actions: read ', job('detect')) and 'actions: write' not in job('detect')
k = job('kernel')
assert re.search(r'permissions:\n      actions: write\n    \S', k), k
assert 'checkout' not in k
assert "if: needs.detect.outputs.branch != '' && inputs.only == 'kernel'" in k
assert 'gh workflow run kernel.yml -R "$GITHUB_REPOSITORY" --ref main -f ref="$BRANCH"' in k
y = open('.github/workflows/kernel.yml').read()
# every checkout is the candidate's; run by hand on main it is no push, so it is built twice and compared
assert y.count('uses: actions/checkout@') == y.count('ref: ${{ inputs.ref }}') == 3
PY
  # a run of the Kernel workflow on main is the one get.sh waits for, and takes, in the daily check
  grep -q '.head_branch == "main" and .head_repository_id == .repository_id' tools/kernel/get.sh
}
