#!/usr/bin/env bats
# The daily check moves the desktop by itself too (tools/watch/upstream.py; owner 22 Dec: kernel, drivers,
# security and desktop updates depend on nobody): which version and when, with the answers faked.

setup() { W=$(mktemp -d); }
teardown() { rm -rf "$W"; }

settled() { # <pinned> <today> <python list of (version, day)>: the version to move to, or nothing
  python3 -I - "$1" "$2" "$3" <<'PY'
import sys, datetime; sys.dont_write_bytecode = True; sys.path.insert(0, 'tools/watch'); import upstream
day = lambda s: datetime.datetime.fromisoformat(s + 'T12:00:00+00:00')
have, now, rel = sys.argv[1:]
print(upstream.settled(have, [(v, day(d)) for v, d in eval(rel)], day(now)) or '')
PY
}

@test "a fix release of the desktop is taken once it is 3 days old" {
  r="[('2.2.1','2026-12-18'),('2.2.0','2026-12-17')]"
  [ -z "$(settled 2.2.0 2026-12-20 "$r")" ]
  [ "$(settled 2.2.0 2026-12-21 "$r")" = 2.2.1 ]
  [ -z "$(settled 2.2.1 2026-12-30 "$r")" ]
}

@test "a new series of the desktop waits for its first fix release" {
  [ -z "$(settled 2.2.1 2027-02-20 "[('2.3.0','2027-02-01'),('2.2.1','2026-12-18')]")" ]
  # meanwhile the fixes of the one RoninOS has go on
  [ "$(settled 2.2.1 2027-02-20 "[('2.3.0','2027-02-01'),('2.2.2','2027-01-18')]")" = 2.2.2 ]
  [ "$(settled 2.2.1 2027-02-20 "[('2.3.1','2027-02-10'),('2.3.0','2027-02-01')]")" = 2.3.1 ]
}

# The tree with GitHub and sid faked: DMS 2.2.9 (its runtime 0.4.99; TAGS: the tags of that commit), matugen 4.2.9,
# Hyprland and plugins <sid>
look() { # <hyprland in sid> <plugins in sid> [WATCH_ONLY]
  git ls-files -z versions.toml packages/roninos-snap packages/dms packages/dms-greeter packages/dux-qt-runtime packages/matugen kernel tools/base-image | xargs -0 cp --parents -t "$W"
  rm -rf "$W/out"; local src=$PWD
  (cd "$W" && WATCH_ONLY="${3:-}" python3 -I - "$src" "$1" "$2" <<'PY'
import sys, os, json, datetime; sys.dont_write_bytecode = True
src, hypr, plug = sys.argv[1:]
sys.path.insert(0, src + '/tools/watch'); import upstream as u
old = datetime.datetime(2026, 1, 1, tzinfo=datetime.timezone.utc)
rel = {'dux-shell': '2.2.9', 'dux-greeter': '2.2.9', 'dux-search': '2.2.9', 'dux-gop': '2.2.9', 'matugen': '4.2.9'}
u.github_releases = lambda url: [(rel[url.split('/')[4]], old)]
u.sid_version = lambda source, suite='unstable': {'hyprland': hypr, 'hyprland-plugins': plug}.get(source, '0.0.1-1')
u.github_latest = u.codeberg_latest = u.gnome_latest = lambda url: '0.0.1'
u.sha256 = lambda url: 'f' * 64
def get(url, accept=None):
    if 'contents/dux-qt-runtime?ref=v2.2.9' in url: return b'{"type": "submodule", "sha": "abc"}'
    if 'dux-qt-runtime/tags' in url: return json.dumps([{'name': 'v0.5.0', 'commit': {'sha': 'zzz'}}, *({'name': t, 'commit': {'sha': 'abc'}} for t in os.environ.get('TAGS', 'v0.4.99').split())]).encode()
    return b'[]'
u.get = get
sys.argv = ['upstream.py', 'versions.toml']; u.main()
PY
  )
}
entry_here() { sed -n "s|^dsc = .*/$1_\\([0-9.]*\\).*|\\1|p" versions.toml; } # the version RoninOS has of a source
entry() { python3 -I -c "import tomllib; print(tomllib.load(open('$W/versions.toml','rb'))['$1']['$2']['$3'])"; }

@test "DMS, its login screen and the runtime its source names move together, as one part" {
  run look 0.0.1-1 0.0.1-1; echo "$output"; [ "$status" -eq 0 ]
  [ "$(entry files dms version) $(entry files dms-greeter version) $(entry pkg dux-qt-runtime version)" = "2.2.9 2.2.9 0.4.99" ]
  [ "$(grep -c '^dms$' "$W/out/watch-parts")" -eq 1 ]
  ! grep -qxE 'dms-greeter|dux-qt-runtime' "$W/out/watch-parts" || false
  for p in dms dms-greeter; do
    # the shell needs RoninOS's patch in the runtime (its requests one at a time); the login screen, any
    ours=; [ $p != dms ] || ours=+roninos1
    grep -qF "libdux-qt-runtime0 (>= 0.4.99$ours)" "$W/packages/$p/debian/control"
    [ "$(dpkg-parsechangelog -l "$W/packages/$p/debian/changelog" -S Version)" = 2.2.9+roninos1 ]
  done
  [ "$(dpkg-parsechangelog -l "$W/packages/dux-qt-runtime/debian/changelog" -S Version)" = 0.4.99+roninos1 ]
  [ "$(entry files matugen version)" = 4.2.9 ]; grep -qx matugen "$W/out/watch-parts"
  # nothing left for a person to try
  [ ! -s "$W/out/upstream-report.md" ]
}

