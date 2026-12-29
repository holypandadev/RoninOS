#!/usr/bin/env bats
# tools/publish-apt.sh makes a signed flat apt repository; apt must trust it only when intact.

setup_file() {
  export WORK=$(mktemp -d) GNUPGHOME=$(mktemp -d)
  gpg --batch --quiet --pinentry-mode loopback --passphrase '' --quick-gen-key "RoninOS Test Key" ed25519 sign 1d
  export APT_SIGNING_KEY=$(gpg --batch --armor --export-secret-keys)
  gpg --batch --export > "$WORK/test-keyring.pgp"; chmod 755 "$WORK"; chmod 644 "$WORK/test-keyring.pgp"
  tools/build-package.sh packages/roninos-branding --out "$WORK/debs"
  export SITE="$WORK/site"; mkdir -p "$SITE"
  (cd "$SITE" && exec python3 -m http.server 8765 >/dev/null 2>&1) & echo $! > "$WORK/http.pid"
  sleep 1
  echo "deb [signed-by=$WORK/test-keyring.pgp] http://127.0.0.1:8765/latest/ ./" > /etc/apt/sources.list.d/roninos-test.list
}
teardown_file() {
  kill "$(cat "$WORK/http.pid")" 2>/dev/null || true
  rm -f /etc/apt/sources.list.d/roninos-test.list
  rm -rf "$WORK" "$GNUPGHOME"
}

@test "apt installs a package from a published batch" {
  APT_PUBLISH="local:$SITE" run tools/publish-apt.sh "$WORK/debs" batch-20261208-1
  [ "$status" -eq 0 ]
  apt-get update -qq   # Debian too: roninos-branding depends on Debian packages (plymouth)
  apt-get install -y -qq roninos-branding
  . /etc/os-release; [ "$ID" = roninos ]
}

@test "a batch's index says until when apt may trust it: 30 days after it was signed" {
  rel="$SITE/latest/Release"
  signed=$(date -d "$(sed -n 's/^Date: //p' "$rel")" +%s)
  until=$(date -d "$(sed -n 's/^Valid-Until: //p' "$rel")" +%s)
  [ $((until - signed)) -eq $((30 * 86400)) ]
}

@test "re-signing a batch moves its date on and changes nothing else; apt still trusts it" {
  APT_PUBLISH="local:$SITE" run tools/publish-apt.sh "$WORK/debs" batch-20261208-9
  [ "$status" -eq 0 ]
  cp "$SITE/batch-20261208-9/Release" "$WORK/Release.before"
  sleep 2
  APT_PUBLISH="local:$SITE" run tools/publish-apt.sh --resign batch-20261208-9
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  after="$SITE/batch-20261208-9/Release"
  diff <(grep -vE '^(Date|Valid-Until):' "$WORK/Release.before") <(grep -vE '^(Date|Valid-Until):' "$after")
  [ "$(date -d "$(sed -n 's/^Date: //p' "$after")" +%s)" -gt "$(date -d "$(sed -n 's/^Date: //p' "$WORK/Release.before")" +%s)" ]
  gpgv --keyring "$WORK/test-keyring.pgp" "$SITE/batch-20261208-9/InRelease"
  gpgv --keyring "$WORK/test-keyring.pgp" "$SITE/batch-20261208-9/Release.gpg" "$after"
  [ "$(readlink "$SITE/latest")" = batch-20261208-9 ]
  rm -f /var/lib/apt/lists/127.0.0.1*
  apt-get update -qq -o Dir::Etc::sourcelist=/etc/apt/sources.list.d/roninos-test.list -o Dir::Etc::sourceparts=- -o APT::Update::Error-Mode=any
}

@test "re-signing refuses a batch whose indexes changed since it was signed, and keeps the old signature" {
  # audit 2026-12-15: re-signing signed whatever the batch held, without checking it against before
  APT_PUBLISH="local:$SITE" run tools/publish-apt.sh "$WORK/debs" batch-20261208-5
  [ "$status" -eq 0 ]
  cp "$SITE/batch-20261208-5/InRelease" "$WORK/InRelease.before"
  printf '\nPackage: evil\nVersion: 1\nArchitecture: all\nFilename: ./evil.deb\n' >> "$SITE/batch-20261208-5/Packages"
  APT_PUBLISH="local:$SITE" run tools/publish-apt.sh --resign batch-20261208-5
  echo "$output"; [ "$status" -ne 0 ]
  grep -q 'changed since' <<<"$output"
  cmp "$WORK/InRelease.before" "$SITE/batch-20261208-5/InRelease"
}

@test "re-signing refuses a batch whose old signature does not check out" {
  APT_PUBLISH="local:$SITE" run tools/publish-apt.sh "$WORK/debs" batch-20261208-6
  [ "$status" -eq 0 ]
  cp "$SITE/batch-20261208-6/InRelease" "$WORK/InRelease.good"
  sed -i 's/^Label: RoninOS$/Label: Other/' "$SITE/batch-20261208-6/InRelease"
  APT_PUBLISH="local:$SITE" run tools/publish-apt.sh --resign batch-20261208-6
  echo "$output"; cp "$WORK/InRelease.good" "$SITE/batch-20261208-6/InRelease"   # later tests use it
  [ "$status" -ne 0 ]
  grep -q 'does not check out' <<<"$output"
}

@test "re-signing refuses a batch that is not there" {
  APT_PUBLISH="local:$SITE" run tools/publish-apt.sh --resign batch-20990101-1
  [ "$status" -ne 0 ]
}

@test "a workflow re-signs the latest batch every week with the key from the secrets" {
  w=.github/workflows/resign-apt.yml
  grep -qE "cron: '[^']+'" "$w"
  grep -q 'tools/publish-apt.sh --resign latest' "$w"
  grep -q 'secrets.APT_SIGNING_KEY' "$w"
}

@test "the signing key never lands in the published files" {
  ! grep -rq "PRIVATE KEY" "$SITE" || false
}

@test "apt refuses a tampered package index" {
  cp "$SITE/latest/Packages" "$WORK/Packages.good"
  sed -i 's/^Description: .*/Description: tampered/' "$SITE/latest/Packages"; rm -f "$SITE/latest/Packages.xz"
  rm -f /var/lib/apt/lists/127.0.0.1*
  run apt-get update -o Dir::Etc::sourcelist=/etc/apt/sources.list.d/roninos-test.list -o Dir::Etc::sourceparts=- -o APT::Update::Error-Mode=any
  cp "$WORK/Packages.good" "$SITE/latest/Packages"
  [ "$status" -ne 0 ]
}

@test "a batch still uploading does not affect users of the latest batch" {
  mkdir -p "$SITE/batch-20261208-2"; cp "$SITE/latest/InRelease" "$SITE/batch-20261208-2/"
  apt-get update -qq   # Debian too: roninos-branding depends on Debian packages (plymouth)
  apt-get install -y -qq --reinstall roninos-branding
}

