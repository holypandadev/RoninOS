#!/usr/bin/env bats
# The daily check moves the RoninOS kernel by itself (tools/watch/kernel.py), by the rules the owner approved
# on 21 Dec: which release, with which changes and when, from faked kernel.org, CachyOS and Debian answers.

setup() { W=$(mktemp -d); }
teardown() { rm -rf "$W"; }

# due <pinned version> <pinned tag> <today> <python list of (tag, day)> [<list of (kernel.org's release, day)>]:
# "<release> <tag>" to move to, or nothing
due() {
  python3 -I - "$1" "$2" "$3" "$4" "${5:-[]}" <<'PY'
import sys, datetime; sys.dont_write_bytecode = True; sys.path.insert(0, 'tools/watch'); import kernel
day = lambda s: datetime.datetime.fromisoformat(s + 'T12:00:00+00:00')
have, tag, now, tags, org = sys.argv[1:]
out = kernel.due(have, tag, [(t, day(d)) for t, d in eval(tags)], day(now), {v: day(d) for v, d in eval(org)})
print(' '.join(out[0]) if out else '')
PY
}

@test "a new release of the kernel's series is taken once CachyOS's tag for it is 3 days old" {
  t="[('cachyos-7.3.10-1','2026-12-20'),('cachyos-7.3.11-1','2026-12-25')]"
  [ -z "$(due 7.3.10 cachyos-7.3.10-1 2026-12-27 "$t")" ]
  [ "$(due 7.3.10 cachyos-7.3.10-1 2026-12-28 "$t")" = "7.3.11 cachyos-7.3.11-1" ]
}

@test "a second revision of the same release starts the 3 days again, from it" {
  t="[('cachyos-7.3.11-1','2026-12-25'),('cachyos-7.3.11-2','2026-12-27')]"
  [ -z "$(due 7.3.10 cachyos-7.3.10-1 2026-12-28 "$t")" ]
  [ "$(due 7.3.10 cachyos-7.3.10-1 2026-12-30 "$t")" = "7.3.11 cachyos-7.3.11-2" ]
  # the release before it, settled, does not wait for the newest one
  t="[('cachyos-7.3.11-1','2026-12-20'),('cachyos-7.3.12-1','2026-12-27')]"
  [ "$(due 7.3.10 cachyos-7.3.10-1 2026-12-28 "$t")" = "7.3.11 cachyos-7.3.11-1" ]
  # a second revision of the release RoninOS has counts too
  [ "$(due 7.3.10 cachyos-7.3.10-1 2026-12-28 "[('cachyos-7.3.10-2','2026-12-22')]")" = "7.3.10 cachyos-7.3.10-2" ]
}

@test "a new series comes in at its first stable release (owner 25 Dec), never a release candidate or an older series" {
  t="[('cachyos-7.4.0-1','2026-12-21'),('cachyos-7.4.0-3','2026-12-24'),('cachyos-7.5-rc1-1','2027-01-01'),('cachyos-6.18.80-1','2027-01-01')]"
  [ -z "$(due 7.3.10 cachyos-7.3.10-1 2027-01-20 "$t")" ]
  [ "$(due 7.3.10 cachyos-7.3.10-1 2027-01-20 "[('cachyos-7.3.12-1','2027-01-10'),('cachyos-7.4.3-1','2027-01-15')]")" = "7.4.3 cachyos-7.4.3-1" ]
  [ "$(due 7.3.10 cachyos-7.3.10-1 2027-01-20 "[('cachyos-7.4.0-3','2026-12-24'),('cachyos-7.4.1-1','2027-01-15')]")" = "7.4.1 cachyos-7.4.1-1" ]
  # 7.4.3 not settled yet: the series RoninOS has goes on
  [ "$(due 7.3.10 cachyos-7.3.10-1 2027-01-16 "[('cachyos-7.3.12-1','2027-01-10'),('cachyos-7.4.3-1','2027-01-15')]")" = "7.3.12 cachyos-7.3.12-1" ]
}

