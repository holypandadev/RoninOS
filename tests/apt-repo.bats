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