@test "a batch publishes the app catalogue and icons of the packages that ship AppStream data" {
  tools/build-package.sh tests/fixtures/app-dummy --out "$WORK/debs"
  APT_PUBLISH="local:$SITE" run tools/publish-apt.sh "$WORK/debs" batch-20261208-3
  [ "$status" -eq 0 ]
  zcat "$SITE/latest/Components-amd64.xml.gz" | grep -q '<pkgname>app-dummy</pkgname>'
  zcat "$SITE/latest/Components-amd64.xml.gz" | grep -q '<id>org.roninos.DummyApp</id>'
  ! zcat "$SITE/latest/Components-amd64.xml.gz" | grep -q 'roninos-branding' || false
  tar -tzf "$SITE/latest/icons-64x64.tar.gz" | grep -q 'org.roninos.DummyApp.png'
  grep -q ' Components-amd64.xml.gz$' "$SITE/latest/Release"
  grep -q ' icons-64x64.tar.gz$' "$SITE/latest/Release"
  # apt downloads both with RoninHub's index targets
  cp packages/roninhub/data/apt/50roninhub-appstream /etc/apt/apt.conf.d/
  rm -f /var/lib/apt/lists/127.0.0.1*
  apt-get update -o Dir::Etc::sourcelist=/etc/apt/sources.list.d/roninos-test.list -o Dir::Etc::sourceparts=- -qq
  rm -f /etc/apt/apt.conf.d/50roninhub-appstream
  ls /var/lib/apt/lists/127.0.0.1*_Components-amd64.xml*
  ls /var/lib/apt/lists/127.0.0.1*_icons-64x64.tar*
}

@test "a batch without AppStream data publishes an empty app catalogue" {
  d=$(mktemp -d); cp "$WORK"/debs/roninos-branding_*.deb "$d/"
  APT_PUBLISH="local:$SITE" run tools/publish-apt.sh "$d" batch-20261208-4
  [ "$status" -eq 0 ]
  zcat "$SITE/latest/Components-amd64.xml.gz" | grep -q '<components'
  ! zcat "$SITE/latest/Components-amd64.xml.gz" | grep -q '<component ' || false
}

@test "the publish job installs every tool publish-apt.sh runs, AppStream compose included" {
  # 2026-12-11: the runner lacked appstreamcli's compose add-on and the first batch was not published
  step=$(sed -n '/name: Install apt tooling/,/^ *- name:/p' .github/workflows/publish.yml)
  grep -q 'appstreamcli compose' tools/publish-apt.sh
  grep -qw appstream-compose <<<"$step"
  grep -qw appstream <<<"$step"
}

@test "a version with ~ downloads: file names in the batch are the ones GitHub serves" {
  # 2026-12-12: GitHub stores release assets with ~ turned into ., so apt got 404 for every
  # RoninOS rebuild (~roninos13) while the index still named the ~ file
  d=$(mktemp -d); mkdir -p "$d/p/DEBIAN" "$d/debs"
  printf 'Package: roninos-tilde-test\nVersion: 1.0-1~roninos13+1\nArchitecture: all\nMaintainer: t <t@t>\nDescription: t\n' > "$d/p/DEBIAN/control"
  dpkg-deb -b "$d/p" "$d/debs/roninos-tilde-test_1.0-1~roninos13+1_all.deb" >/dev/null
  # mirrored Debian files keep the URL's encoding (%7e, %2b); GitHub turns % into . as well
  sed -i 's/^Package: .*/Package: roninos-pct-test/; s/^Version: .*/Version: 2.0-1~bpo13+1/' "$d/p/DEBIAN/control"
  dpkg-deb -b "$d/p" "$d/debs/roninos-pct-test_2.0-1%7ebpo13%2b1_all.deb" >/dev/null
  APT_PUBLISH="local:$d/site" run tools/publish-apt.sh "$d/debs" batch-20261212-1
  [ "$status" -eq 0 ]
  n=0
  for f in $(sed -n 's|^Filename: ./||p' "$d/site/latest/Packages"); do
    # only characters a GitHub asset name keeps as they are, and the file is there under that name
    [[ $f =~ ^[A-Za-z0-9._+-]+$ ]] || { echo "index names $f"; false; }
    [ -f "$d/site/latest/$f" ]; n=$((n + 1))
  done
  [ "$n" -eq 2 ]
  grep -q '^Filename: ./roninos-pct-test_2.0-1.bpo13+1_all.deb$' "$d/site/latest/Packages"
  grep -q '^Version: 1.0-1~roninos13+1$' "$d/site/latest/Packages"
}

# --- the source code of the copyleft programs RoninOS ships as finished binaries (audit 2026-12-12)

list_sources() { # what publish-sources.sh would publish: <entry> <kind> <file> <url> <sha256>, tab-separated
  # (a local target and a fetch that fails: an older script without --list publishes nothing anywhere)
  SOURCES_PUBLISH="local:$BATS_TEST_TMPDIR/never" SOURCES_FETCH=false tools/publish-sources.sh --list "$@"
}

@test "every program shipped as an upstream binary under a copyleft licence lists its source code" {
  # fnm GPL-3, matugen GPL-2, Zed GPL-3/AGPL-3, Firefox MPL-2.0 (with LGPL parts), PeaZip LGPL-3;
  # and the copyleft programs built here from an upstream tarball (audit 18 Dec: dux-qt-runtime's
  # LGPL-3 source was not kept): dux-qt-runtime and textual-image LGPL-3, adw-gtk3 LGPL-2.1,
  # Darkly GPL-2+, Decibels GPL-3; the sid rebuilds with copyleft code (audit 18 Dec, second round):
  # Quickshell LGPL-3, v4l2loopback GPL-2+, xone GPL-2+, Hyprland (an LGPL-2.1+ protocol), libinput
  # (a GPL-2 header); the Bibata cursors in roninos-themes, GPL-3, shipped as rendered files.
  # Each with the sha256 its download must have: what publish-sources.sh would publish, read from it
  run list_sources
  echo "$output"; [ "$status" -eq 0 ]
  run python3 - "$output" <<'PY'
import re, sys
need = {"pkg.fnm", "files.matugen", "files.zed", "mirrorset.firefox", "mirror.peazip", "pkg.dux-qt-runtime",
        "pkg.python3-textual-image", "pkg.adw-gtk3", "pkg.darkly", "pkg.decibels", "deb.quickshell",
        "deb.v4l2loopback", "deb.xone-dkms", "deb.hyprland", "deb.libinput", "deb.plymouth", "deb.gnome-keyring", "deb.qt6-svg", "deb.xdg-desktop-portal-hyprland", "files.roninos-themes"}
rows = [l.split("\t") for l in sys.argv[1].splitlines() if l]
assert all(len(r) == 5 and re.fullmatch(r"[0-9a-f]{64}", r[4]) for r in rows), rows
have = {r[0] for r in rows}
print("no source:", sorted(need - have)) if need - have else None
# a sid rebuild publishes its whole Debian source package: the .dsc and the files it lists
assert all(r[1] == "dsc" and r[2].endswith(".dsc") for r in rows if r[0].startswith("deb.")), rows
assert any(r[0] == "files.roninos-themes" and "Bibata_Cursor" in r[3] for r in rows)
raise SystemExit(1 if need - have else 0)
PY
  echo "$output"; [ "$status" -eq 0 ]
  # the names publish-sources.sh gives them: GitHub's for a tag archive, {v1} for GNOME's folders
  run list_sources
  v=$(python3 -c 'import tomllib;print(tomllib.load(open("versions.toml","rb"))["pkg"]["fnm"]["version"])')
  [[ $output == *$'\tfnm-v'"$v"$'.tar.gz\thttps://github.com/Schniz/fnm/archive/refs/tags/v'"$v"$'.tar.gz\t'* ]]
  g=$(python3 -c 'import tomllib;print(tomllib.load(open("versions.toml","rb"))["pkg"]["decibels"]["version"])')
  [[ $output == *$'\tdecibels-'"$g"$'.tar.xz\thttps://download.gnome.org/sources/decibels/'"${g%%.*}/decibels-$g"$'.tar.xz\t'* ]]
  f=$(python3 -c 'import tomllib;print(tomllib.load(open("versions.toml","rb"))["mirrorset"]["firefox"]["version"])')
  [[ $output == *$'\tfirefox-'"$f"$'.source.tar.xz\thttps://archive.mozilla.org/pub/firefox/releases/'"$f/source/firefox-$f"$'.source.tar.xz\t'* ]]
}