@test "kernel.org goes on with a series CachyOS left: each release 3 days old comes in, with the changes RoninOS has (owner 25 Dec)" {
  # 7.3.11 came out on 23 Dec, with CachyOS already on 7.4
  t="[('cachyos-7.3.10-1','2026-12-20'),('cachyos-7.4.0-3','2026-12-24')]" o="[('7.3.11','2026-12-23')]"
  [ -z "$(due 7.3.10 cachyos-7.3.10-1 2026-12-25 "$t" "$o")" ]
  [ "$(due 7.3.10 cachyos-7.3.10-1 2026-12-26 "$t" "$o")" = "7.3.11 cachyos-7.3.10-1" ]
  # releases one after the other do not start the wait again: the newest one 3 days old
  o="[('7.3.11','2026-12-23'),('7.3.12','2026-12-25'),('7.3.13','2026-12-27')]"
  [ "$(due 7.3.10 cachyos-7.3.10-1 2026-12-28 "$t" "$o")" = "7.3.12 cachyos-7.3.10-1" ]
  # nothing newer: nothing to do, day after day
  [ -z "$(due 7.3.12 cachyos-7.3.10-1 2026-12-28 "$t" "[]")" ]
  # the newest changes of the series, once they are 3 days old
  t="[('cachyos-7.3.10-1','2026-12-20'),('cachyos-7.3.11-1','2026-12-24')]"
  [ "$(due 7.3.10 cachyos-7.3.10-1 2026-12-28 "$t" "$o")" = "7.3.12 cachyos-7.3.11-1" ]
}

@test "a release CachyOS has a tag for waits for it, and one that comes later is a new build of the same release" {
  o="[('7.3.11','2026-12-23')]"
  # the release is 3 days old, its tag is not
  [ -z "$(due 7.3.10 cachyos-7.3.10-1 2026-12-26 "[('cachyos-7.3.11-1','2026-12-25')]" "$o")" ]
  [ "$(due 7.3.10 cachyos-7.3.10-1 2026-12-28 "[('cachyos-7.3.11-1','2026-12-25')]" "$o")" = "7.3.11 cachyos-7.3.11-1" ]
  # RoninOS has 7.3.11 already, with the changes made for 7.3.10
  [ -z "$(due 7.3.11 cachyos-7.3.10-1 2026-12-29 "[('cachyos-7.3.11-1','2026-12-28')]")" ]
  [ "$(due 7.3.11 cachyos-7.3.10-1 2026-12-31 "[('cachyos-7.3.11-1','2026-12-28')]")" = "7.3.11 cachyos-7.3.11-1" ]
}

@test "the kernel never goes back: newer changes for an older release go on the release RoninOS has" {
  [ "$(due 7.3.11 cachyos-7.3.10-1 2026-12-31 "[('cachyos-7.3.10-2','2026-12-26')]")" = "7.3.11 cachyos-7.3.10-2" ]
  # nor its changes: a listing without the newest tag
  [ -z "$(due 7.3.11 cachyos-7.3.11-2 2026-12-31 "[('cachyos-7.3.11-1','2026-12-26'),('cachyos-7.3.10-5','2026-12-26')]")" ]
  tree 7.3.11
  sed -i 's/^version = "7.3.10"/version = "7.3.12"/' "$W/kernel/kernel.toml"; git -C "$W" -c user.name=t -c user.email=t@t commit -qam newer
  run move 7.3.11; echo "$output"; [ "$status" -ne 0 ]; [[ $output == *"older than RoninOS's"* ]]
  [ -z "$(git -C "$W" status --porcelain -- kernel tools packages)" ]
}

