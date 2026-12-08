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

@test "[files.*] fetches each listed file into the source after checking its sha256" {
  src=$(mktemp -d); echo one > "$src/one.txt"; mkdir "$src/t"; echo two > "$src/t/two.txt"; tar -C "$src/t" -czf "$src/two.tar.gz" two.txt
  s1=$(sha256sum "$src/one.txt" | cut -d' ' -f1); s2=$(sha256sum "$src/two.tar.gz" | cut -d' ' -f1)
  printf '[files.files-dummy]\nversion = "1.0"\nfetch = [\n { url = "file://%s/one.txt", sha256 = "%s", dest = "fetched/one.txt" },\n { url = "file://%s/two.tar.gz", sha256 = "%s", dest = "fetched/" },\n]\n' "$src" "$s1" "$src" "$s2" > "$OUT/versions.toml"
  VERSIONS_FILE="$OUT/versions.toml" run tools/build-package.sh tests/fixtures/files-dummy --out "$OUT"
  [ "$status" -eq 0 ]
  x=$(mktemp -d); dpkg-deb -x "$OUT"/files-dummy_1.0_all.deb "$x"
  grep -qx one "$x/usr/share/files-dummy/one.txt"
  grep -qx two "$x/usr/share/files-dummy/two.txt"
}

@test "[files.*] refuses a file whose sha256 does not match" {
  src=$(mktemp -d); echo one > "$src/one.txt"
  printf '[files.files-dummy]\nversion = "1.0"\nfetch = [ { url = "file://%s/one.txt", sha256 = "%064d", dest = "fetched/one.txt" } ]\n' "$src" 0 > "$OUT/versions.toml"
  VERSIONS_FILE="$OUT/versions.toml" run tools/build-package.sh tests/fixtures/files-dummy --out "$OUT"
  [ "$status" -ne 0 ]
  [[ "$output" == *"checksum mismatch for files-dummy"* ]]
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