sources_fixture() { # $d: versions.toml with a templated source and a sid rebuild's, a fake site, a fake download
  d=$(mktemp -d); mkdir -p "$d/web"
  # the fake download: a file of $d/web by its name, else the URL itself; logs each URL
  printf '#!/bin/sh\necho "$1" >> %s/fetched\nf=%s/web/${1##*/}\nif [ -f "$f" ]; then cp "$f" "$2"; else echo "$1" > "$2"; fi\n' "$d" "$d" > "$d/fetch"
  chmod +x "$d/fetch"
  sum() { printf '%s\n' "$1" | sha256sum | cut -c1-64; }
  P=https://deb.debian.org/debian/pool/main/q/q
  printf 'Format: 3.0 (quilt)\nSource: q\nChecksums-Sha256:\n %s 40 q_1.0.orig.tar.gz\n %s 40 q_1.0-1.debian.tar.xz\n' \
    "$(sum "$P/q_1.0.orig.tar.gz")" "$(sum "$P/q_1.0-1.debian.tar.xz")" > "$d/web/q_1.0-1.dsc"
  cat > "$d/versions.toml" <<EOF
[pkg.a]
version = "1.2.3.4"
source = ["https://example.org/a/{v1}/a-{v}.tar.gz", "https://github.com/o/a/archive/refs/tags/v{v3}.tar.gz"]
source_sha256 = { "https://example.org/a/1/a-1.2.3.4.tar.gz" = "$(sum https://example.org/a/1/a-1.2.3.4.tar.gz)", "https://github.com/o/a/archive/refs/tags/v1.2.3.tar.gz" = "$(sum https://github.com/o/a/archive/refs/tags/v1.2.3.tar.gz)" }

[deb.q]
dsc = "$P/q_1.0-1.dsc"
sha256 = "$(sha256sum < "$d/web/q_1.0-1.dsc" | cut -c1-64)"
source = "dsc"

[deb.p]
dsc = "https://deb.debian.org/debian/pool/main/p/p/p_1-1.dsc"
sha256 = "$(printf 0%.0s {1..64})"
EOF
  # the kernel's sources (kernel/kernel.toml)
  K=https://cdn.kernel.org/pub/linux/kernel/v7.x/linux-7.3.10.tar.xz C=https://github.com/CachyOS/linux/releases/download/c-1/c-1.tar.gz
  printf '[linux]\nurl = "%s"\nsha256 = "%s"\n\n[cachyos]\nurl = "%s"\nsha256 = "%s"\n' "$K" "$(sum "$K")" "$C" "$(sum "$C")" > "$d/kernel.toml"
  printf '\n[base]\nurl = "%s"\nsha256 = "%s"\n' "$K" "$(sum "$K")" >> "$d/kernel.toml"
}

publish_fixture() { VERSIONS_FILE="$d/versions.toml" KERNEL_FILE="$d/kernel.toml" SOURCES_PUBLISH="local:$d/site" SOURCES_FETCH="$d/fetch" tools/publish-sources.sh; }

@test "publish-sources.sh puts each pinned version's source next to the packages, once; a sid rebuild's whole source package" {
  sources_fixture
  run publish_fixture
  echo "$output"; [ "$status" -eq 0 ]
  [ "$(ls "$d/site" | sort | tr '\n' ' ')" = "a-1.2.3.4.tar.gz a-v1.2.3.tar.gz c-1.tar.gz linux-7.3.10.tar.xz q_1.0-1.debian.tar.xz q_1.0-1.dsc q_1.0.orig.tar.gz " ]
  grep -qx "$K" "$d/site/linux-7.3.10.tar.xz"         # the kernel's: kernel.org's release and CachyOS's tag
  grep -qx https://example.org/a/1/a-1.2.3.4.tar.gz "$d/site/a-1.2.3.4.tar.gz"
  grep -qx https://github.com/o/a/archive/refs/tags/v1.2.3.tar.gz "$d/site/a-v1.2.3.tar.gz"
  grep -qx "$P/q_1.0.orig.tar.gz" "$d/site/q_1.0.orig.tar.gz"
  cmp "$d/web/q_1.0-1.dsc" "$d/site/q_1.0-1.dsc"
  ! grep -q '/p_' "$d/fetched" || false                # a sid rebuild without source = "dsc" is not published
  [ "$(grep -c linux-7.3.10 "$d/fetched")" = 1 ]
  n=$(wc -l < "$d/fetched")
  run publish_fixture
  [ "$status" -eq 0 ]
  [ "$(wc -l < "$d/fetched")" = "$n" ]              # already there: nothing fetched again
  # CachyOS's changes were made on another release: its source is needed to build the kernel again
  B=${K/7.3.10/7.3.9}; sed -i "/^\[base\]/,\$ { s|^url = .*|url = \"$B\"|; s|^sha256 = .*|sha256 = \"$(sum "$B")\"| }" "$d/kernel.toml"
  run publish_fixture
  echo "$output"; [ "$status" -eq 0 ]
  grep -qx "$B" "$d/site/linux-7.3.9.tar.xz"
}