# choose <today> <tags> <series Debian has> [<kernel.org's releases>] [<those the changes do not fit>]:
# "<release> <tag>", then what a person has to know
# PART: the part being tried (tools/watch/next-part.sh)
choose() {
  python3 -I - "$1" "$2" "$3" "${4:-[]}" "${5:-}" <<'PY'
import sys, os, datetime; sys.dont_write_bytecode = True; sys.path.insert(0, 'tools/watch'); import kernel
day = lambda s: datetime.datetime.fromisoformat(s + 'T12:00:00+00:00')
now, tags, has, org, bad = sys.argv[1:]
kernel.debian_config = lambda series: ('u', 'n', 's') if series in has.split() else None
to, why = kernel.choose('7.3.10', 'cachyos-7.3.10-1', [(t, day(d)) for t, d in eval(tags)], day(now), {v: day(d) for v, d in eval(org)},
                        lambda version, tag: '--- net/x.c\n@@ -1 +1 @@\n-a\n+b' if version in bad.split() else None, os.environ.get('PART'))
print(' '.join(to) if to else '-'); print('\n'.join(why) or '-')
PY
}

@test "a new series Debian has no config of yet does not stop the one RoninOS has, and is said (review 23 Dec)" {
  t="[('cachyos-7.3.14-1','2027-01-10'),('cachyos-7.4.3-1','2027-01-10')]"
  run choose 2027-01-20 "$t" ""; echo "$output"; [ "$status" -eq 0 ]
  [ "${lines[0]}" = "7.3.14 cachyos-7.3.14-1" ]
  [[ ${lines[1]} == "kernel: 7.4.3-1 is ready"*"Debian"*"7.4"*"7.3 series goes on"* ]]
  # nothing newer in its own series: nothing to move to, still said
  run choose 2027-01-20 "[('cachyos-7.4.3-1','2027-01-10')]" ""
  [ "${lines[0]}" = - ]
  [[ ${lines[1]} == *"Debian"* ]]
  # two series ahead, the first of them ready: that one
  run choose 2027-03-20 "[('cachyos-7.3.14-1','2027-01-10'),('cachyos-7.4.9-1','2027-03-10'),('cachyos-7.5.3-1','2027-03-10')]" 7.4
  [ "${lines[0]}" = "7.4.9 cachyos-7.4.9-1" ]
  # Debian has it: it comes in, nothing to say; and Debian is not asked for a release of the same series
  run choose 2027-01-20 "$t" 7.4
  [ "$output" = $'7.4.3 cachyos-7.4.3-1\n-' ]
  run choose 2027-01-20 "[('cachyos-7.3.14-1','2027-01-10')]" ""
  [ "$output" = $'7.3.14 cachyos-7.3.14-1\n-' ]
}

@test "a new series that fails a test does not stop the fixes of the one RoninOS has: each is tried on its own" {
  t="[('cachyos-7.3.12-1','2027-01-10'),('cachyos-7.4.1-1','2027-01-10')]"
  [ "$(PART=kernel-series choose 2027-01-20 "$t" 7.4)" = $'7.4.1 cachyos-7.4.1-1\n-' ]
  [ "$(PART=kernel choose 2027-01-20 "$t" 7.4)" = $'7.3.12 cachyos-7.3.12-1\n-' ]
  # one of them alone
  [ "$(PART=kernel-series choose 2027-01-20 "[('cachyos-7.3.12-1','2027-01-10')]" 7.4)" = $'-\n-' ]
  [ "$(PART=kernel choose 2027-01-20 "[('cachyos-7.4.1-1','2027-01-10')]" 7.4)" = $'-\n-' ]
  # what main() leaves for the next step, and what each part's own run moves
  tree 7.3.11; sed -i 's/^WAIT_DAYS = .*/WAIT_DAYS = -9999/' "$W/tools/watch/kernel.py"; mkdir -p "$W/out"
  go() { (cd "$W" && python3 -I - "$W/web" $1 <<'PY'
import sys, os; sys.dont_write_bytecode = True; sys.path.insert(0, 'tools/watch'); import kernel
web = sys.argv.pop(1)
kernel.get = lambda url, accept=None: open(os.path.join(web, os.path.basename(url)), 'rb').read()
kernel.debian_config = lambda series: ('u', 'n', 's')
now = kernel.datetime.datetime.now(kernel.datetime.timezone.utc)
late = os.environ.get('LATE')
kernel.org_releases = lambda have: {'7.3.12': now - kernel.datetime.timedelta(days=20)} if late else {}
if late: kernel.clashes = lambda version, tag: 'x.c'
kernel.cachyos_tags = lambda: [('cachyos-7.3.11-1', now), ('cachyos-7.4.1-1', now)]
kernel.move = lambda version, tag: [f'{version} {tag}']
kernel.main()
PY
  ); }
  go
  [ "$(cat "$W/out/kernel-next")" = "kernel-series kernel" ]
  [ ! -e "$W/out/kernel-waits" ]
  # a release that is late is said, whatever else a person has to know
  LATE=1 go
  [ "$(wc -l < "$W/out/kernel-waits")" -ge 2 ]
  grep -q '^kernel: Linux 7.3.12 came out more than 14 days ago and has not come in' "$W/out/kernel-waits"
  for x in kernel-series/7.4.1 kernel/7.3.11; do
    rm -f "$W"/out/*; WATCH_ONLY=${x%/*} go move
    [ "$(cat "$W/out/watch.md")" = "- ${x#*/} cachyos-${x#*/}-1" ]
    [ "$(cat "$W/out/watch-parts")" = "${x%/*}" ]
  done
}