@test "one part alone: only DMS, all of it" {
  run look 0.99.1-1 0.99.0-1 dms; echo "$output"; [ "$status" -eq 0 ]
  [ "$(cat "$W/out/watch-parts")" = dms ]
  [ "$(entry pkg dux-qt-runtime version)" = 0.4.99 ]
  [ "$(entry files matugen version)" != 4.2.9 ]
}

@test "the runtime DMS's source names moves only to a plain version: a tag of any other shape is passed over" {
  TAGS='1.0.0" v0.4.99' run look 0.0.1-1 0.0.1-1 dms; echo "$output"; [ "$status" -eq 0 ]
  [ "$(entry pkg dux-qt-runtime version)" = 0.4.99 ]
  # none that is a version: DMS stays whole, and the check says it could not look at it
  TAGS='1.0.0" 1.0.0$(id)' run look 0.0.1-1 0.0.1-1 dms; echo "$output"; [ "$status" -eq 0 ]
  grep -qF 'names a dux-qt-runtime with no version' <<<"$output"
  [ "$(entry files dms version)" != 2.2.9 ]; [ "$(entry pkg dux-qt-runtime version)" != 0.4.99 ]
}

@test "Hyprland moves with the plugins built for its series, from sid, and never to a series' first release" {
  run look 0.99.1-1 0.99.0-1 hyprland; echo "$output"; [ "$status" -eq 0 ]
  [ "$(cat "$W/out/watch-parts")" = hyprland ]
  [[ $(entry deb hyprland dsc) == */hyprland_0.99.1-1.dsc ]]
  [[ $(entry deb hyprland-plugins dsc) == */hyprland-plugins_0.99.0-1.dsc ]]
  # the plugins are not there yet, or the series has no fix release: both wait
  for v in "0.99.1-1 0.57.0-1" "0.99.0-1 0.99.0-1"; do
    run look $v hyprland; [ "$status" -eq 0 ]
    [ ! -s "$W/out/watch-parts" ]
    [[ $(entry deb hyprland dsc) != *0.99* ]]
    [[ $(entry deb hyprland-plugins dsc) != *0.99* ]]
  done
}

@test "with Hyprland, what is built for that exact build gets a version of its own, or apt would hold it all back" {
  rev() { entry deb hyprland-plugins rev; }
  snap=$(dpkg-parsechangelog -l packages/roninos-snap/debian/changelog -S Version)
  have=$(entry_here hyprland); plug=$(entry_here hyprland-plugins); next="${have%.*}.$((${have##*.} + 1))"
  # a fix release of Hyprland alone: the plugins are the same source, built again
  run look "$next+ds-1" "$plug-1" hyprland; echo "$output"; [ "$status" -eq 0 ]
  [ "$(cat "$W/out/watch-parts")" = hyprland ]
  [ "$(rev)" -gt "$(python3 -I -c "import tomllib; print(tomllib.load(open('versions.toml','rb'))['deb']['hyprland-plugins']['rev'])")" ]
  v=$(dpkg-parsechangelog -l "$W/packages/roninos-snap/debian/changelog" -S Version)
  dpkg --compare-versions "$v" gt "$snap"
  # and roninos-snap builds with that Hyprland, not with the one before nor with the next
  grep -qF "hyprland-dev (>= $next+ds-1~roninos13+1), hyprland-dev (<< ${have%.*}.$((${have##*.} + 2)))," "$W/packages/roninos-snap/debian/control"
  # the plugins move too: their new version is enough
  run look 0.99.1-1 0.99.0-1 hyprland; echo "$output"; [ "$status" -eq 0 ]
  grep -qF "hyprland-dev (>= 0.99.1-1~roninos13+1), hyprland-dev (<< 0.99.2)," "$W/packages/roninos-snap/debian/control"
  # Hyprland stays: so does roninos-snap
  run look 0.0.1-1 0.0.1-1; echo "$output"; [ "$status" -eq 0 ]
  cmp packages/roninos-snap/debian/changelog "$W/packages/roninos-snap/debian/changelog"
}

@test "roninos-modules builds Nvidia 580 from the very file RoninOS ships its -dkms package from" {
  python3 -I - <<'PY'
import tomllib
v = tomllib.load(open('versions.toml', 'rb'))
f, = [f for f in v['files']['roninos-modules']['fetch'] if f['dest'] == 'fetched/nvidia-kernel-dkms.deb']
ship, = [l.split() for l in open('packages/roninos-nvidia-legacy/mirror.list') if '/nvidia-kernel-dkms_' in l]
assert [f['url'], f['sha256'], v['files']['roninos-modules']['version']] == ship, (f, ship)
PY
}