@test "publish-sources.sh publishes no source that is not its pinned sha256 (audit 18 Dec)" {
  # a source with another sha256 than its pin
  sources_fixture
  sed -i "s|\(\"https://example.org/a/1/a-1.2.3.4.tar.gz\" = \"\)[0-9a-f]*|\1$(printf 1%.0s {1..64})|" "$d/versions.toml"
  run publish_fixture
  echo "$output"; [ "$status" -ne 0 ]; [[ $output == *"a-1.2.3.4.tar.gz"*"sha256"* ]]
  [ ! -e "$d/site/a-1.2.3.4.tar.gz" ]
  # a source whose pinned version has no sha256 (a version moved without one)
  sources_fixture
  sed -i 's/^version = "1.2.3.4"/version = "1.2.3.5"/' "$d/versions.toml"
  run publish_fixture
  echo "$output"; [ "$status" -ne 0 ]; [[ $output == *"no pinned sha256"*"a-1.2.3.5.tar.gz"* ]]
  [ ! -e "$d/site/a-1.2.3.5.tar.gz" ]
  # a .dsc that is not the pinned one
  sources_fixture
  echo ' 0000 1 evil.tar.gz' >> "$d/web/q_1.0-1.dsc"
  run publish_fixture
  echo "$output"; [ "$status" -ne 0 ]; [[ $output == *"q_1.0-1.dsc"*"sha256"* ]]
  [ ! -e "$d/site/q_1.0-1.dsc" ]; [ ! -e "$d/site/evil.tar.gz" ]
  # a file of the source package that is not the one its .dsc lists
  sources_fixture
  echo changed > "$d/web/q_1.0.orig.tar.gz"
  run publish_fixture
  echo "$output"; [ "$status" -ne 0 ]; [[ $output == *"q_1.0.orig.tar.gz"*"sha256"* ]]
  [ ! -e "$d/site/q_1.0.orig.tar.gz" ]; [ ! -e "$d/site/q_1.0-1.dsc" ]
}

@test "publish-upstream.sh keeps a copy of every pinned upstream file, named by its sha256, once" {
  d=$(mktemp -d)
  printf '#!/bin/sh\necho "$1" >> %s/fetched\necho "$1" > "$2"\n' "$d" > "$d/fetch"; chmod +x "$d/fetch"
  UPSTREAM_PUBLISH="local:$d/site" UPSTREAM_FETCH="$d/fetch" run tools/publish-upstream.sh
  echo "$output"; [ "$status" -eq 0 ]
  read -r url sum < <(python3 -c 'import tomllib;e=tomllib.load(open("versions.toml","rb"))["pkg"]["game-devices-udev"];print(e["url"],e["sha256"])')
  grep -qx "$url" "$d/site/$sum"
  read -r url sum < <(python3 -c 'import tomllib;e=tomllib.load(open("versions.toml","rb"))["files"]["dms"]["fetch"][0];print(e["url"],e["sha256"])')
  grep -qx "$url" "$d/site/$sum"
  # the whole lists copied from other sites too: Firefox from Mozilla, the Nvidia drivers from NVIDIA
  # (audit 2026-12-16: 103 and 109 files were downloaded on every build with no copy)
  for l in mirror/firefox.list packages/roninos-nvidia/mirror.list packages/roninos-nvidia-legacy/mirror.list; do
    while read -r url sum _; do
      case $url in \#*|"") continue ;; esac
      grep -qx "$url" "$d/site/$sum" || { echo "no copy of $url"; false; }
    done < "$l"
  done
  # Debian's pool has snapshot.debian.org behind it: backports are not copied
  read -r url sum _ < <(grep -v '^#' mirror/backports.list | head -n 1)
  [ ! -e "$d/site/$sum" ]
  n=$(wc -l < "$d/fetched")
  UPSTREAM_PUBLISH="local:$d/site" UPSTREAM_FETCH="$d/fetch" run tools/publish-upstream.sh
  [ "$status" -eq 0 ]
  [ "$(wc -l < "$d/fetched")" = "$n" ]              # already there: nothing fetched again
  # a site that does not answer stops nothing: the copy is taken on the next publish
  printf '#!/bin/sh\nexit 1\n' > "$d/fail"; chmod +x "$d/fail"
  UPSTREAM_PUBLISH="local:$d/other" UPSTREAM_FETCH="$d/fail" run tools/publish-upstream.sh
  [ "$status" -eq 0 ]; [[ $output == *"not copied"* ]]
}

@test "the upstream copies are published with each batch and can never become \"latest\"" {
  grep -q 'tools/publish-upstream.sh' .github/workflows/publish.yml
  grep -q -- '--latest=false' tools/publish-upstream.sh
  grep -q -- '--prerelease' tools/publish-upstream.sh
  grep -q 'releases/download/upstream' tools/fetch-pinned
}

@test "the source URLs of the pinned versions exist upstream" {
  # (network) every file publish-sources.sh would publish answers; a sid rebuild's .dsc is read for its files
  run list_sources
  echo "$output"; [ "$status" -eq 0 ]
  run python3 -I - "$output" <<'PY'
import re, sys, urllib.request
def ask(url, method="HEAD"):
    with urllib.request.urlopen(urllib.request.Request(url, method=method, headers={"User-Agent": "roninos-build"}), timeout=60) as r:
        return r.read()
bad = []
for entry, kind, file, url, sha in (l.split("\t") for l in sys.argv[1].splitlines() if l):
    try:
        if kind == "dsc":
            dsc = ask(url, "GET").decode()
            for name in re.findall(r"^ [0-9a-f]{64} [0-9]+ (\S+)$", dsc.split("Checksums-Sha256:", 1)[1], re.M):
                ask(url.rsplit("/", 1)[0] + "/" + name)
        else:
            ask(url)
    except Exception as e:
        bad.append(f"{entry}: {url}: {e}")
print("\n".join(bad)); raise SystemExit(1 if bad else 0)
PY
  echo "$output"; [ "$status" -eq 0 ]
}

@test "each package batch points to the source code; the sources release can never become \"latest\"" {
  grep -q 'releases/tag/sources' tools/publish-apt.sh
  grep -q -- '--latest=false' tools/publish-sources.sh
  grep -q -- '--prerelease' tools/publish-sources.sh
  grep -q 'tools/publish-sources.sh' .github/workflows/publish.yml
}

# --- every RoninOS PC asks .../releases/latest/download/ for updates: "latest" must stay a package batch

fake_gh() { # <tag GitHub calls latest> <tags, newest first...>
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  local latest=$1; shift
  {
    echo '#!/bin/sh'
    echo "echo \"\$*\" >> \"$BATS_TEST_TMPDIR/calls\""
    echo 'case "$*" in'
    echo "  *'release view'*) echo '$latest' ;;"
    echo "  *'release list'*) printf '%s\n' $* ;;"
    echo 'esac'
  } > "$BATS_TEST_TMPDIR/bin/gh"
  chmod +x "$BATS_TEST_TMPDIR/bin/gh"
}

@test "a release that takes \"latest\" from the package batches gives it back to the newest batch" {
  fake_gh roninos-1.0-iso roninos-1.0-iso sources batch-20261212-13 batch-20261212-12
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run tools/keep-batch-latest.sh holypandadev/RoninOS
  echo "$output"; [ "$status" -eq 0 ]
  grep -qx 'release edit batch-20261212-13 -R holypandadev/RoninOS --latest' "$BATS_TEST_TMPDIR/calls"
}

@test "while a package batch is \"latest\", nothing changes" {
  fake_gh batch-20261212-13 roninos-1.0-iso batch-20261212-13
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run tools/keep-batch-latest.sh holypandadev/RoninOS
  [ "$status" -eq 0 ]
  ! grep -q 'release edit' "$BATS_TEST_TMPDIR/calls" || false
}