@test "a release the changes do not fit stays out, its clash is said, and the newest one they do fit comes in" {
  o="[('7.3.11','2026-12-23'),('7.3.12','2026-12-25')]"
  run choose 2026-12-30 "[]" "" "$o" 7.3.12; echo "$output"; [ "$status" -eq 0 ]
  [ "${lines[0]}" = "7.3.11 cachyos-7.3.10-1" ]
  [[ $output == *"Linux 7.3.12 does not come in"*"kernel/resolved/"*'```diff'*"net/x.c"*"+b"*'```'* ]]
  run choose 2026-12-30 "[]" "" "$o" "7.3.11 7.3.12"
  [ "${lines[0]}" = - ]
  [[ $output == *"Linux 7.3.12 does not"*"Linux 7.3.11 does not"* ]]
  # the notice is public: it does not name where the changes come from
  ! grep -qi cachyos <<<"$(tail -n +2 <<<"$output")" || false
  # a tag of the release's own is not compared: it was made on it
  run choose 2026-12-30 "[('cachyos-7.3.12-1','2026-12-26')]" "" "$o" 7.3.12
  [ "$output" = $'7.3.12 cachyos-7.3.12-1\n-' ]
}

@test "what keeps a new series out is said on the kernel's issue, with whether the one RoninOS has still gets fixes" {
  # kernel.py leaves it before upstream.py makes the report, and its move takes the same choice
  w=.github/workflows/watch.yml
  [ "$(grep -n 'tools/watch/kernel.py ||' $w | cut -d: -f1)" -lt "$(grep -n 'tools/watch/upstream.py versions.toml' $w | cut -d: -f1)" ]
  [ "$(grep -c '= choose(have, tag, ' tools/watch/kernel.py)" = 1 ]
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
  # a clash takes several lines: one entry of the list all the same
  printf 'kernel: Linux 7.3.15 does not come in\n\n```diff\n+b\n```\nkernel: and this\n' > out/kernel-waits
  [ "$(report goes-on | grep -c .)" = 5 ]
  python3 -I - "$root" <<'PY'
import sys; sys.dont_write_bytecode = True; sys.path.insert(0, sys.argv[1] + '/tools/watch'); import upstream as u, json
u.get = lambda url, accept=None: json.dumps({'releases': [{'version': '7.3.14'}]} if 'kernel.org' in url else [{'tag_name': 'cachyos-7.3.14-1'}]).encode()
assert len(u.kernel_report('k')) == 2, u.kernel_report('k')
PY
  rm out/kernel-waits
  [ -z "$(report ended)" ]
}

