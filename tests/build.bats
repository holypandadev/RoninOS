#!/usr/bin/env bats
# tools/build-package.sh builds Debian packages from packages/<name> inside the build container.

setup() { OUT=$(mktemp -d); }
teardown() { rm -rf "$OUT"; }

@test "roninos-branding builds and identifies the system as RoninOS" {
  run tools/build-package.sh packages/roninos-branding --out "$OUT"
  [ "$status" -eq 0 ]
  deb=$(ls "$OUT"/roninos-branding_*_all.deb)
  x=$(mktemp -d); dpkg-deb -x "$deb" "$x"
  f="$x/usr/lib/roninos/os-release"
  grep -qx 'NAME="RoninOS"' "$f"
  grep -qx 'ID=roninos' "$f"
  grep -qx 'ID_LIKE=debian' "$f"
  grep -qx 'VERSION_CODENAME=trixie' "$f"
  grep -qx 'HOME_URL="https://github.com/holypandadev/RoninOS"' "$f"
  [ -f "$x/usr/share/roninos/logos/roninos-logo.svg" ]
  ! grep -q '<metadata' "$x"/usr/share/roninos/logos/*.svg
}

@test "installing roninos-branding makes os-release say RoninOS, purging restores Debian" {
  tools/build-package.sh packages/roninos-branding --out "$OUT"
  dpkg -i "$OUT"/roninos-branding_*_all.deb
  . /etc/os-release; [ "$ID" = roninos ]
  dpkg-divert --list /usr/lib/os-release | grep -q roninos-branding
  dpkg --purge roninos-branding
  . /etc/os-release; [ "$ID" = debian ]
}

@test "a source whose sha256 does not match is refused" {
  src=$(mktemp -d); echo hello > "$src/f"; tar -C "$src" -czf "$src/dummy-1.0.tar.gz" f
  printf '[pkg.pkg-dummy]\nversion = "1.0"\nurl = "file://%s/dummy-1.0.tar.gz"\nsha256 = "%064d"\n' "$src" 0 > "$OUT/versions.toml"
  VERSIONS_FILE="$OUT/versions.toml" run tools/build-package.sh tests/fixtures/pkg-dummy --out "$OUT"
  [ "$status" -ne 0 ]
  [[ "$output" == *"checksum mismatch"* ]]
}

@test "roninos-archive-keyring ships the archive key and the RoninOS apt source" {
  run tools/build-package.sh packages/roninos-archive-keyring --out "$OUT"
  [ "$status" -eq 0 ]
  x=$(mktemp -d); dpkg-deb -x "$OUT"/roninos-archive-keyring_*_all.deb "$x"
  fpr=$(gpg --batch --show-keys --with-colons "$x/usr/share/keyrings/roninos-archive-keyring.pgp" | awk -F: '/^fpr/{print $10; exit}')
  [ "$fpr" = A0216CD59366C05BF2DDB98BFE4E09805583EE19 ]
  ! gpg --batch --show-keys "$x/usr/share/keyrings/roninos-archive-keyring.pgp" 2>&1 | grep -q '^sec'
  src="$x/etc/apt/sources.list.d/roninos.sources"
  grep -qx 'URIs: https://github.com/holypandadev/RoninOS/releases/latest/download/' "$src"
  grep -qx 'Suites: ./' "$src"
  grep -qx 'Signed-By: /usr/share/keyrings/roninos-archive-keyring.pgp' "$src"
}