@test "pruning old batches never deletes the one just published, whatever its number" {
  # audit 2026-12-15: the daily check published batch-20261215-9 after Publish packages' -22, and the
  # pruning, keeping the two highest numbers, deleted the batch it had just marked latest
  fake_gh batch-20261215-9 batch-20261215-9 batch-20261215-22 batch-20261215-21 sources
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run tools/prune-batches.sh holypandadev/RoninOS batch-20261215-9
  echo "$output"; [ "$status" -eq 0 ]
  ! grep -q 'delete batch-20261215-9 ' "$BATS_TEST_TMPDIR/calls" || false
  ! grep -q 'delete batch-20261215-22 ' "$BATS_TEST_TMPDIR/calls" || false
  grep -q 'release delete batch-20261215-21 ' "$BATS_TEST_TMPDIR/calls"
  ! grep -q 'delete sources' "$BATS_TEST_TMPDIR/calls" || false
}

@test "pruning with no other batch (the first one published) deletes nothing and does not fail" {
  # review 2026-12-15: the publish failed at its very end, after the batch was marked latest
  fake_gh batch-20261215-101500 batch-20261215-101500 sources
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run tools/prune-batches.sh holypandadev/RoninOS batch-20261215-101500
  echo "$output"; [ "$status" -eq 0 ]
  ! grep -q 'release delete' "$BATS_TEST_TMPDIR/calls" || false
  # and a list that cannot be read is still a failure
  printf '#!/bin/sh\nexit 1\n' > "$BATS_TEST_TMPDIR/bin/gh"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run tools/prune-batches.sh holypandadev/RoninOS batch-20261215-101500
  [ "$status" -ne 0 ]
}

@test "after a publish that was cut short, the next one keeps the batch people had, and nothing goes back to a draft" {
  # rehearsal 29 Dec: a publish killed while it uploaded left a draft, and one killed before marking its batch
  # left that batch. The next publish kept the newest of them and deleted the one people had until then
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  cat > "$BATS_TEST_TMPDIR/bin/gh" <<SH
#!/bin/sh
echo "\$*" >> "$BATS_TEST_TMPDIR/calls"
case "\$*" in
  *'release view'*) echo roninos-1.0-iso ;;
  *'release list'*) case "\$*" in *--exclude-drafts*) ;; *) echo batch-20261229-3 ;; esac
                    printf '%s\n' sources \$FULL batch-20261228-1 batch-20261227-1 ;;
esac
SH
  chmod +x "$BATS_TEST_TMPDIR/bin/gh"; export PATH="$BATS_TEST_TMPDIR/bin:$PATH" FULL="batch-20261229-4 batch-20261229-2"
  run tools/prune-batches.sh holypandadev/RoninOS batch-20261229-4 batch-20261228-1
  echo "$output"; cat "$BATS_TEST_TMPDIR/calls"; [ "$status" -eq 0 ]
  [ "$(sed -n 's/^release delete \([^ ]*\) .*/\1/p' "$BATS_TEST_TMPDIR/calls" | sort | xargs)" = "batch-20261227-1 batch-20261229-2 batch-20261229-3" ]
  # a draft has no tag, and asking to clean it up fails
  ! grep 'release delete batch-20261229-3 ' "$BATS_TEST_TMPDIR/calls" | grep -q -- --cleanup-tag || false
  # not told which one people had: the newest that is not a draft
  : > "$BATS_TEST_TMPDIR/calls"; FULL=batch-20261229-4 run tools/prune-batches.sh holypandadev/RoninOS batch-20261229-4
  [ "$(sed -n 's/^release delete \([^ ]*\) .*/\1/p' "$BATS_TEST_TMPDIR/calls" | sort | xargs)" = "batch-20261227-1 batch-20261229-3" ]
  # the list without drafts comes back empty, with no error: the batch people had stays all the same
  sed -i 's/\*--exclude-drafts\*) ;;/*--exclude-drafts*) exit 0 ;;/' "$BATS_TEST_TMPDIR/bin/gh"
  : > "$BATS_TEST_TMPDIR/calls"; run tools/prune-batches.sh holypandadev/RoninOS batch-20261229-4 batch-20261228-1
  [ "$status" -eq 0 ]
  ! grep -q '^release delete batch-20261228-1 ' "$BATS_TEST_TMPDIR/calls" || false
  sed -i 's/\*--exclude-drafts\*) exit 0 ;;/*--exclude-drafts*) ;;/' "$BATS_TEST_TMPDIR/bin/gh"
  # the new batch taken down: "latest" goes back to a whole one
  FULL="" run tools/keep-batch-latest.sh holypandadev/RoninOS
  echo "$output"; [ "$status" -eq 0 ]
  grep -qx 'release edit batch-20261228-1 -R holypandadev/RoninOS --latest' "$BATS_TEST_TMPDIR/calls"
}

@test "batches are named by the UTC time they are published, so a later one always sorts after" {
  grep -q 'tools/publish-apt.sh debs "batch-$(date -u +%Y%m%d-%H%M%S)"' .github/workflows/publish.yml
  ! grep -q 'GITHUB_RUN_NUMBER' .github/workflows/publish.yml || false
  grep -q '"$here/prune-batches.sh" "$gh_repo" "$tag"' tools/publish-apt.sh
}

@test "a workflow runs that check whenever a release is published or changed" {
  f=.github/workflows/keep-latest.yml
  grep -q 'release:' "$f"
  grep -q 'published' "$f"; grep -q 'edited' "$f"
  grep -q 'tools/keep-batch-latest.sh' "$f"
}

@test "the ISO is never a GitHub release file (2 GiB per file): it goes to SourceForge" {
  # every upload to a GitHub release, in the workflows and the tools they run
  run grep -rnE 'release (upload|create)|softprops/action-gh-release|upload-release-asset' .github/workflows tools
  [ "$status" -eq 0 ]
  ! grep -i 'iso' <<<"$output" || false
  ! grep -nE '\.iso' tools/publish-apt.sh tools/publish-sources.sh || false
}

@test "publish-upstream.sh keeps the copies under GitHub's limit of assets per release, dropping the oldest unpinned ones" {
  # review of 16 Dec: ~160 more copies per Firefox and Nvidia release, never removed
  d=$(mktemp -d); mkdir -p "$d/site"
  printf '#!/bin/sh\necho "$1" > "$2"\n' > "$d/fetch"; chmod +x "$d/fetch"
  for i in 1 2 3 4 5; do echo old$i > "$d/site/$(printf %064d $i)"; touch -d "2026-01-0$i" "$d/site/$(printf %064d $i)"; done
  UPSTREAM_PUBLISH="local:$d/site" UPSTREAM_FETCH="$d/fetch" run tools/publish-upstream.sh
  [ "$status" -eq 0 ]
  n=$(ls "$d/site" | wc -l)
  UPSTREAM_PUBLISH="local:$d/site" UPSTREAM_FETCH="$d/fetch" UPSTREAM_MAX=$((n - 2)) run tools/publish-upstream.sh
  echo "$output"; [ "$status" -eq 0 ]
  [ "$(ls "$d/site" | wc -l)" -eq $((n - 2)) ]
  # the two oldest that nothing pins went; every pinned copy stayed
  [ ! -e "$d/site/$(printf %064d 1)" ]; [ ! -e "$d/site/$(printf %064d 2)" ]; [ -e "$d/site/$(printf %064d 3)" ]
  read -r url sum < <(python3 -c 'import tomllib;e=tomllib.load(open("versions.toml","rb"))["pkg"]["game-devices-udev"];print(e["url"],e["sha256"])')
  [ -e "$d/site/$sum" ]
  grep -q 'UPSTREAM_MAX:-900' tools/publish-upstream.sh
}