# kernel.org's files of a release, signed with the test's key: <version> <day> <what net/x.c has>
release_of() {
  rm -rf "$W/linux-$1"; mkdir -p "$W/linux-$1/net"; echo hi > "$W/linux-$1/Makefile"; printf '%s\n' $3 > "$W/linux-$1/net/x.c"
  find "$W/linux-$1" -exec touch -d "$2 10:00:00 UTC" {} +
  tar -C "$W" -cf "$W/web/linux-$1.tar" "linux-$1"; rm -f "$W/web/linux-$1.tar.sign" "$W/web/linux-$1.tar.xz"
  gpg -q --homedir "$W/gpg" --batch --armor --detach-sign -o "$W/web/linux-$1.tar.sign" "$W/web/linux-$1.tar"
  xz "$W/web/linux-$1.tar"
}
# CachyOS's: <tag> <what net/x.c has>
tag_of() {
  rm -rf "$W/$1"; mkdir -p "$W/$1/net"; echo hi > "$W/$1/Makefile"; printf '%s\n' $2 > "$W/$1/net/x.c"
  tar -C "$W" -czf "$W/web/$1.tar.gz" "$1"; rm -f "$W/web/$1.tar.gz.asc"
  gpg -q --homedir "$W/gpg" --batch --armor --detach-sign -o "$W/web/$1.tar.gz.asc" "$W/web/$1.tar.gz"
}
# A tree with the kernel's files, a signing key of the test's own, and the downloads of <version> faked
tree() { # <version>
  git ls-files -z kernel tools/kernel tools/base-image packages/linux-roninos tools/watch versions.toml | xargs -0 cp --parents -t "$W"
  cp tools/watch/kernel.py "$W/tools/watch/"
  # with 7.3.10-3 in it, whatever kernel RoninOS has by now: these tests move from there
  python3 -I - "$W" <<'PY'
import re, sys
org = '"https://cdn.kernel.org/pub/linux/kernel/v7.x/linux-7.3.10.tar.xz"'
pins = {("linux", "version"): '"7.3.10"', ("linux", "url"): org, ("cachyos", "tag"): '"cachyos-7.3.10-1"',
        ("base", "version"): '"7.3.10"', ("base", "url"): org, ("config", "path"): '"usr/lib/modules/7.3.4+deb13-amd64/config"',
        ("config", "url"): '"http://deb.debian.org/debian/pool/main/l/linux/linux-base-7.3.4%2bdeb13-amd64_7.3.4-1%7ebpo13%2b1_amd64.deb"',
        ("package", "revision"): "3"}
path, section, out = sys.argv[1] + "/kernel/kernel.toml", "", []
for line in open(path):
    if m := re.match(r"\[(\w+)\]", line):
        section = m[1]
    elif (m := re.match(r"(\w+) = ", line)) and (section, m[1]) in pins:
        line = f"{m[1]} = {pins.pop((section, m[1]))}\n"
    out.append(line)
assert not pins, pins
open(path, "w").writelines(out)
control = sys.argv[1] + "/packages/linux-roninos/debian/control"
said, n = re.subn(r"7\.\d+\.[\d.]+-roninos \(= [\d.-]+\)", "7.3.10.3-roninos (= 7.3.10-3)", open(control).read())
assert n == 2, n
open(control, "w").write(said)
PY
  mkdir -p "$W/web" "$W/gpg"; chmod 700 "$W/gpg"
  gpg -q --homedir "$W/gpg" --batch --passphrase '' --quick-gen-key 'test <t@t>' ed25519 sign never 2>/dev/null
  rm "$W"/kernel/keys/*.asc
  for r in kernel cachyos; do gpg --homedir "$W/gpg" --armor --export > "$W/kernel/keys/$r-TEST.asc"; done
  release_of "$1" 2026-12-24 "a b c d e f g h"; tag_of "cachyos-$1-1" "a b c d e f g h ours"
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
move() { # <version> [<tag>]
  (cd "$W" && python3 -I - "$1" "$W/web" "${2:-cachyos-$1-1}" <<'PY'
import sys, os; sys.dont_write_bytecode = True; sys.path.insert(0, 'tools/watch'); import kernel
version, web, tag = sys.argv[1:]
kernel.get = lambda url, accept=None: open(os.path.join(web, os.path.basename(url)), 'rb').read()
deb = 'linux-base-7.4.3-amd64_7.4.3-1_amd64.deb'
kernel.debian_config = lambda series: ('http://d/' + deb, '7.4.3-amd64', kernel.sha(kernel.get(deb)))
kernel.upstream.registry_digest = lambda *a: 'sha256:' + 'e' * 64
kernel.move(version, tag)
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

@test "moving to a release CachyOS has no tag for: its changes stay pinned with the release they were made on" {
  tree 7.3.11; release_of 7.3.10 2026-12-19 "a b c d e f g h"; tag_of cachyos-7.3.10-1 "a b c d e f g h ours"
  release_of 7.3.11 2026-12-20 "a b c d e f g h"
  run move 7.3.11 cachyos-7.3.10-1; echo "$output"; [ "$status" -eq 0 ]
  [ "$(toml linux version)/$(toml base version)/$(toml cachyos tag)/$(toml package revision)" = 7.3.11/7.3.10/cachyos-7.3.10-1/1 ]
  [ "$(toml base sha256)" = "$(sha256sum < "$W/web/linux-7.3.10.tar.xz" | cut -c1-64)" ]
  [ "$(toml base url)" = https://cdn.kernel.org/pub/linux/kernel/v7.x/linux-7.3.10.tar.xz ]
  # the three signatures the build checks
  [ "$(ls "$W/kernel/signatures" | tr '\n' ' ')" = "cachyos-7.3.10-1.tar.gz.asc linux-7.3.10.tar.sign linux-7.3.11.tar.sign " ]
  git -C "$W" -c user.name=t -c user.email=t@t commit -qam moved
  git -C "$W" ls-files --error-unmatch kernel/signatures/linux-7.3.10.tar.sign kernel/signatures/linux-7.3.11.tar.sign
  # CachyOS's own tag for it comes later: the same release, built again
  run move 7.3.11; echo "$output"; [ "$status" -eq 0 ]
  [ "$(toml linux version)/$(toml base version)/$(toml cachyos tag)/$(toml package revision)" = 7.3.11/7.3.11/cachyos-7.3.11-1/2 ]
  [ "$(ls "$W/kernel/signatures" | tr '\n' ' ')" = "cachyos-7.3.11-1.tar.gz.asc linux-7.3.11.tar.sign " ]
}

@test "a release less than 3 days old by its own signed date is not taken, whatever the list said" {
  tree 7.3.11; release_of 7.3.10 2026-12-19 "a b"; tag_of cachyos-7.3.10-1 "a b ours"
  release_of 7.3.11 "$(date -u -d '-1 day' +%F)" "a b"
  run move 7.3.11 cachyos-7.3.10-1; echo "$output"; [ "$status" -ne 0 ]; [[ $output == *"not 3 days old"* ]]
  [ -z "$(git -C "$W" status --porcelain -- kernel tools packages)" ]
}

@test "whether the changes fit is asked before anything is built, on the real files of the three archives" {
  tree 7.3.11; release_of 7.3.10 2026-12-19 "a b c d e f g h"; tag_of cachyos-7.3.10-1 "a b c d ours e f g h"
  ask() { (cd "$W" && mkdir -p out && python3 -I - "$W/web" <<'PY'
import sys, os; sys.dont_write_bytecode = True; sys.path.insert(0, 'tools/watch'); import kernel
kernel.get = lambda url, accept=None: open(os.path.join(sys.argv[1], os.path.basename(url)), 'rb').read()
print(kernel.clashes('7.3.11', 'cachyos-7.3.10-1'))
PY
  ); }
  [ "$(ask)" = None ]
  release_of 7.3.11 2026-12-23 "a b c d theirs e f g h"
  run ask; echo "$output"; [ "$status" -eq 0 ]
  [[ $output == *"net/x.c"*"+ours"* ]]
  [ -z "$(ls "$W/out")" ]
}

@test "kernel.org's releases of the series come from its list of files, with the date inside each archive" {
  tree 7.3.11; printf 'x\n%064d  linux-7.3.10.tar.xz\n%064d  linux-7.3.11.tar.xz\n%064d  linux-7.4.1.tar.xz\n%064d  patch-7.3.12.xz\n' 1 2 3 4 > "$W/web/sha256sums.asc"
  list() { python3 -I - "$W/web" "$1" <<'PY'
import sys, os, lzma; sys.dont_write_bytecode = True; sys.path.insert(0, 'tools/watch'); import kernel
at = lambda url: open(os.path.join(sys.argv[1], os.path.basename(url)), 'rb').read()
kernel.get = lambda url, accept=None: at(url)
kernel.began = lambda url: lzma.decompress(at(url))[:4096]
print(*(f'{v} {d}' for v, d in kernel.org_releases(sys.argv[2]).items()))
PY
  }
  [ "$(list 7.3.10)" = "7.3.11 2026-12-24 10:00:00+00:00" ]
  [ -z "$(list 7.3.11)" ]
  # a list that does not even have RoninOS's is not one to go by
  run list 7.3.9; [ "$status" -ne 0 ]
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
  PATH="$W/bin:$PATH" GITHUB_REPOSITORY=o/r KERNEL=${KERNELS:-kernel} tools/watch/next-part.sh "$1" "$2" "$W/parts" "$4"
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
  # a new series first, then RoninOS's own, whatever became of the first
  [ "$(KERNELS="kernel-series kernel" next '' '' 'zed' failure 0)" = "kernel-series kernel" ]
  [ "$(next kernel-series kernel kernel-series failure 0)" = "kernel " ]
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
  try() { PATH="$W/bin:$PATH" GITHUB_REPOSITORY=o/r KERNEL=${KERNELS:-kernel} tools/watch/next-part.sh '' '' "$W/parts" success; }
  K="Daily update check (kernel)"
  echo "[$(run_of "$K" cancelled '-2 hours'), $(run_of "$K" failure '-30 hours'), $(run_of 'Daily update check (zed)' failure '-1 hour')]" > "$RUNS"
  [ "$(try)" = "kernel " ]
  # one that failed, passed or is still going was a try
  for c in failure success ""; do
    echo "[$(run_of "$K" cancelled '-1 hour'), $(run_of "$K" "$c" '-2 hours')]" > "$RUNS"
    [ -z "$(try)" ] || { echo "tried again after: $c"; false; }
  done
  # one part's run says nothing of the other
  [ "$(KERNELS="kernel-series kernel" try)" = "kernel-series " ]
}

@test "the daily check builds the candidate's kernel with the Kernel workflow, on main, where its CI and ISO look for it" {
  python3 -I - <<'PY'
import re
w = open('.github/workflows/watch.yml').read()
assert 'tools/watch/kernel.py move' in w
assert 'if [ "$WATCH_ONLY" = kernel ] || [ "$WATCH_ONLY" = kernel-series ]; then' in w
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
assert "if: needs.detect.outputs.branch != '' && startsWith(inputs.only, 'kernel')" in k
assert 'gh workflow run kernel.yml -R "$GITHUB_REPOSITORY" --ref main -f ref="$BRANCH"' in k
y = open('.github/workflows/kernel.yml').read()
# every checkout is the candidate's; run by hand on main it is no push, so it is built twice and compared
assert y.count('uses: actions/checkout@') == y.count('ref: ${{ inputs.ref }}') == 3
PY
  # a run of the Kernel workflow on main is the one get.sh waits for, and takes, in the daily check
  grep -q '.head_branch == "main" and .head_repository_id == .repository_id' tools/kernel/get.sh
}