@test "publish-upstream.sh makes room before uploading, so a release at GitHub's limit still takes a new Firefox" {
  # audit 7 (16 Dec): the oldest copies were dropped only after uploading; at the limit the upload
  # failed first and every later publish failed the same way. A fake gh keeps the release in a folder
  # and refuses an upload past LIMIT assets, as GitHub does past 1000.
  d=$(mktemp -d); mkdir -p "$d/site" "$d/bin"
  printf '#!/bin/sh\necho "$1" > "$2"\n' > "$d/fetch"; chmod +x "$d/fetch"
  cat > "$d/bin/gh" <<SH
#!/bin/bash
site=$d/site
case "\$*" in
  "release view upstream"*"--json assets"*) ls "\$site" ;;
  "release view upstream"*) exit 0 ;;
  "api repos/"*"/releases/tags/upstream"*) echo 1 ;;
  "api --paginate repos/"*"/releases/1/assets"*) for f in "\$site"/*; do [ -e "\$f" ] && echo "\$(date -u -r "\$f" +%Y-%m-%dT%H:%M:%SZ) \${f##*/}"; done ;;
  "release upload upstream"*) [ "\$(ls "\$site" | wc -l)" -lt "\$LIMIT" ] || { echo "HTTP 422: too many assets" >&2; exit 1; }
                              cp "\${@: -1}" "\$site/" ;;
  "release delete-asset upstream "*) rm -f "\$site/\$4" ;;
  *) echo "unexpected gh \$*" >&2; exit 1 ;;
esac
SH
  chmod +x "$d/bin/gh"
  n=$(UPSTREAM_PUBLISH="local:$d/count" UPSTREAM_FETCH="$d/fetch" tools/publish-upstream.sh | grep -c '^copied')
  # a full release of old copies nothing pins
  max=$((n + 10))
  for i in $(seq 1 "$max"); do echo old > "$d/site/$(printf %064d "$i")"; touch -d "@$((1767225600 + i * 60))" "$d/site/$(printf %064d "$i")"; done
  PATH="$d/bin:$PATH" LIMIT=$max UPSTREAM_PUBLISH=github UPSTREAM_FETCH="$d/fetch" UPSTREAM_MAX=$max \
    run tools/publish-upstream.sh
  echo "$output" | tail -n 5; [ "$status" -eq 0 ]
  [ "$(grep -c '^copied' <<<"$output")" = "$n" ]
  [ "$(ls "$d/site" | wc -l)" -le "$max" ]
  # the oldest went first; the newest old ones stayed
  [ ! -e "$d/site/$(printf %064d 1)" ]; [ -e "$d/site/$(printf %064d "$max")" ]
}

@test "a failed copy of the upstream files says so on its own, not as a failed publish of the packages" {
  step=$(sed -n '/- name: Keep a copy of the pinned upstream files/,/^  [a-z]/p' .github/workflows/publish.yml)
  grep -q 'id: upstream' <<<"$step"
  grep -q 'continue-on-error: true' <<<"$step"
  grep -q 'OUTCOME: ${{ steps.upstream.outcome }}' <<<"$step"
  grep -q 'Upstream copies were not updated' <<<"$step"
}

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
  *) ;;
esac
SH
  chmod +x "$b/gh"
}

@test "copies not taken because a site was down are said in one issue, closed once a publish takes them all" {
  # audit 8 (16 Dec): missed copies raised nothing, and a failure opened a new issue every time
  b=$(mktemp -d); fake_issue_gh
  d=$(mktemp -d); mkdir -p "$d/site"
  printf '#!/bin/sh\nexit 1\n' > "$d/down"; chmod +x "$d/down"
  printf '#!/bin/sh\necho "$1" > "$2"\n' > "$d/up"; chmod +x "$d/up"
  step=$(sed -n '/- name: Say how the upstream copies went/,/^  [a-z]/p' .github/workflows/publish.yml \
         | sed -n '/run: |/,$p' | sed '1d' | sed '/^  [a-z]/,$d' | sed 's/^          //')
  [ -n "$step" ]
  run_step() { o=0; env PATH="$b:$PATH" UPSTREAM_PUBLISH="local:$d/site" UPSTREAM_FETCH="$1" tools/publish-upstream.sh > /dev/null 2>&1 || o=$?
               env PATH="$b:$PATH" OUTCOME=$([ $o = 0 ] && echo success || echo failure) GITHUB_SERVER_URL=https://github.com \
                 GITHUB_REPOSITORY=o/r GITHUB_RUN_ID=3 bash -e -c "$step"; }
  run_step "$d/down"; run_step "$d/down"
  [ "$(ls "$b/issues" | wc -l)" = 1 ]
  grep -q 'not copied' "$b/issues/1"
  run_step "$d/up"
  [ -e "$b/closed-1" ]
}

# --- audit 9 (16 Dec)
publish_step() { # <step name> <next step name or job>: the step's run block, as written
  sed -n "/- name: $1/,/$2/p" .github/workflows/publish.yml | sed -n '/run: |/,$p' | sed '1d;$d' \
    | sed '/^  [a-z#]/,$d' | sed 's/^          //'
}

@test "a failed publish says it once, truly, and the issue goes once a publish succeeds" {
  # audit 9: every failure opened a new issue saying nothing was published, also when only the
  # source code or the upstream copies had failed after the batch was out
  b=$(mktemp -d); fake_issue_gh
  d=$(mktemp -d); mkdir -p "$d/tools"; cp tools/issue.sh "$d/tools/"
  alert=$(sed -n '/- name: Say that publishing failed/,$p' .github/workflows/publish.yml | sed -n '/run: |/,$p' | sed '1d' | sed 's/^          //')
  [ -n "$alert" ]
  for _ in 1 2; do (cd "$d" && env PATH="$b:$PATH" GITHUB_SERVER_URL=https://github.com GITHUB_REPOSITORY=o/r GITHUB_RUN_ID=8 bash -e -c "$alert"); done
  [ "$(ls "$b/issues" | wc -l)" = 1 ]; [ "$(head -n1 "$b/issues/1")" = "Publishing the packages failed" ]
  ok=$(publish_step "The batch is out, so an earlier failed publish is settled" "Publish the source code")
  [ -n "$ok" ]
  (cd "$d" && env PATH="$b:$PATH" GITHUB_SERVER_URL=https://github.com GITHUB_REPOSITORY=o/r GITHUB_RUN_ID=9 bash -e -c "$ok")
  [ -e "$b/closed-1" ]
  # once the batch is out, nothing after it can fail the job (and so tell "not published")
  job=$(sed -n '/^  publish:/,/^  alert:/p' .github/workflows/publish.yml)
  after=$(sed -n '/- name: Sign and publish the batch/,$p' <<<"$job" | sed 1d)
  [ "$(grep -c -- '- name:' <<<"$after")" = "$(grep -c 'continue-on-error: true' <<<"$after")" ]
  grep -q 'issues: write' <<<"$(sed -n '/permissions:/,/steps:/p' <<<"$job")"
}

@test "source code not published for a batch is said in its own issue, closed once it is" {
  b=$(mktemp -d); fake_issue_gh
  d=$(mktemp -d); mkdir -p "$d/tools"; cp tools/issue.sh "$d/tools/"
  step=$(publish_step "Say how the source code went" "Keep a copy of the pinned upstream files")
  [ -n "$step" ]
  (cd "$d" && env PATH="$b:$PATH" OUTCOME=failure GITHUB_SERVER_URL=https://github.com GITHUB_REPOSITORY=o/r GITHUB_RUN_ID=8 bash -e -c "$step")
  [ "$(head -n1 "$b/issues/1")" = "Source code not published" ]
  grep -q "copyleft" "$b/issues/1"
  (cd "$d" && env PATH="$b:$PATH" OUTCOME=success GITHUB_SERVER_URL=https://github.com GITHUB_REPOSITORY=o/r GITHUB_RUN_ID=9 bash -e -c "$step")
  [ -e "$b/closed-1" ]
}

@test "a batch is published only if every package is the one the package tests ran on, byte for byte" {
  # audit 9 (16 Dec): the ISO job and the package tests built the packages apart; 20 differed
  a=$(mktemp -d); c=$(mktemp -d)
  echo one > "$a/x_1_all.deb"; echo two > "$a/y_1_amd64.deb"; cp "$a"/*.deb "$c/"
  run tools/same-debs.sh "$a" "$c"
  echo "$output"; [ "$status" -eq 0 ]
  echo changed > "$c/y_1_amd64.deb"
  run tools/same-debs.sh "$a" "$c"
  [ "$status" -ne 0 ]; [[ $output == *"y_1_amd64.deb"* ]]; [[ $output != *"x_1_all.deb"* ]]
  rm "$c/y_1_amd64.deb"
  run tools/same-debs.sh "$a" "$c"
  [ "$status" -ne 0 ]; [[ $output == *"y_1_amd64.deb"* ]]
  rm "$a"/*.deb
  run tools/same-debs.sh "$a" "$c"
  [ "$status" -ne 0 ]                                   # nothing to publish is no proof
  # publish runs it between downloading and signing
  job=$(sed -n '/^  publish:/,/^  alert:/p' .github/workflows/publish.yml)
  n_same=$(grep -n 'tools/same-debs.sh debs ci-debs' <<<"$job" | cut -d: -f1)
  n_sign=$(grep -n 'tools/publish-apt.sh debs' <<<"$job" | cut -d: -f1)
  [ -n "$n_same" ]
  [ "$n_same" -lt "$n_sign" ]
}

# --- a PC whose package list is older than the newest batch (21 Dec: main's publish while PR 76's ISO
# installed, a 404 on the replaced roninos-nvidia). apt asks .../releases/latest/download/, which leads to
# the newest batch alone: each batch carries the packages the one before it named and it replaced, for 7
# days from when they were replaced, outside its index.

carry_pkg() { # <dir> <version> [description]: roninos-carry-test_<version>_all.deb in <dir>
  local d; d=$(mktemp -d); mkdir -p "$d/DEBIAN" "$1"
  printf 'Package: roninos-carry-test\nVersion: %s\nArchitecture: all\nMaintainer: t <t@t>\nDescription: %s\n' "$2" "${3:-t}" > "$d/DEBIAN/control"
  dpkg-deb -b "$d" "$1/roninos-carry-test_$2_all.deb" >/dev/null; rm -rf "$d"
}
carry_publish() { # <site> <debs dir> <tag> <now>
  APT_PUBLISH="local:$1" APT_PUBLISH_NOW=$4 run tools/publish-apt.sh "$2" "$3"
  echo "$output"; [ "$status" -eq 0 ]
}
carry_serve() { # <dir>: serves it on a free port; sets PORT, SERVER
  PORT=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')
  (cd "$1" && exec python3 -m http.server "$PORT" --bind 127.0.0.1 >/dev/null 2>&1 3>&-) & SERVER=$!
  for _ in $(seq 50); do python3 -c "import urllib.request; urllib.request.urlopen('http://127.0.0.1:$PORT/')" 2>/dev/null && return 0; sleep 0.2; done
  return 1
}
carried() { cut -d' ' -f1,2 "$1/latest/carried.txt"; }

@test "a PC that read the list before a new batch still downloads what it names, for 7 days from when it was replaced" {
  d=$(mktemp -d); s=$d/site; t0=1766300000; day=86400
  carry_pkg "$d/b1" 1; carry_pkg "$d/b2" 2; carry_pkg "$d/b3" 3; carry_pkg "$d/b4" 4
  carry_publish "$s" "$d/b1" batch-20261221-1 $t0
  carry_serve "$s"
  # this PC's own apt, reading the list of the first batch only
  mkdir -p "$d/lists/partial"
  echo "deb [signed-by=$WORK/test-keyring.pgp] http://127.0.0.1:$PORT/latest/ ./" > "$d/src.list"
  printf 'Dir::Etc::SourceList "%s";\nDir::Etc::SourceParts "/nonexistent";\nDir::State::Lists "%s";\n' "$d/src.list" "$d/lists" > "$d/apt.conf"
  APT_CONFIG=$d/apt.conf apt-get update -qq
  carry_publish "$s" "$d/b2" batch-20261221-2 $((t0 + 3600))
  # the new batch's index names its own version only; the old list's package still comes down
  grep -q '^Version: 2$' "$s/latest/Packages"; ! grep -q '^Version: 1$' "$s/latest/Packages" || false
  (cd "$d" && APT_CONFIG=$d/apt.conf apt-get download -q roninos-carry-test) || { kill $SERVER; false; }
  [ "$(dpkg-deb -f "$d/roninos-carry-test_1_all.deb" Version)" = 1 ]
  [ "$(carried "$s")" = "roninos-carry-test_1_all.deb $((t0 + 3600))" ]
  # carried again by the next batch: its 7 days still count from when it was replaced, not uploaded
  carry_publish "$s" "$d/b3" batch-20261221-3 $((t0 + 3 * day))
  [ "$(carried "$s" | sort)" = "$(printf '%s\n' "roninos-carry-test_1_all.deb $((t0 + 3600))" "roninos-carry-test_2_all.deb $((t0 + 3 * day))")" ]
  [ -f "$s/latest/roninos-carry-test_1_all.deb" ]
  # 7 days after it was replaced: gone; the one replaced later stays
  carry_publish "$s" "$d/b4" batch-20261221-4 $((t0 + 3600 + 7 * day))
  [ "$(carried "$s" | sort)" = "$(printf '%s\n' "roninos-carry-test_2_all.deb $((t0 + 3 * day))" "roninos-carry-test_3_all.deb $((t0 + 3600 + 7 * day))")" ]
  [ ! -e "$s/latest/roninos-carry-test_1_all.deb" ]
  kill $SERVER; rm -rf "$d"
}

@test "near the release file limit the oldest carried packages go first, and the publish never fails over it" {
  d=$(mktemp -d); s=$d/site; t0=1766300000
  for v in 1 2 3 4; do carry_pkg "$d/b$v" $v; done
  carry_publish "$s" "$d/b1" batch-20261221-1 $t0
  carry_publish "$s" "$d/b2" batch-20261221-2 $((t0 + 10))
  carry_publish "$s" "$d/b3" batch-20261221-3 $((t0 + 20))
  own=$(ls "$s/batch-20261221-3" | grep -vc -e '_1_all.deb$' -e '_2_all.deb$' -e '^carried.txt$')
  # room for the batch's own files, its carried list and one carried package: the newest replaced
  APT_PUBLISH_MAX_FILES=$((own + 2)) carry_publish "$s" "$d/b4" batch-20261221-4 $((t0 + 30))
  [ "$(carried "$s")" = "roninos-carry-test_3_all.deb $((t0 + 30))" ]
  [ "$(ls "$s/latest" | wc -l)" -eq $((own + 2)) ]
  [[ $output == *"roninos-carry-test_2_all.deb"* ]]                 # it says which it left out
  # no room even for that: nothing carried, still published
  carry_pkg "$d/b5" 5
  APT_PUBLISH_MAX_FILES=1 carry_publish "$s" "$d/b5" batch-20261221-5 $((t0 + 40))
  [ "$(readlink "$s/latest")" = batch-20261221-5 ]; [ -z "$(carried "$s")" ]
  rm -rf "$d"
}

@test "a .deb that keeps its name but changes its content from the batch before is reported, as carrying can't cover it" {
  d=$(mktemp -d); s=$d/site
  carry_pkg "$d/b1" 1 one; carry_pkg "$d/b2" 1 two
  carry_publish "$s" "$d/b1" batch-20261221-1 1766300000
  carry_publish "$s" "$d/b2" batch-20261221-2 1766300100
  [[ $output == *"roninos-carry-test_1_all.deb"*"changed"* ]]
  # and one changed against a package the batch before carried
  carry_pkg "$d/b3" 2; carry_pkg "$d/b4" 1 three
  carry_publish "$s" "$d/b3" batch-20261221-3 1766300200
  carry_publish "$s" "$d/b4" batch-20261221-4 1766300300
  [[ $output == *"roninos-carry-test_1_all.deb"*"changed"* ]]
  carry_pkg "$d/b5" 5
  carry_publish "$s" "$d/b5" batch-20261221-5 1766300400
  [[ $output != *"changed"* ]]
  rm -rf "$d"
}

@test "on GitHub the carried packages come from the batch marked latest and go up before the new batch is marked latest" {
  d=$(mktemp -d); s=$d/site; carry_pkg "$d/b1" 1; carry_pkg "$d/b2" 2
  carry_publish "$s" "$d/b1" batch-20261221-1 1766300000
  mkdir -p "$d/bin"; export CALLS=$d/calls SITE_DIR=$s
  # gh stand-in: the batch before is the local one; a create copies its files as "uploaded"
  cat > "$d/bin/gh" <<'EOS'
#!/bin/bash
echo "$*" >> "$CALLS"
case "$1 $2" in
  # a newer batch by name that is not the latest (one whose publish stopped before marking it)
  "release list") [ -z "$GH_DOWN" ] || exit 1; printf '%s\n' sources batch-20261221-1 batch-20261221-9 ;;
  "release view") [ -z "$GH_DOWN" ] || exit 1; echo batch-20261221-1 ;;
  "release download")
    t=$3; shift 3; pats=(); dir=.
    while [ $# -gt 0 ]; do case $1 in -p) pats+=("$2"); shift 2 ;; -D) dir=$2; shift 2 ;; *) shift ;; esac; done
    mkdir -p "$dir"; n=0
    for p in "${pats[@]}"; do for f in "$SITE_DIR/$t"/$p; do [ -e "$f" ] && cp "$f" "$dir/" && n=$((n + 1)); done; done
    [ "$n" -gt 0 ] || { echo "no assets match the file pattern" >&2; exit 1; } ;;
  "release create") for f in "$@"; do [ -f "$f" ] && echo "upload ${f##*/}" >> "$CALLS"; done ;;
esac
exit 0
EOS
  chmod +x "$d/bin/gh"
  PATH="$d/bin:$PATH" APT_PUBLISH=github APT_PUBLISH_NOW=1766300100 run tools/publish-apt.sh "$d/b2" batch-20261221-2
  echo "$output"; cat "$CALLS"; [ "$status" -eq 0 ]
  grep -q '^release download batch-20261221-1 .*roninos-carry-test_1_all.deb' "$CALLS"
  up=$(grep -n '^upload roninos-carry-test_1_all.deb$' "$CALLS" | cut -d: -f1)
  grep -q '^upload carried.txt$' "$CALLS"
  latest=$(grep -n '^release edit batch-20261221-2 .*--latest' "$CALLS" | cut -d: -f1)
  [ -n "$up" ]; [ -n "$latest" ]; [ "$up" -lt "$latest" ]
  # the clean-up keeps the batch people had, not a newer one that was never marked latest
  grep -q '^release delete batch-20261221-9 ' "$CALLS"
  ! grep -q '^release delete batch-20261221-1 ' "$CALLS" || false
  # a batch before with no carried.txt (every one published before carrying) and a file it lists that
  # can't be fetched: published all the same, that file left out and said
  carry_pkg "$d/b3" 3; rm -f "$s/batch-20261221-1/carried.txt" "$s"/batch-20261221-1/roninos-carry-test_1_all.deb; : > "$CALLS"
  PATH="$d/bin:$PATH" APT_PUBLISH=github APT_PUBLISH_NOW=1766300200 run tools/publish-apt.sh "$d/b3" batch-20261221-3
  echo "$output"; [ "$status" -eq 0 ]
  grep -q '^release edit batch-20261221-3 .*--latest' "$CALLS"
  [[ $output == *"not carrying roninos-carry-test_1_all.deb"* ]]
  # GitHub not answering which batch is the latest: published all the same, carrying nothing, and said
  carry_pkg "$d/b4" 4; : > "$CALLS"
  PATH="$d/bin:$PATH" GH_DOWN=1 APT_PUBLISH=github APT_PUBLISH_NOW=1766300300 run tools/publish-apt.sh "$d/b4" batch-20261221-4
  echo "$output"; [ "$status" -eq 0 ]
  grep -q '^release edit batch-20261221-4 .*--latest' "$CALLS"
  [[ $output == *"could not tell which batch is the latest"* ]]
  [[ $output == *"could not remove the older batches"* ]]            # GitHub's list down for the clean-up too
  rm -rf "$d"
}
