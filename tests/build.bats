#!/usr/bin/env bats
# tools/build-package.sh builds Debian packages from packages/<name> inside the build container.

setup() { OUT=$(mktemp -d); }
teardown() { rm -rf "$OUT"; }

@test "the build container cannot write the repository's git history" {
  # audit 2026-12-15: builds run as root with the repo mounted read-write; a build that wrote a git
  # hook or config would run on the host the next time git is used there
  d=$(git rev-parse --path-format=absolute --git-common-dir)
  run touch "$d/roninos-write-test"
  [ "$status" -ne 0 ]
  [ ! -e "$d/roninos-write-test" ]
}

@test "the build container cannot write the hooks git runs from the checkout" {
  # review 2026-12-15: tools/hooks (core.hooksPath) stayed writable: a build could leave a hook that
  # runs on the host at the next commit
  run touch tools/hooks/roninos-write-test
  [ "$status" -ne 0 ]
  [ ! -e tools/hooks/roninos-write-test ]
  run sh -c 'echo "# x" >> tools/hooks/pre-commit'
  [ "$status" -ne 0 ]
}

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
  ! grep -q '<metadata' "$x"/usr/share/roninos/logos/*.svg || false
  # The default wallpaper of new installs, a 4K picture
  w="$x/usr/share/backgrounds/roninos/RoninOS-Wallpaper-4K-Katana.png"
  file "$w" | grep -q 'PNG image data, 3840 x 2160'
  # and the owner's other two, which the wallpaper picker opens on
  # Katana's light version, shown when light mode is on (dms.bats)
  file "$x/usr/share/backgrounds/roninos/RoninOS-Wallpaper-4K-Katana-Light.png" | grep -q 'PNG image data, 3840 x 2160'
  for n in Asanoha Seigaiha Snow-Canyon; do
    file "$x/usr/share/backgrounds/roninos/RoninOS-Wallpaper-4K-$n.png" | grep -q 'PNG image data, 3840 x 2160'
  done
  # no camera or editor metadata in a shipped picture
  ! grep -qa 'eXIf\|iTXt\|Exif' "$x/usr/share/backgrounds/roninos/RoninOS-Wallpaper-4K-Snow-Canyon.png" || false
}

@test "installing roninos-branding makes os-release and the login banner say RoninOS, purging restores Debian" {
  tools/build-package.sh packages/roninos-branding --out "$OUT"
  apt-get install -y -qq "$(readlink -f "$OUT"/roninos-branding_*_all.deb)" >/dev/null
  . /etc/os-release; [ "$ID" = roninos ]
  dpkg-divert --list /usr/lib/os-release | grep -q roninos-branding
  # live-boot's kms hook (i915, radeon, nouveau in the initrd) is set aside
  dpkg-divert --list /usr/share/initramfs-tools/hooks/kms | grep -q roninos-branding
  grep -q '^RoninOS' /etc/issue
  grep -q '^RoninOS' /etc/issue.net
  ! grep -q Debian /etc/issue || false
  dpkg --purge roninos-branding
  . /etc/os-release; [ "$ID" = debian ]
  grep -q '^Debian' /etc/issue
  grep -q '^Debian' /etc/issue.net
}

@test "KDE and GNOME say RoninOS in their About pages, installed before or after it, and purging gives Debian's back" {
  tools/build-package.sh packages/roninos-branding --out "$OUT"
  ours=$(readlink -f "$OUT"/roninos-branding_*_all.deb); rc=/etc/xdg/kcm-about-distrorc
  theirs() { apt-get install -y -qq --no-install-recommends desktop-base >/dev/null; } # Debian's real one
  is_ours() {
    grep -qx 'LogoPath=/usr/share/roninos/logos/roninos-logo.svg' $rc && ! grep -q '^Version=' $rc && [ -s /usr/share/roninos/logos/roninos-logo.svg ] || return 1
    find -L /usr/share/images/vendor-logos /usr/share/icons/vendor -type f | while read -r f; do
      case $(readlink -f "$f") in /usr/share/roninos/*) ;; *) echo "not ours: $f"; return 1 ;; esac
    done || return 1
    # the names GNOME's About and login screen ask for, and every one Debian has
    [ -s /usr/share/icons/vendor/scalable/emblems/emblem-vendor.svg ] && [ -s /usr/share/images/vendor-logos/logo-text-version-64.png ] || return 1
    # GNOME's About draws it at the size it says: the logo with the name, not 1200 wide
    grep -m 1 '<svg' /usr/share/icons/vendor/scalable/emblems/emblem-vendor.svg | grep -q ' width="360" height="73" viewBox="0 0 1200 242"' || return 1
    # in one colour where that is asked for: a shape a desktop can paint, not a picture
    for k in symbolic white; do ! grep -q '<image' "/usr/share/icons/vendor/scalable/emblems/emblem-vendor-$k.svg" || return 1; done
    # and the picture of an account made from now on, with nothing of Debian's beside it
    cmp /etc/skel/.face /usr/share/roninos/logos/roninos-face.png && [ "$(readlink /etc/skel/.face.icon)" = .face ] || return 1
    [ "$(find /etc/skel -name '*face*' | wc -l)" = 2 ] || return 1
    # the login screens cannot read an account's folder (0700): they are told of the same picture where all can read it
    for k in standard administrator; do
      [ "$(sed -n 's/^Icon=//p' /etc/accountsservice/user-templates/$k)" = /usr/share/roninos/logos/roninos-face.png ] || return 1
    done
    [ "$(stat -c %a /usr/share/roninos/logos/roninos-face.png)" = 644 ] || return 1
    # RoninOS's and KDE's look for the account's name in this folder; nothing there for a service's account
    mkdir -p /var/lib/AccountsService/icons; ln -sfn /etc/hostname /var/lib/AccountsService/icons/facetest
    useradd -m facetest && useradd -r facedaemon || return 1
    [ ! -L /var/lib/AccountsService/icons/facetest ] || return 1
    cmp /var/lib/AccountsService/icons/facetest ~facetest/.face || return 1
    cmp ~facetest/.face /usr/share/roninos/logos/roninos-face.png || return 1
    [ ! -e /var/lib/AccountsService/icons/facedaemon ] || return 1
    userdel -r facetest 2>/dev/null; userdel facedaemon; rm -f /var/lib/AccountsService/icons/facetest
    # an account is made all the same where the picture cannot be put
    mv /var/lib/AccountsService /var/lib/AccountsService.away; useradd facetest || return 1
    userdel facetest; mv /var/lib/AccountsService.away /var/lib/AccountsService
    ! dpkg -s desktop-base >/dev/null 2>&1 || (cd /usr/share/desktop-base/debian-logos && for f in *; do [ -s "/usr/share/images/vendor-logos/$f" ] || { echo "missing $f"; exit 1; }; done)
  }
  # as the ISO: RoninOS's on a system without Debian's, which comes later with GNOME or KDE
  dpkg --purge roninos-branding desktop-base >/dev/null 2>&1 || true
  rm -rf /usr/share/images /usr/share/icons/vendor
  apt-get install -y -qq "$ours" >/dev/null; is_ours
  theirs; is_ours
  dpkg --purge roninos-branding desktop-base >/dev/null
  # and the other way round
  theirs; [ -f /etc/skel/.face ]; apt-get install -y -qq "$ours" >/dev/null; is_ours
  grep -qx 'Version=13' $rc.debian
  dpkg --purge desktop-base >/dev/null; is_ours
  theirs; is_ours
  dpkg --purge roninos-branding >/dev/null
  grep -qx 'Version=13' $rc
  [ ! -e $rc.debian ]
  grep -q '<svg' /etc/skel/.face
  [ "$(readlink /etc/skel/.face.icon)" = .face ]
  [ ! -e /etc/skel-face.debian ]
  # a picture somebody put there is not lost with RoninOS's: beside Debian's, or in its place where Debian has none
  apt-get install -y -qq "$ours" >/dev/null; echo mine > /etc/skel/.face
  dpkg --purge roninos-branding >/dev/null
  grep -q '<svg' /etc/skel/.face
  [ "$(cat /etc/skel-face.local)" = mine ]
  [ ! -e /etc/skel-face.debian ]
  rm /etc/skel-face.local; dpkg --purge desktop-base >/dev/null
  apt-get install -y -qq "$ours" >/dev/null; echo mine > /etc/skel/.face
  dpkg --purge roninos-branding >/dev/null
  [ "$(cat /etc/skel/.face)" = mine ]
  rm /etc/skel/.face; theirs
  [ "$(readlink -f /usr/share/icons/vendor/scalable/emblems/emblem-vendor.svg)" = /usr/share/icons/desktop-base/scalable/emblems/emblem-debian.svg ]
  dpkg --purge desktop-base >/dev/null
}

# what the accounts service says of an account's picture: the real one, as the login screens and Settings ask it
account_picture() { # <account>
  [ -S /run/dbus/system_bus_socket ] || { mkdir -p /run/dbus; rm -f /run/dbus/pid; dbus-daemon --system --fork 3>&-; }
  /usr/libexec/accounts-daemon >/dev/null 2>&1 3>&- & local d=$!
  for _ in $(seq 50); do busctl --system status org.freedesktop.Accounts >/dev/null 2>&1 && break; sleep 0.1; done
  busctl --system get-property org.freedesktop.Accounts "/org/freedesktop/Accounts/User$(id -u "$1")" org.freedesktop.Accounts.User IconFile | sed 's/^s "\(.*\)"$/\1/'
  kill "$d"; wait "$d" 2>/dev/null || true
}

@test "an account with a picture in its own folder keeps it when RoninOS's logo comes" {
  # the one shown until then: it was RoninOS's logo from the update on (29 Dec)
  tools/build-package.sh packages/roninos-branding --out "$OUT"
  apt-get install -y -qq accountsservice dbus-daemon >/dev/null
  dpkg --purge roninos-branding >/dev/null 2>&1 || true
  useradd -m facemine; own=~facemine/.face; echo mine > "$own"; useradd -m facenone
  [ "$(account_picture facemine)" = "$own" ]
  apt-get install -y -qq "$(readlink -f "$OUT"/roninos-branding_*_all.deb)" >/dev/null
  mine=$(account_picture facemine); none=$(account_picture facenone); echo "$mine $none"
  mode=$(stat -c %a /var/lib/AccountsService/users/facemine 2>/dev/null || true); [ ! -e /var/lib/AccountsService/users/facenone ]
  userdel -r facemine 2>/dev/null; userdel -r facenone 2>/dev/null; rm -f /var/lib/AccountsService/users/facemine
  dpkg --purge roninos-branding >/dev/null
  [ "$mine" = "$own" ]; [ "$none" = /usr/share/roninos/logos/roninos-face.png ]; [ "$mode" = 600 ]
}

@test "the picture somebody put for new accounts stays when RoninOS comes, and it is the one they show" {
  # it was set aside as if it were Debian's, and new accounts showed RoninOS's logo (29 Dec)
  tools/build-package.sh packages/roninos-branding --out "$OUT"
  apt-get install -y -qq accountsservice dbus-daemon >/dev/null
  dpkg --purge roninos-branding desktop-base >/dev/null 2>&1 || true
  echo theirs > /etc/skel/.face
  apt-get install -y -qq "$(readlink -f "$OUT"/roninos-branding_*_all.deb)" >/dev/null
  skel=$(head -c 6 /etc/skel/.face | tr -d '\0'); mkdir -p /var/lib/AccountsService/icons /var/lib/AccountsService/users
  useradd -m facenew; shown=$(account_picture facenew); there=$(head -c 6 "$shown" | tr -d '\0'); echo "$skel, $shown: $there"
  userdel -r facenew 2>/dev/null; rm -f /var/lib/AccountsService/icons/facenew /var/lib/AccountsService/users/facenew
  # Debian's comes later: beside it, and back in its place once RoninOS's package goes
  apt-get install -y -qq --no-install-recommends desktop-base >/dev/null; later=$(head -c 6 /etc/skel/.face | tr -d '\0')
  dpkg --purge roninos-branding >/dev/null; kept=$(cat /etc/skel-face.local 2>/dev/null || true)
  rm -f /etc/skel-face.local; dpkg --purge desktop-base >/dev/null
  [ "$skel" = theirs ]; [ "$there" = theirs ]; [ "$later" = theirs ]; [ "$kept" = theirs ]
}

@test "while roninos-branding is unpacked but not yet set up, the system still has an os-release" {
  # 2026-12-12, upgrade test: in one big install (Debian to RoninOS) DKMS ran in that window and
  # failed with "System is missing os-release file", taking the kernel and the desktop with it
  tools/build-package.sh packages/roninos-branding --out "$OUT"
  dpkg --unpack "$(readlink -f "$OUT"/roninos-branding_*_all.deb)" >/dev/null
  [ -e /etc/os-release ]
  ( . /etc/os-release; [ -n "$ID" ] )
  dpkg --configure roninos-branding >/dev/null
  ( . /etc/os-release; [ "$ID" = roninos ] )
  dpkg --purge roninos-branding >/dev/null
  ( . /etc/os-release; [ "$ID" = debian ] )
}

@test "roninos-branding makes the RoninOS splash the boot screen, and purging gives Debian's back" {
  tools/build-package.sh packages/roninos-branding --out "$OUT"
  apt-get install -y -qq plymouth >/dev/null
  before=$(plymouth-set-default-theme)
  apt-get install -y -qq "$(readlink -f "$OUT"/roninos-branding_*_all.deb)" >/dev/null
  [ "$(plymouth-set-default-theme)" = roninos ]
  t=/usr/share/plymouth/themes/roninos
  grep -qx 'ModuleName=script' "$t/roninos.plymouth"
  grep -qx "ScriptFile=$t/roninos.script" "$t/roninos.plymouth"
  for f in logo.png piece-1.png piece-2.png glow.png edge-0.png edge-59.png roninos.script; do [ -s "$t/$f" ]; done
  # The prompt and boot messages are text: the label plugin must be there.
  dpkg -s plymouth-label >/dev/null
  # Owner's PC 19 Dec: no splash. Plymouth waited 8 s (DeviceTimeout) for a graphics driver; the
  # NVIDIA one came 2.6 s in, the greeter 0.5 s after. It draws on the EFI framebuffer after half a
  # second, and moves to the driver's screen when it comes.
  [ "$(sed -n '/^\[Daemon\]/,/^\[/p' /etc/plymouth/plymouthd.conf | grep -c '^DeviceTimeout=0.5$')" = 1 ]
  # a reinstall adds no second line
  dpkg-reconfigure roninos-branding >/dev/null 2>&1 || dpkg --configure -a
  apt-get install -y -qq --reinstall "$(readlink -f "$OUT"/roninos-branding_*_all.deb)" >/dev/null
  [ "$(grep -c '^DeviceTimeout=' /etc/plymouth/plymouthd.conf)" = 1 ]
  dpkg --purge roninos-branding
  [ "$(plymouth-set-default-theme)" = "$before" ]
  ! grep -q '^DeviceTimeout=0.5$' /etc/plymouth/plymouthd.conf || false
}

# RoninHub's build failed in CI and its log, cut to the last 25 lines, did not say which test it was (28 Dec).
@test "a package whose own test fails says which one, and its whole build log is kept" {
  p="$BATS_TEST_TMPDIR/app-dummy"; cp -r tests/fixtures/app-dummy "$p"
  printf '#!/usr/bin/make -f\n%%:\n\tdh $@\noverride_dh_auto_test:\n\tsh -e ./broken\n' > "$p/debian/rules"
  { printf 'printf "%%s\\n" "first line of the tests" "FAIL!  : TestHub::one_case() Compared values are not the same" "   Actual   (count): 1" "   Expected (2)    : 2" "   Loc: [tst_hub.cpp(42)]"\n'
    echo 'for i in $(seq 100); do echo "PASS   : TestHub::case_$i()"; done'; echo 'exit 1'; } > "$p/broken"
  run tools/build-package.sh "$p" --out "$OUT/debs"
  echo "$output"
  [ "$status" -ne 0 ]
  for l in 'FAIL!  : TestHub::one_case() Compared values are not the same' '   Actual   (count): 1' '   Expected (2)    : 2' '   Loc: [tst_hub.cpp(42)]'; do grep -qxF -- "$l" <<<"$output"; done
  grep -qx 'first line of the tests' "$OUT/build-logs/app-dummy.log"
  grep -qxF 'PASS   : TestHub::case_1()' "$OUT/build-logs/app-dummy.log"
  # one that builds leaves none
  cp tests/fixtures/app-dummy/debian/rules "$p/debian/rules"
  tools/build-package.sh "$p" --out "$OUT/debs"
  [ ! -e "$OUT/build-logs/app-dummy.log" ]
  # both workflows that build the packages keep them when they fail
  for w in ci iso; do
    grep -A 12 'tools/build-all.sh$' ".github/workflows/$w.yml" | grep -q 'if: failure()' || { echo "$w"; false; }
    grep -qF 'path: out/build-logs/*.log' ".github/workflows/$w.yml"
  done
}

@test "a source whose sha256 does not match is refused" {
  src=$(mktemp -d); echo hello > "$src/f"; tar -C "$src" -czf "$src/dummy-1.0.tar.gz" f
  printf '[pkg.pkg-dummy]\nversion = "1.0"\nurl = "file://%s/dummy-1.0.tar.gz"\nsha256 = "%064d"\n' "$src" 0 > "$OUT/versions.toml"
  VERSIONS_FILE="$OUT/versions.toml" run tools/build-package.sh tests/fixtures/pkg-dummy --out "$OUT"
  [ "$status" -ne 0 ]
  [[ "$output" == *"checksum mismatch"* ]]
}

@test "[pkg.*] unpacks a .zip source as it does a tarball" {
  src=$(mktemp -d); echo hello > "$src/f"; (cd "$src" && python3 -m zipfile -c dummy-1.0.zip f)
  sum=$(sha256sum "$src/dummy-1.0.zip" | cut -d' ' -f1)
  printf '[pkg.pkgzip-dummy]\nversion = "1.0"\nurl = "file://%s/dummy-1.0.zip"\nsha256 = "%s"\n' "$src" "$sum" > "$OUT/versions.toml"
  VERSIONS_FILE="$OUT/versions.toml" run tools/build-package.sh tests/fixtures/pkgzip-dummy --out "$OUT"
  echo "$output"
  [ "$status" -eq 0 ]
  x=$(mktemp -d); dpkg-deb -x "$OUT"/pkgzip-dummy_1.0_all.deb "$x"
  grep -qx hello "$x/usr/share/pkgzip-dummy/f"
}

@test "[files.*] fetches each listed file into the source after checking its sha256" {
  src=$(mktemp -d); echo one > "$src/one.txt"; mkdir -p "$src/t/top-1.0"; echo two > "$src/t/top-1.0/two.txt"; tar -C "$src/t" -czf "$src/two.tar.gz" top-1.0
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

# A Debian source package (.dsc) named deb-dummy that build-depends on files-dummy (>= 1.0).
make_dsc() {
  local d=$1/deb-dummy-2.0
  mkdir -p "$d/debian/source"
  echo '3.0 (native)' > "$d/debian/source/format"
  printf 'deb-dummy (2.0) unstable; urgency=medium\n\n  * Test.\n\n -- T <t@example.invalid>  Tue, 08 Dec 2026 12:00:00 +0000\n' > "$d/debian/changelog"
  printf 'Source: deb-dummy\nMaintainer: T <t@example.invalid>\nBuild-Depends: debhelper-compat (= 13), files-dummy (>= 1.0)\n\nPackage: deb-dummy\nArchitecture: all\nDescription: test\n test\n' > "$d/debian/control"
  printf '#!/usr/bin/make -f\n%%:\n\tdh $@\n' > "$d/debian/rules"; chmod 755 "$d/debian/rules"
  (cd "$1" && dpkg-source -b deb-dummy-2.0 >/dev/null)
  sha256sum "$1/deb-dummy_2.0.dsc" | cut -d' ' -f1
}

@test "[deb.*] rebuilds a Debian source package for trixie with packages already built as build-deps" {
  src=$(mktemp -d); echo one > "$src/one.txt"
  s1=$(sha256sum "$src/one.txt" | cut -d' ' -f1)
  sd=$(make_dsc "$src")
  printf '[files.files-dummy]\nversion = "1.0"\nfetch = [ { url = "file://%s/one.txt", sha256 = "%s", dest = "fetched/one.txt" } ]\n\n[deb.deb-dummy]\ndsc = "file://%s/deb-dummy_2.0.dsc"\nsha256 = "%s"\n' "$src" "$s1" "$src" "$sd" > "$OUT/versions.toml"
  VERSIONS_FILE="$OUT/versions.toml" tools/build-package.sh tests/fixtures/files-dummy --out "$OUT"
  VERSIONS_FILE="$OUT/versions.toml" run tools/build-package.sh tests/fixtures/deb-dummy --out "$OUT"
  [ "$status" -eq 0 ]
  [ -f "$OUT/deb-dummy_2.0~roninos13+1_all.deb" ]
  [ ! -e "$OUT/Packages" ]
}

@test "[deb.*] a rebuild of the same pinned source is the same file, byte for byte" {
  # audit 9 (16 Dec): the RoninOS changelog entry carried the time of the build, so the packages the
  # tests used and the ones published (built in another job) differed in 20 rebuilds of Debian sources
  src=$(mktemp -d); echo one > "$src/one.txt"
  s1=$(sha256sum "$src/one.txt" | cut -d' ' -f1)
  sd=$(make_dsc "$src")
  printf '[files.files-dummy]\nversion = "1.0"\nfetch = [ { url = "file://%s/one.txt", sha256 = "%s", dest = "fetched/one.txt" } ]\n\n[deb.deb-dummy]\ndsc = "file://%s/deb-dummy_2.0.dsc"\nsha256 = "%s"\n' "$src" "$s1" "$src" "$sd" > "$OUT/versions.toml"
  VERSIONS_FILE="$OUT/versions.toml" tools/build-package.sh tests/fixtures/files-dummy --out "$OUT"
  VERSIONS_FILE="$OUT/versions.toml" tools/build-package.sh tests/fixtures/deb-dummy --out "$OUT"
  one=$(sha256sum < "$OUT/deb-dummy_2.0~roninos13+1_all.deb")
  sleep 2
  VERSIONS_FILE="$OUT/versions.toml" tools/build-package.sh tests/fixtures/deb-dummy --out "$OUT"
  [ "$(sha256sum < "$OUT/deb-dummy_2.0~roninos13+1_all.deb")" = "$one" ]
  # the entry takes the date of Debian's own
  x=$(mktemp -d); dpkg-deb -x "$OUT/deb-dummy_2.0~roninos13+1_all.deb" "$x"
  [ "$(zcat "$x/usr/share/doc/deb-dummy/changelog.Debian.gz" 2>/dev/null || zcat "$x"/usr/share/doc/deb-dummy/changelog.gz | sed -n '/^ -- /{s/.*>  //p;q}')" = "Tue, 08 Dec 2026 12:00:00 +0000" ] \
    || [ "$(zcat "$x"/usr/share/doc/deb-dummy/changelog*.gz | sed -n '/^ -- /{s/.*>  //p;q}')" = "Tue, 08 Dec 2026 12:00:00 +0000" ]
}

@test "a package that keeps the folder it was built in is still the same file, byte for byte" {
  # 16 Dec: quickshell keeps its compiler flags, whose -ffile-prefix-map names the build folder;
  # a new random folder each build made CI's and the ISO's quickshell differ, so nothing published
  tools/build-package.sh tests/fixtures/path-dummy --out "$OUT"
  one=$(sha256sum < "$OUT/path-dummy_1.0_all.deb")
  tools/build-package.sh tests/fixtures/path-dummy --out "$OUT"
  [ "$(sha256sum < "$OUT/path-dummy_1.0_all.deb")" = "$one" ]
}

# A native package in a temporary directory: name, version, the text it installs, build dependencies
cache_pkg() {
  local d="$BATS_TEST_TMPDIR/$1"; rm -rf "$d"; mkdir -p "$d/debian/source"
  printf '3.0 (native)\n' > "$d/debian/source/format"
  printf 'Source: %s\nSection: misc\nPriority: optional\nMaintainer: holypanda.dev <239265931+holypandadev@users.noreply.github.com>\nBuild-Depends: debhelper-compat (= 13)%s\nStandards-Version: 4.7.0\n\nPackage: %s\nArchitecture: all\nDepends: ${misc:Depends}\nDescription: cache test\n cache test\n' "$1" "${4:+, $4}" "$1" > "$d/debian/control"
  printf '%s (%s) trixie; urgency=medium\n\n  * Test.\n\n -- holypanda.dev <239265931+holypandadev@users.noreply.github.com>  Tue, 01 Dec 2026 12:00:00 +0000\n' "$1" "$2" > "$d/debian/changelog"
  printf '#!/usr/bin/make -f\n%%:\n\tdh $@\n\noverride_dh_auto_install:\n\tmkdir -p debian/%s/usr/share/%s\n\techo "%s" > debian/%s/usr/share/%s/text\n' "$1" "$1" "$3" "$1" "$1" > "$d/debian/rules"
  chmod +x "$d/debian/rules"; echo "$d"
}

@test "with a build cache, the same source and build dependencies give the cached package, the same file" {
  # 17 Dec: CI and the ISO built every package each run (hyprland alone took 20 minutes)
  d=$(cache_pkg cache-a 1.0 one)
  RONINOS_DEB_CACHE="$OUT/cache" run tools/build-package.sh "$d" --out "$OUT/debs"
  [ "$status" -eq 0 ]
  [[ $output != *"from the cache"* ]]
  one=$(sha256sum < "$OUT/debs/cache-a_1.0_all.deb")
  rm "$OUT/debs/cache-a_1.0_all.deb"
  RONINOS_DEB_CACHE="$OUT/cache" run tools/build-package.sh "$d" --out "$OUT/debs"
  [ "$status" -eq 0 ]
  [[ $output == *"cache-a from the cache"* ]]
  [ "$(sha256sum < "$OUT/debs/cache-a_1.0_all.deb")" = "$one" ]
  [ "${lines[-1]}" = "cache-a_1.0_all.deb" ]
}

@test "a package built twice that is not the same file both times is refused before it is merged (audit 18 Dec)" {
  # The build cache hid it: CI and the ISO both took dux-qt-runtime from the cache, so the publish
  # check (tools/same-debs.sh) passed until one of them built it afresh and nothing was published.
  # Pull requests build each package that is not in the cache twice and compare the files.
  d=$(cache_pkg repro-a 1.0 one)
  printf '\noverride_dh_auto_build:\n\tmkdir -p debian/random\n\thead -c 16 /dev/urandom | od -An -tx1 > debian/random/r\n\noverride_dh_installdocs:\n\tmkdir -p debian/repro-a/usr/share/repro-a\n\tcp debian/random/r debian/repro-a/usr/share/repro-a/r\n' >> "$d/debian/rules"
  RONINOS_REPRO_CHECK=1 RONINOS_DEB_CACHE="$OUT/cache" run tools/build-package.sh "$d" --out "$OUT/debs"
  echo "$output"
  [ "$status" -ne 0 ]
  [[ $output == *"repro-a_1.0_all.deb is not the same file when built twice"* ]]
  [ ! -e "$OUT/debs/repro-a_1.0_all.deb" ]
  [ -z "$(ls "$OUT/cache" 2>/dev/null)" ]                 # and it is not kept in the cache
  # a reproducible one passes, is kept, and from the cache it is not built twice
  d=$(cache_pkg repro-b 1.0 one)
  RONINOS_REPRO_CHECK=1 RONINOS_DEB_CACHE="$OUT/cache" run tools/build-package.sh "$d" --out "$OUT/debs"
  [ "$status" -eq 0 ]
  [[ $output == *"repro-b built twice: the same files"* ]]
  RONINOS_REPRO_CHECK=1 RONINOS_DEB_CACHE="$OUT/cache" run tools/build-package.sh "$d" --out "$OUT/debs"
  [ "$status" -eq 0 ]
  [[ $output == *"repro-b from the cache"* ]]
  [[ $output != *"built twice"* ]]
}

@test "a pull request builds twice only the packages it changes, named in RONINOS_REPRO_CHECK (review 18 Dec)" {
  # every package twice made each pull request's build twice as long
  d=$(cache_pkg repro-c 1.0 one)
  RONINOS_REPRO_CHECK="other repro-cc" run tools/build-package.sh "$d" --out "$OUT/debs"
  [ "$status" -eq 0 ]; [[ $output != *"built twice"* ]]
  RONINOS_REPRO_CHECK="other repro-c" run tools/build-package.sh "$d" --out "$OUT/debs"
  [ "$status" -eq 0 ]; [[ $output == *"repro-c built twice: the same files"* ]]
  RONINOS_REPRO_CHECK=all run tools/build-package.sh "$d" --out "$OUT/debs"
  [[ $output == *"repro-c built twice"* ]]
}

@test "the packages a pull request changes: its folders, its versions.toml entries; the build tools change all (review 18 Dec)" {
  r=$(mktemp -d); cp -a tools "$r/"; mkdir -p "$r/packages/a/debian" "$r/packages/b/debian"
  printf '[pkg.zed]\nversion = "1"\n\n[deb.xone-dkms]\ndsc = "x_1.dsc"\n' > "$r/versions.toml"
  echo 1 > "$r/packages/a/debian/rules"; echo 1 > "$r/packages/b/debian/rules"
  git -C "$r" init -q; git -C "$r" -c user.name=t -c user.email=t@t add -A; git -C "$r" -c user.name=t -c user.email=t@t commit -qm base
  base=$(git -C "$r" rev-parse HEAD)
  [ -z "$("$r/tools/changed-packages.sh" "$base")" ]
  echo 2 > "$r/packages/b/debian/rules"; sed -i 's/x_1/x_2/' "$r/versions.toml"
  git -C "$r" -c user.name=t -c user.email=t@t commit -qam change
  [ "$("$r/tools/changed-packages.sh" "$base")" = "b xone-dkms" ]
  echo '# changed' >> "$r/tools/build-package.sh"
  git -C "$r" -c user.name=t -c user.email=t@t commit -qam tools
  [ "$("$r/tools/changed-packages.sh" "$base")" = all ]
  # the build image changed: every package is built anew, so every one twice
  base=$(git -C "$r" rev-parse HEAD); echo changed >> "$r/tools/base-image"
  git -C "$r" -c user.name=t -c user.email=t@t commit -qam image
  [ "$("$r/tools/changed-packages.sh" "$base")" = all ]
  # audit 18 Dec: a file moved from one package to another changes both, not only the destination
  base=$(git -C "$r" rev-parse HEAD); mkdir -p "$r/packages/c/debian"
  git -C "$r" mv packages/a/debian/rules packages/c/debian/rules
  git -C "$r" -c user.name=t -c user.email=t@t commit -qm move
  [ "$("$r/tools/changed-packages.sh" "$base")" = "a c" ]
  # a path with non-ASCII characters (git quotes it by default) still names its package
  base=$(git -C "$r" rev-parse HEAD); mkdir -p "$r/packages/b/files"; echo x > "$r/packages/b/files/café ü.txt"
  git -C "$r" add -A; git -C "$r" -c user.name=t -c user.email=t@t commit -qm accents
  [ "$("$r/tools/changed-packages.sh" "$base")" = b ]
  # an entry removed from versions.toml counts as changed
  base=$(git -C "$r" rev-parse HEAD); printf '[deb.xone-dkms]\ndsc = "x_2.dsc"\n' > "$r/versions.toml"
  git -C "$r" -c user.name=t -c user.email=t@t commit -qam removed
  [ "$("$r/tools/changed-packages.sh" "$base")" = zed ]
  # the build container and the image it pulls are build tools too
  for f in tools/build/run.sh tools/pull-base; do
    base=$(git -C "$r" rev-parse HEAD); echo '# changed' >> "$r/$f"
    git -C "$r" -c user.name=t -c user.email=t@t commit -qam "$f"
    [ "$("$r/tools/changed-packages.sh" "$base")" = all ] || { echo "$f does not change all"; false; }
  done
  # a base it cannot read: all, never none
  run "$r/tools/changed-packages.sh" 0000000000000000000000000000000000000000
  [ "$output" = all ]
}

@test "with a build cache, a changed source is built again" {
  d=$(cache_pkg cache-a 1.0 one)
  RONINOS_DEB_CACHE="$OUT/cache" tools/build-package.sh "$d" --out "$OUT/debs"
  d=$(cache_pkg cache-a 1.0 two)
  RONINOS_DEB_CACHE="$OUT/cache" run tools/build-package.sh "$d" --out "$OUT/debs"
  [ "$status" -eq 0 ]
  [[ $output != *"from the cache"* ]]
  [ "$(dpkg-deb --fsys-tarfile "$OUT/debs/cache-a_1.0_all.deb" | tar -xO ./usr/share/cache-a/text)" = two ]
}

@test "with a build cache, a package is built again when a package built here that it builds against changed" {
  # same version, other contents: the version alone would hide it
  a=$(cache_pkg cache-a 1.0 one); b=$(cache_pkg cache-b 1.0 bee cache-a)
  RONINOS_DEB_CACHE="$OUT/cache" tools/build-package.sh "$a" --out "$OUT/debs"
  RONINOS_DEB_CACHE="$OUT/cache" tools/build-package.sh "$b" --out "$OUT/debs"
  RONINOS_DEB_CACHE="$OUT/cache" run tools/build-package.sh "$b" --out "$OUT/debs"
  [[ $output == *"cache-b from the cache"* ]]
  a=$(cache_pkg cache-a 1.0 two)
  RONINOS_DEB_CACHE="$OUT/cache" tools/build-package.sh "$a" --out "$OUT/debs"
  RONINOS_DEB_CACHE="$OUT/cache" run tools/build-package.sh "$b" --out "$OUT/debs"
  [ "$status" -eq 0 ]
  [[ $output != *"from the cache"* ]]
}

@test "with a build cache, a cached package whose file was changed is never used" {
  d=$(cache_pkg cache-a 1.0 one)
  RONINOS_DEB_CACHE="$OUT/cache" tools/build-package.sh "$d" --out "$OUT/debs"
  one=$(sha256sum < "$OUT/debs/cache-a_1.0_all.deb")
  for f in "$OUT"/cache/*/cache-a_1.0_all.deb; do echo junk >> "$f"; done
  RONINOS_DEB_CACHE="$OUT/cache" run tools/build-package.sh "$d" --out "$OUT/debs"
  [ "$status" -eq 0 ]
  [[ $output != *"from the cache"* ]]
  [ "$(sha256sum < "$OUT/debs/cache-a_1.0_all.deb")" = "$one" ]
}

@test "with a build cache, a source that makes two packages gets both back from the cache" {
  d=$(cache_pkg cache-a 1.0 one)
  printf '\nPackage: cache-a-extra\nArchitecture: all\nDepends: ${misc:Depends}\nDescription: cache test extra\n cache test extra\n' >> "$d/debian/control"
  RONINOS_DEB_CACHE="$OUT/cache" tools/build-package.sh "$d" --out "$OUT/debs"
  [ -f "$OUT/debs/cache-a-extra_1.0_all.deb" ]
  rm "$OUT"/debs/*.deb
  RONINOS_DEB_CACHE="$OUT/cache" run tools/build-package.sh "$d" --out "$OUT/debs"
  [ "$status" -eq 0 ]
  [[ $output == *"cache-a from the cache"* ]]
  [ -f "$OUT/debs/cache-a_1.0_all.deb" ]
  [ -f "$OUT/debs/cache-a-extra_1.0_all.deb" ]
}

@test "without a build cache nothing is cached" {
  d=$(cache_pkg cache-a 1.0 one)
  run tools/build-package.sh "$d" --out "$OUT/debs"
  [ "$status" -eq 0 ]
  [[ $output != *"from the cache"* ]]
  [ ! -e "$OUT/cache" ]
}

@test "[deb.*] applies the package directory's patches/ before building" {
  src=$(mktemp -d); echo one > "$src/one.txt"
  s1=$(sha256sum "$src/one.txt" | cut -d' ' -f1)
  sd=$(make_dsc "$src")
  printf '[files.files-dummy]\nversion = "1.0"\nfetch = [ { url = "file://%s/one.txt", sha256 = "%s", dest = "fetched/one.txt" } ]\n\n[deb.deb-patched]\ndsc = "file://%s/deb-dummy_2.0.dsc"\nsha256 = "%s"\npatches = "%s"\n' "$src" "$s1" "$src" "$sd" "$(cat tests/fixtures/deb-patched/patches/*.patch | sha256sum | cut -d' ' -f1)" > "$OUT/versions.toml"
  VERSIONS_FILE="$OUT/versions.toml" tools/build-package.sh tests/fixtures/files-dummy --out "$OUT"
  VERSIONS_FILE="$OUT/versions.toml" run tools/build-package.sh tests/fixtures/deb-patched --out "$OUT"
  [ "$status" -eq 0 ]
  [ "$(dpkg-deb -f "$OUT/deb-dummy_2.0~roninos13+1_all.deb" Description | head -n 1)" = "test, patched by RoninOS" ]
}

@test "[deb.*] a change to its patches needs a new version: the build stops until rev is raised (audit 20 Dec)" {
  # every rebuild was <version>~roninos13+1: a new patch (Hyprland's) kept the version, so apt on an
  # installed PC saw nothing to update
  src=$(mktemp -d); echo one > "$src/one.txt"
  s1=$(sha256sum "$src/one.txt" | cut -d' ' -f1)
  sd=$(make_dsc "$src")
  sum=$(cat tests/fixtures/deb-patched/patches/*.patch | sha256sum | cut -d' ' -f1)
  base=$(printf '[files.files-dummy]\nversion = "1.0"\nfetch = [ { url = "file://%s/one.txt", sha256 = "%s", dest = "fetched/one.txt" } ]\n\n[deb.deb-patched]\ndsc = "file://%s/deb-dummy_2.0.dsc"\nsha256 = "%s"\n' "$src" "$s1" "$src" "$sd")
  printf '%s\n' "$base" > "$OUT/versions.toml"
  VERSIONS_FILE="$OUT/versions.toml" tools/build-package.sh tests/fixtures/files-dummy --out "$OUT"
  # no sum recorded for its patches: refused, saying what to do
  VERSIONS_FILE="$OUT/versions.toml" run tools/build-package.sh tests/fixtures/deb-patched --out "$OUT"
  [ "$status" -ne 0 ]
  [[ "$output" == *"patches of deb-patched changed"* ]]
  [[ "$output" == *"$sum"* ]]
  # a sum that is not theirs: refused too
  printf '%s\npatches = "%064d"\nrev = 2\n' "$base" 0 > "$OUT/versions.toml"
  VERSIONS_FILE="$OUT/versions.toml" run tools/build-package.sh tests/fixtures/deb-patched --out "$OUT"
  [ "$status" -ne 0 ]
  [[ "$output" == *"patches of deb-patched changed"* ]]
  # their sum, with rev raised: built as +2
  printf '%s\npatches = "%s"\nrev = 2\n' "$base" "$sum" > "$OUT/versions.toml"
  VERSIONS_FILE="$OUT/versions.toml" run tools/build-package.sh tests/fixtures/deb-patched --out "$OUT"
  [ "$status" -eq 0 ]
  [ -f "$OUT/deb-dummy_2.0~roninos13+2_all.deb" ]
}

@test "[deb.*] a package patched from trixie sorts above Debian's own and its security updates (23 Dec: plymouth)" {
  # ~roninos13 sorts below the same version of Debian: the ISO or an update would take Debian's, unpatched
  src=$(mktemp -d); echo one > "$src/one.txt"
  s1=$(sha256sum "$src/one.txt" | cut -d' ' -f1)
  sd=$(make_dsc "$src")
  sum=$(cat tests/fixtures/deb-patched/patches/*.patch | sha256sum | cut -d' ' -f1)
  printf '[files.files-dummy]\nversion = "1.0"\nfetch = [ { url = "file://%s/one.txt", sha256 = "%s", dest = "fetched/one.txt" } ]\n\n[deb.deb-patched]\nsuite = "trixie"\ndsc = "file://%s/deb-dummy_2.0.dsc"\nsha256 = "%s"\npatches = "%s"\n\n[deb.deb-dummy]\nsuite = "trixie"\ndsc = "file://%s/deb-dummy_2.0.dsc"\nsha256 = "%s"\n' "$src" "$s1" "$src" "$sd" "$sum" "$src" "$sd" > "$OUT/versions.toml"
  VERSIONS_FILE="$OUT/versions.toml" tools/build-package.sh tests/fixtures/files-dummy --out "$OUT"
  VERSIONS_FILE="$OUT/versions.toml" tools/build-package.sh tests/fixtures/deb-patched --out "$OUT"
  v=$(dpkg-deb -f "$OUT"/deb-dummy_2.0+roninos13+1_all.deb Version)
  dpkg --compare-versions "$v" gt 2.0
  dpkg --compare-versions "$v" gt 2.0+deb13u1
  dpkg --compare-versions "$v" lt 2.1
  # the same for one that only trixie-backports has (28 Dec: the screen sharing service)
  rm "$OUT"/deb-dummy_2.0+roninos13+1_all.deb; sed -i 's/^suite = "trixie"$/suite = "trixie-backports"/' "$OUT/versions.toml"
  VERSIONS_FILE="$OUT/versions.toml" tools/build-package.sh tests/fixtures/deb-patched --out "$OUT"
  [ -f "$OUT"/deb-dummy_2.0+roninos13+1_all.deb ]
  # without a patch there is no reason to rebuild what trixie has
  VERSIONS_FILE="$OUT/versions.toml" run tools/build-package.sh tests/fixtures/deb-dummy --out "$OUT"
  [ "$status" -ne 0 ]
  [[ "$output" == *"without a patch"* ]]
}

@test "roninos-branding: a graphics driver loads with the splash closed, and it comes back only before the login screen" {
  # a PC in a folder: what systemctl, plymouth and modprobe are asked is written down in order
  d=$(mktemp -d); mkdir "$d/bin"
  printf '#!/bin/sh\ncase "$*" in *plymouth-quit*) cat "%s/quit" ;; show*) echo active ;; *) echo "systemctl $*" >> "%s/log" ;; esac\n' "$d" "$d" > "$d/bin/systemctl"
  printf '#!/bin/sh\n[ "$1" = --ping ] || echo "plymouth $*" >> "%s/log"\n' "$d" > "$d/bin/plymouth"
  printf '#!/bin/sh\n[ ! -e /run/roninos/graphics-loading ] || echo held >> "%s/log"\necho "modprobe $*" >> "%s/log"\nexit 3\n' "$d" "$d" > "$d/bin/modprobe"
  printf '#!/bin/sh\nexit 1\n' > "$d/bin/pidof"
  chmod +x "$d"/bin/*
  g=packages/roninos-branding/files/libexec/load-graphics
  echo inactive > "$d/quit"
  PATH="$d/bin:$PATH" run sh "$g" nouveau modeset=1
  [ "$status" -eq 3 ]   # the driver's own answer
  [ "$(cat "$d/log")" = "$(printf '%s\n' 'plymouth quit' held 'modprobe --ignore-install nouveau modeset=1' 'systemctl --no-block restart plymouth-start.service')" ]
  [ ! -e /run/roninos/graphics-loading ]
  # with the start over, only the driver
  : > "$d/log"; echo active > "$d/quit"
  PATH="$d/bin:$PATH" run sh "$g" nouveau
  [ "$(cat "$d/log")" = 'modprobe --ignore-install nouveau' ]
}

# Qt knows a screen's compiled copy by its file's date, and a package gives every file its changelog's: with the same
# date, a PC that updates keeps running the old screen (25 Dec, in a test).
@test "a changed screen reaches a PC that has the published one: its package's changelog is dated later" {
  # without main's history this would be skipped on GitHub, always; there, it is a failure
  sed -n '/^  tool-tests:/,/run:/p' .github/workflows/ci.yml > "$BATS_TEST_TMPDIR/job"
  grep -q 'fetch-depth: 0' "$BATS_TEST_TMPDIR/job"
  grep -q 'env NEEDS_MAIN=1 bats' "$BATS_TEST_TMPDIR/job"
  if ! git rev-parse -q --verify origin/main >/dev/null; then
    echo "origin/main is not here"
    [ -z "${NEEDS_MAIN:-}" ] || false
    skip "no origin/main here"
  fi
  bad=""
  for p in dms roninos-snap roninhub; do
    if git diff --quiet origin/main -- "packages/$p" ":!packages/$p/debian/changelog"; then continue; fi
    old=$(git show "origin/main:packages/$p/debian/changelog" | dpkg-parsechangelog -l - -S Timestamp)
    new=$(dpkg-parsechangelog -l "packages/$p/debian/changelog" -S Timestamp)
    echo "$p: published $old, here $new"
    [ "$new" -gt "$old" ] || bad="$bad $p"
  done
  [ -z "$bad" ]
}

@test "every [deb.*] package with patches records their sum in versions.toml" {
  python3 - <<'PY'
import tomllib, glob, hashlib, os, sys
d = tomllib.load(open("versions.toml", "rb")).get("deb", {})
bad = []
for name, e in d.items():
    ps = sorted(glob.glob(f"packages/{name}/patches/*.patch"))
    if not ps:
        if "patches" in e: bad.append(f"{name}: patches recorded but none in packages/{name}/patches")
        continue
    s = hashlib.sha256(b"".join(open(p, "rb").read() for p in ps)).hexdigest()
    if e.get("patches") != s: bad.append(f"{name}: patches = {e.get('patches')}, the files give {s}")
    if not isinstance(e.get("rev", 1), int) or e.get("rev", 1) < 1: bad.append(f"{name}: bad rev")
print("\n".join(bad)); sys.exit(1 if bad else 0)
PY
}

@test "[deb.*] refuses a .dsc whose sha256 does not match" {
  src=$(mktemp -d); make_dsc "$src" >/dev/null
  printf '[deb.deb-dummy]\ndsc = "file://%s/deb-dummy_2.0.dsc"\nsha256 = "%064d"\n' "$src" 0 > "$OUT/versions.toml"
  VERSIONS_FILE="$OUT/versions.toml" run tools/build-package.sh tests/fixtures/deb-dummy --out "$OUT"
  [ "$status" -ne 0 ]
  [[ "$output" == *"checksum mismatch for deb-dummy"* ]]
}

@test "[deb.*] refuses source files that do not match the sums in the pinned .dsc" {
  src=$(mktemp -d); sd=$(make_dsc "$src")
  # Someone swaps the tarball on the server; the .dsc (pinned) is untouched.
  # (a real source tree, changed: what a swapped tarball would look like)
  t=$(ls "$src"/deb-dummy_2.0.tar.*); sed -i 's/^Description: test$/Description: swapped/' "$src/deb-dummy-2.0/debian/control"
  tar -cJf "$t" -C "$src" deb-dummy-2.0
  printf '[deb.deb-dummy]\ndsc = "file://%s/deb-dummy_2.0.dsc"\nsha256 = "%s"\n' "$src" "$sd" > "$OUT/versions.toml"
  VERSIONS_FILE="$OUT/versions.toml" run tools/build-package.sh tests/fixtures/deb-dummy --out "$OUT"
  [ "$status" -ne 0 ]
  [[ "$output" == *"cannot unpack"* ]]
  [ ! -e "$OUT/deb-dummy_2.0~roninos13+1_all.deb" ]
}

@test "roninos-archive-keyring ships the archive key and the RoninOS apt source" {
  run tools/build-package.sh packages/roninos-archive-keyring --out "$OUT"
  [ "$status" -eq 0 ]
  x=$(mktemp -d); dpkg-deb -x "$OUT"/roninos-archive-keyring_*_all.deb "$x"
  fpr=$(gpg --batch --show-keys --with-colons "$x/usr/share/keyrings/roninos-archive-keyring.pgp" | awk -F: '/^fpr/{print $10; exit}')
  [ "$fpr" = A0216CD59366C05BF2DDB98BFE4E09805583EE19 ]
  ! gpg --batch --show-keys "$x/usr/share/keyrings/roninos-archive-keyring.pgp" 2>&1 | grep -q '^sec' || false
  src="$x/etc/apt/sources.list.d/roninos.sources"
  grep -qx 'URIs: https://github.com/holypandadev/RoninOS/releases/latest/download/' "$src"
  grep -qx 'Suites: ./' "$src"
  grep -qx 'Signed-By: /usr/share/keyrings/roninos-archive-keyring.pgp' "$src"
}

@test "[git.*] checks out the submodules the pinned commit records" {
  src=$(mktemp -d)
  git init -q "$src/sub"; echo shape > "$src/sub/shape.js"
  git -C "$src/sub" add . && git -C "$src/sub" -c user.name=t -c user.email=t@example.invalid commit -qm sub
  git init -q "$src/top"; echo top > "$src/top/README"
  git -C "$src/top" -c protocol.file.allow=always submodule -q add "$src/sub" shapes
  git -C "$src/top" add . && git -C "$src/top" -c user.name=t -c user.email=t@example.invalid commit -qm top
  commit=$(git -C "$src/top" rev-parse HEAD)
  printf '[git.git-dummy]\nrepo = "%s"\ncommit = "%s"\n' "$src/top" "$commit" > "$OUT/versions.toml"
  mkdir -p "$OUT/pkgdir/git-dummy/debian"
  printf 'git-dummy (1.0) trixie; urgency=medium\n\n  * Test.\n\n -- T <t@example.invalid>  Tue, 08 Dec 2026 12:00:00 +0000\n' > "$OUT/pkgdir/git-dummy/debian/changelog"
  printf 'Source: git-dummy\nMaintainer: T <t@example.invalid>\nBuild-Depends: debhelper-compat (= 13)\n\nPackage: git-dummy\nArchitecture: all\nDescription: test\n test\n' > "$OUT/pkgdir/git-dummy/debian/control"
  printf '#!/usr/bin/make -f\n%%:\n\tdh $@\noverride_dh_auto_install:\n\tinstall -Dm644 shapes/shape.js debian/git-dummy/usr/share/git-dummy/shape.js\n' > "$OUT/pkgdir/git-dummy/debian/rules"
  chmod 755 "$OUT/pkgdir/git-dummy/debian/rules"
  VERSIONS_FILE="$OUT/versions.toml" run tools/build-package.sh "$OUT/pkgdir/git-dummy" --out "$OUT"
  echo "$output" | tail -n 5
  [ "$status" -eq 0 ]
  x=$(mktemp -d); dpkg-deb -x "$OUT"/git-dummy_1.0_all.deb "$x"
  grep -qx shape "$x/usr/share/git-dummy/shape.js"
}

@test "roninos-branding sets up fastfetch: RoninOS logo, system and hardware info, shown when a terminal opens" {
  run tools/build-package.sh packages/roninos-branding --out "$OUT"
  [ "$status" -eq 0 ]
  deb=$(ls "$OUT"/roninos-branding_*_all.deb)
  x=$(mktemp -d); dpkg-deb -x "$deb" "$x"
  c="$x/etc/fastfetch/config.jsonc"
  # JSON with comments: strip // comments, then it must parse
  sed 's#^ *//.*##' "$c" | jq -e . >/dev/null
  logo=$(sed 's#^ *//.*##' "$c" | jq -r '.logo.source')
  [ "$logo" = /usr/share/roninos/fastfetch/roninos-logo.ansi ]
  [ -s "$x$logo" ]
  grep -q $'\e\[38;2;2[23][0-9];' "$x$logo"   # drawn in the logo's red
  mods=$(sed 's#^ *//.*##' "$c" | jq -r '.modules[] | if type == "object" then .type else . end')
  # The kernel line names the kernel without Debian's "+debNN" build tag
  sed 's#^ *//.*##' "$c" | jq -e '[.modules[] | objects | select(.key == "Kernel")] | length == 1 and (.[0].type == "command") and (.[0].text | test("deb"))' >/dev/null
  [ "$(echo 7.3.10-roninos | sh -c "$(sed 's#^ *//.*##' "$c" | jq -r '.modules[] | objects | select(.key == "Kernel") | .text' | sed 's/uname -r/cat/')")" = 7.3.10-roninos ]
  for m in os host uptime packages shell de wm terminal cpu gpu memory swap disk display; do
    grep -qx "$m" <<<"$mods"
  done
  [ "$(grep -cx break <<<"$mods")" -eq 1 ]   # one list: the only empty line is above the colours (owner 23 Dec)
  ! grep -qx localip <<<"$mods" || false    # no IP addresses in screenshots people share
  f="$x/usr/share/fish/vendor_conf.d/roninos-fastfetch.fish"
  grep -q 'status is-interactive' "$f"
  grep -q 'VTE_VERSION' "$f"          # GNOME Terminal (VTE), not the text console
  # The logo is drawn from the original logo at 36x17 cells, in letters, and the config gives that size
  [ "$(sed 's#^ *//.*##' "$c" | jq -c '[.logo.width, .logo.height]')" = '[36,17]' ]
  [ "$(sed 's/\x1b\[[0-9;]*m//g' "$x$logo" | wc -l)" -eq 17 ]
  sed 's/\x1b\[[0-9;]*m//g' "$x$logo" | awk 'length($0) > 36 { exit 1 }'
  ! grep -q $'\e\[48;' "$x$logo" || false     # foreground only: no boxes in another background colour
  # letters and signs every font has, as Fedora, Arch and Kubuntu draw theirs (owner 29 Dec)
  ! sed 's/\x1b\[[0-9;]*m//g' "$x$logo" | LC_ALL=C grep -q '[^ -~]' || false
  ! grep -q $'\e\[?25' "$x$logo" || false     # no cursor codes
  grep -q 'RONINOS_FASTFETCH_SHOWN' "$f"
  fish -n "$f" 2>/dev/null || ! command -v fish >/dev/null
}

@test "fastfetch never draws text over its logo: logo on top when too narrow, none when also too short" {
  command -v fish >/dev/null || { apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends fish >/dev/null 2>&1; }
  run tools/build-package.sh packages/roninos-branding --out "$OUT"
  [ "$status" -eq 0 ]
  x=$(mktemp -d); dpkg-deb -x "$(ls "$OUT"/roninos-branding_*_all.deb)" "$x"
  f="$x/usr/share/fish/vendor_conf.d/roninos-fastfetch.fish"
  # A stand-in fastfetch: 20 lines of text 60 columns wide (a long CPU or computer name); it records how it is run.
  bin=$(mktemp -d); log="$bin/calls"
  printf '#!/bin/sh\ncase " $* " in *" --pipe true "*) for i in $(seq 20); do printf "%%060d\\n" 0; done; printf "%%060d\\033[40m\\033[41m\\033[42m\\033[m\\n" 0;; *) echo "$*" >> %s;; esac\n' "$log" > "$bin/fastfetch"
  chmod +x "$bin/fastfetch"
  ff() { : > "$log"; PATH="$bin:$PATH" VTE_VERSION=8000 COLUMNS=$1 LINES=$2 fish -i -c "source $f" </dev/null >/dev/null 2>&1; cat "$log"; }
  # 80x50: 40 columns of logo + 60 of text do not fit side by side, the logo fits on top
  [ "$(ff 80 50)" = "--logo-position top" ]
  # 80x24 (GNOME Terminal's own default): the logo on top would scroll off, so no logo
  [ "$(ff 80 24)" = "--logo none" ]
  # 110x30, the size RoninOS opens it at: at the side. The colours' codes were counted as text, and it had no logo.
  [ "$(ff 110 30)" = "" ]
  [ "$(wc -l < "$log")" -eq 1 ]
  # 200 columns: the logo stays at the side
  [ "$(ff 200 50)" = "" ]
  [ "$(wc -l < "$log")" -eq 1 ]
}

@test "GNOME Terminal opens fish by default for every user (dconf system default)" {
  run tools/build-package.sh packages/roninos-desktop --out "$OUT"
  [ "$status" -eq 0 ]
  deb=$(ls "$OUT"/roninos-desktop_*_all.deb); x=$(mktemp -d); dpkg-deb -x "$deb" "$x"
  grep -qx 'system-db:local' "$x/etc/dconf/profile/user"
  k="$x/etc/dconf/db/local.d/10-roninos-terminal"
  grep -qx "\[org/gnome/terminal/legacy/profiles:/:b1dcc9dd-5262-4d8d-a863-c897e6d979b9\]" "$k"
  grep -qx 'use-custom-command=true' "$k"
  grep -qx "custom-command='fish'" "$k"
  # wide enough for fastfetch's logo and text side by side
  grep -qx 'default-size-columns=110' "$k"
  grep -qx 'default-size-rows=30' "$k"
  # its own title bar (header bar), as in GNOME: no second bar is drawn on top of it
  grep -qx '\[org/gnome/terminal/legacy\]' "$k"
  grep -qx 'headerbar=@mb true' "$k"
  dpkg-deb -f "$deb" Depends | grep -qw dconf-cli
  dpkg-deb -e "$deb" "$x/ctl"; grep -q 'dconf update' "$x/ctl/postinst"
}

@test "roninos-desktop installs RoninHub, the system's app store and updater" {
  deps=$(sed -n '/^Package: roninos-desktop/,/^Description/p' packages/roninos-desktop/debian/control)
  grep -qw roninhub <<<"$deps"
}

@test "roninos-desktop installs fastfetch and fish (the terminal's shell)" {
  deps=$(sed -n '/^Package: roninos-desktop/,/^Description/p' packages/roninos-desktop/debian/control)
  grep -qw fastfetch <<<"$deps"
  grep -qw fish <<<"$deps"
}

@test "roninos-desktop decodes video on the GPU for AMD, Intel (new and old) and NVIDIA (nouveau)" {
  deps=$(sed -n '/^Package: roninos-desktop/,/^Description/p' packages/roninos-desktop/debian/control)
  grep -qw mesa-va-drivers <<<"$deps"          # AMD radeonsi and nouveau
  grep -qw intel-media-va-driver <<<"$deps"    # Intel Broadwell and newer
  grep -qw i965-va-driver <<<"$deps"           # older Intel
  grep -qw mesa-vulkan-drivers <<<"$deps"      # radv, anv, nvk
}

@test "GTK apps show minimize, maximize and close, as in KDE (dconf system default)" {
  # 2026-12-10: Nautilus, GNOME Terminal and Helium showed only close.
  k=packages/roninos-desktop/files/dconf/10-roninos-windows
  grep -qx '\[org/gnome/desktop/wm/preferences\]' "$k"
  grep -qx "button-layout='appmenu:minimize,maximize,close'" "$k"
}

@test "roninos-desktop has what the desktop needs with recommends off: certificates, portals, xdg-open, dialogs" {
  # 2026-12-10, preview ISO: no CA certificates (Flathub over HTTPS failed: RoninHub empty), no portal
  # frontend or GTK portal (white Nautilus, slow app starts), no xdg-open (the trash did nothing),
  # no zenity (winetricks), no hyprland-guiutils (Hyprland's warning at start).
  deps=$(sed -n '/^Package: roninos-desktop/,/^Description/p' packages/roninos-desktop/debian/control)
  for p in ca-certificates xdg-desktop-portal xdg-desktop-portal-gtk xdg-utils zenity hyprland-guiutils \
           gnome-keyring upower wl-clipboard brightnessctl zed grim slurp; do   # 2026-12-29: Hyprland's portal takes screenshots with grim
    grep -qw -- "$p" <<<"$deps" || { echo "missing $p"; return 1; }
  done
}

@test "the dock's trash opens in Files (xdg-open needs a handler for trash:///)" {
  grep -qx 'files/mimeapps.list etc/xdg/' packages/roninos-desktop/debian/install
  grep -qx '\[Default Applications\]' packages/roninos-desktop/files/mimeapps.list
  grep -qx 'x-scheme-handler/trash=org.gnome.Nautilus.desktop' packages/roninos-desktop/files/mimeapps.list
  # the system's default apps, shown in RoninHub's Settings: Firefox, Files, Zed (Zed also claims folders)
  m=packages/roninos-desktop/files/mimeapps.list
  for t in x-scheme-handler/http x-scheme-handler/https text/html; do grep -qx "$t=firefox.desktop" $m; done
  grep -qx 'inode/directory=org.gnome.Nautilus.desktop' $m
  grep -qx 'text/plain=dev.zed.Zed.desktop' $m
}

@test "GRUB stays hidden when RoninOS is the only system and shows its menu when another one is found" {
  run tools/build-package.sh packages/roninos-branding --out "$OUT"
  [ "$status" -eq 0 ]
  x=$(mktemp -d); dpkg-deb -x "$(ls "$OUT"/roninos-branding_*_all.deb)" "$x"
  cfg="$x/etc/default/grub.d/roninos.cfg"
  [ -f "$cfg" ]
  bin=$(mktemp -d)
  # grub-mkconfig sources the file with sh: alone, the menu waits 1 s hidden (Esc shows it)
  printf '#!/bin/sh\nexit 0\n' > "$bin/os-prober"; chmod +x "$bin/os-prober"
  [ "$(PATH="$bin:$PATH" sh -c ". '$cfg'; echo \$GRUB_TIMEOUT_STYLE \$GRUB_TIMEOUT")" = "hidden 1" ]
  # with Windows on another disk: the menu shows for 5 s and lists it
  printf '#!/bin/sh\necho /dev/sdb1:Windows Boot Manager:Windows:efi\n' > "$bin/os-prober"
  [ "$(PATH="$bin:$PATH" sh -c ". '$cfg'; echo \$GRUB_TIMEOUT_STYLE \$GRUB_TIMEOUT \$GRUB_DISABLE_OS_PROBER")" = "menu 5 false" ]
  # without os-prober, nothing else can be listed: hidden
  # the installed system has os-prober (roninos-desktop depends on it)
  grep -q "os-prober" packages/roninos-desktop/debian/control
  empty=$(mktemp -d)
  [ "$(PATH="$empty" /bin/sh -c ". '$cfg'; echo \$GRUB_TIMEOUT_STYLE")" = hidden ]
  # GRUB's small font, 0.7 s less at every start; the whole one where the language needs it, and a font someone set
  small="$bin/euro.pf2"; : > "$small"
  font() { PATH="$bin:$PATH" LANG=$1 GRUB_FONT=${2:-} RONINOS_GRUB_SMALL_FONT=${3:-$small} sh -ec ". '$cfg'; echo \$GRUB_FONT"; }
  [ "$(font es_PR.UTF-8)" = "$small" ]
  [ "$(font C)" = "$small" ]
  [ -z "$(font es_PR.UTF-8 "" /not/there.pf2)" ]
  [ -z "$(font ja_JP.UTF-8)" ]
  [ -z "$(font pa_IN.UTF-8)" ]
  [ -z "$(font zh_CN.UTF-8)" ]
  [ "$(font en_US.UTF-8 /x.pf2)" = /x.pf2 ]
  # the boot entry is the saved one: RoninHub's update falls back to the previous kernel with grub-set-default
  [ "$(PATH="$empty" /bin/sh -c ". '$cfg'; echo \$GRUB_DEFAULT")" = saved ]
  # an update applies it at once, not only at the next kernel update
  grep -q 'update-grub' packages/roninos-branding/debian/postinst
}

@test "WiFi connects and the clock keeps itself right: the WiFi supplicant, its regulatory database and time sync come with the desktop" {
  # 17 Dec: the ISO (built without Recommends) had network-manager but no wpasupplicant, so no WiFi
  # could connect, and no systemd-timesyncd, so a wrong clock was never corrected
  deps=$(sed -n '/^Package: roninos-desktop/,/^Description/p' packages/roninos-desktop/debian/control)
  for p in wpasupplicant wireless-regdb systemd-timesyncd; do grep -qw -- "$p" <<<"$deps" || { echo "missing $p"; false; }; done
}

@test "sound works on Intel laptops (SOF) and USB audio: ALSA's UCM and topology profiles come with the desktop" {
  # PikaOS's base audio depends on alsa-ucm-conf; without it SOF laptops show only "Dummy Output"
  deps=$(sed -n '/^Package: roninos-desktop/,/^Description/p' packages/roninos-desktop/debian/control)
  for p in alsa-ucm-conf alsa-topology-conf; do grep -qw -- "$p" <<<"$deps" || { echo "missing $p"; false; }; done
}

@test "the text console and the emergency shell use the keyboard chosen in the installer: console-setup and kbd" {
  deps=$(sed -n '/^Package: roninos-desktop/,/^Description/p' packages/roninos-desktop/debian/control)
  for p in console-setup kbd; do grep -qw -- "$p" <<<"$deps" || { echo "missing $p"; false; }; done
}

@test "everyday hardware just works: .local names, the second GPU of a laptop, fingerprint readers, newer laptop cameras, VM guests, other disks' file systems" {
  deps=$(sed -n '/^Package: roninos-desktop/,/^Description/p' packages/roninos-desktop/debian/control)
  # avahi-daemon: libnss-mdns asks it (it came only by chance, through ipp-usb); dnsmasq-base:
  # NetworkManager's hotspot and shared connections (both Recommends, dropped: audit 17 Dec)
  for p in libnss-mdns avahi-daemon dnsmasq-base switcheroo-control fprintd libpam-fprintd pipewire-libcamera spice-vdagent qemu-guest-agent open-vm-tools xfsprogs f2fs-tools \
           bolt usb-modeswitch modemmanager libmtp-runtime firmware-zd1211 atmel-firmware bluez-firmware; do
    grep -qw -- "$p" <<<"$deps" || { echo "missing $p"; false; }
  done
  # Thunderbolt docks (bolt lets them in), USB WiFi adapters and modems that first show up as a CD
  # (usb-modeswitch), laptops with 4G, phones over USB, older WiFi and Bluetooth (reviewed 22 Dec
  # against what CachyOS and Bazzite install)
  # nothing that listens on the network unasked: nfs-common would start rpcbind on port 111
  ! grep -qw -- nfs-common <<<"$deps" || false
  # not lvm2: its udev rules switch on an old system's volume groups in the live system, and the
  # installer's wipe of that disk then fails with "device busy" (review 17 Dec)
  ! grep -qw -- lvm2 <<<"$deps" || false
}

@test "the login screen never hangs on a burst of mounts (docker, podman, AppImages): systemd's mount rate limit is raised" {
  f=packages/roninos-tuning/files/system.conf.d/50-roninos-mount-burst.conf
  grep -qx '\[Manager\]' "$f"
  grep -qx 'ManagerEnvironment=SYSTEMD_DEFAULT_MOUNT_RATE_LIMIT_BURST=200' "$f"
  grep -rq "system.conf.d/50-roninos-mount-burst.conf" packages/roninos-tuning/debian/
}

@test "GTX 900 and 10 cards wake from suspend: the 580 driver's suspend, resume and hibernate services are turned on" {
  # NVreg_PreserveVideoMemoryAllocations=1 needs them; Nvidia's package ships them with a preset
  # that Debian never applies, and has no postinst
  f=packages/roninos-nvidia-legacy/debian/roninos-nvidia-legacy.postinst
  for u in nvidia-suspend nvidia-resume nvidia-hibernate nvidia-suspend-then-hibernate; do
    grep -q "$u" "$f" || { echo "missing $u"; false; }
  done
  grep -q '#DEBHELPER#' "$f"
  grep -q '\[ -z "\$2" \]' "$f"     # first install only: a unit its owner turned off stays off
  # removed and installed again: prerm turned them off, so they come back on (review 17 Dec)
  grep -q 'touch /var/lib/roninos-nvidia-legacy/suspend-units-off' packages/roninos-nvidia-legacy/debian/roninos-nvidia-legacy.prerm
  grep -q '\[ -e /var/lib/roninos-nvidia-legacy/suspend-units-off \]' "$f"
  grep -q 'rm -rf /var/lib/roninos-nvidia-legacy' packages/roninos-nvidia-legacy/debian/roninos-nvidia-legacy.postrm   # purge leaves nothing
  ! grep -q 'nvidia-powerd' "$f" || false
}

@test "the shell and the login screen keep less video memory on Nvidia: their processes get the driver's Wayland compositor profile" {
  # DMS 2.2 draws in its own processes (dms, dms-greeter; dux-qt-runtime inside), RoninOS Snap in qs
  for p in roninos-nvidia roninos-nvidia-legacy; do
    f=packages/$p/files/50-roninos-quickshell.json
    python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); n={r["pattern"]["matches"] for r in d["rules"]}; assert {"dms","dms-greeter","qs","quickshell"} <= n, n; assert d["profiles"][0]["settings"][0] == {"key": "GLVidHeapReuseRatio", "value": 0}' "$f"
    cat packages/$p/debian/*install | grep -q "50-roninos-quickshell.json etc/nvidia/nvidia-application-profiles-rc.d/"
  done
}

@test "the kernel's harmless notices (SGX off in the BIOS) stay off the screen while it starts, live and installed" {
  # owner 17 Dec: "x86/cpu: SGX disabled or unsupported by BIOS." on a black screen before the installer
  grep -qE -- '--bootappend-live "boot=live components[^ "]* quiet loglevel=3 splash ' live/auto/config
  run tools/build-package.sh packages/roninos-branding --out "$OUT"
  [ "$status" -eq 0 ]
  x=$(mktemp -d); dpkg-deb -x "$(ls "$OUT"/roninos-branding_*_all.deb)" "$x"
  cfg="$x/etc/default/grub.d/roninos.cfg"; empty=$(mktemp -d)
  [ "$(PATH="$empty" GRUB_CMDLINE_LINUX_DEFAULT=quiet /bin/sh -c ". '$cfg'; . '$cfg'; echo \$GRUB_CMDLINE_LINUX_DEFAULT")" = "quiet loglevel=3 splash" ]
  [ "$(PATH="$empty" GRUB_CMDLINE_LINUX_DEFAULT="quiet loglevel=7" /bin/sh -c ". '$cfg'; echo \$GRUB_CMDLINE_LINUX_DEFAULT")" = "quiet loglevel=7 splash" ]
  # someone who turned the picture off keeps it off
  [ "$(PATH="$empty" GRUB_CMDLINE_LINUX_DEFAULT="quiet nosplash" /bin/sh -c ". '$cfg'; echo \$GRUB_CMDLINE_LINUX_DEFAULT")" = "quiet nosplash loglevel=3" ]
}

@test "the installed system's boot menu looks like the ISO's: dark, the logo, red countdown, not GRUB's blue one (owner 18 Dec)" {
  run tools/build-package.sh packages/roninos-branding --out "$OUT"
  [ "$status" -eq 0 ]
  x=$(mktemp -d); dpkg-deb -x "$(ls "$OUT"/roninos-branding_*_all.deb)" "$x"
  cfg="$x/etc/default/grub.d/roninos.cfg"; empty=$(mktemp -d)
  theme=$(PATH="$empty" /bin/sh -c ". '$cfg'; echo \$GRUB_THEME")
  [ "$theme" = /usr/share/grub/themes/roninos/theme.txt ]
  t="$x$theme"; [ -f "$t" ]
  grep -qx 'desktop-image: "background.png"' "$t"; [ -f "$x/usr/share/grub/themes/roninos/background.png" ]
  grep -qx 'desktop-color: "#000000"' "$t"
  grep -qx 'title-text: ""' "$t"
  sed -n '/+ progress_bar/,/}/p' "$t" | grep -qx ' *fg_color = "#e3141f"'
  # wide enough for "Advanced options for RoninOS GNU/Linux" and another system's name
  w=$(sed -n '/+ boot_menu/,/}/s/^ *width = //p' "$t"); [ "$w" -ge 480 ]
  # the text menu, when the picture cannot load, is not blue either
  # (Debian's 05_debian_theme writes cyan/blue; 06 comes after it)
  out=$(sh "$x/etc/grub.d/06_roninos_colours")
  echo "$out" | grep -qx 'set menu_color_normal=light-gray/black'
  echo "$out" | grep -qx 'set menu_color_highlight=white/red'
  [ -x "$x/etc/grub.d/06_roninos_colours" ]
}

@test "with Secure Boot on, the installed system's boot menu says to turn it off, in place of entries that fail (audit 21 Dec)" {
  command -v grub-script-check >/dev/null || { apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends grub-common >/dev/null 2>&1; }
  run tools/build-package.sh packages/roninos-branding --out "$OUT"
  [ "$status" -eq 0 ]
  x=$(mktemp -d); dpkg-deb -x "$(ls "$OUT"/roninos-branding_*_all.deb)" "$x"
  [ -x "$x/etc/grub.d/01_roninos_secure_boot" ]
  sb="$x/usr/share/roninos/grub/secure-boot.cfg"
  cmp "$sb" packages/roninos-branding/files/grub/secure-boot.cfg
  # grub-mkconfig runs the scripts in /etc/grub.d in order and update-grub checks the result. Right
  # after 00_header, with Secure Boot on (GRUB sets shim_lock=y), the notice's menu opens and opens
  # again after Esc: nothing after it runs (Debian's entries, 05_roninos_bootcheck's boot mark).
  # Debian's 10_linux defines functions, which GRUB refuses inside an if: the notice cannot wrap them.
  w=$(mktemp -d)
  # the PC's other systems stay in the notice's menu, after its entries: what 30_os-prober offers
  printf '#!/bin/sh\nprintf %s\n' "'menuentry \"Windows Boot Manager (on /dev/vda1)\" {\n\tchainloader /EFI/Microsoft/Boot/bootmgfw.efi\n}\n'" > "$w/30_os-prober"
  chmod +x "$w/30_os-prober"
  export RONINOS_GRUB_OS_PROBER="$w/30_os-prober"
  { RONINOS_GRUB_SECURE_BOOT_CFG="$sb" RONINOS_GRUB_DIR="$w" sh "$x/etc/grub.d/01_roninos_secure_boot"
    printf 'function gfxmode {\n\tset gfxpayload="${1}"\n}\nmenuentry "RoninOS" {\n\tgfxmode keep\n\tlinux /vmlinuz\n}\n'; } > "$w/grub.cfg"
  grub-script-check "$w/grub.cfg"
  grub-script-check "$w/roninos-secure-boot.cfg"
  cmp <(head -n "$(wc -l < "$sb")" "$w/roninos-secure-boot.cfg") "$sb"
  [ "$(tail -n 3 "$w/roninos-secure-boot.cfg" | head -n 1)" = 'menuentry "Windows Boot Manager (on /dev/vda1)" {' ] || { cat "$w/roninos-secure-boot.cfg"; false; }
  # no os-prober (removed): the notice alone
  RONINOS_GRUB_OS_PROBER=/nonexistent RONINOS_GRUB_SECURE_BOOT_CFG="$sb" RONINOS_GRUB_DIR="$w" sh "$x/etc/grub.d/01_roninos_secure_boot" >/dev/null
  cmp "$w/roninos-secure-boot.cfg" "$sb"
  [ "$(sed -n 1,5p "$w/grub.cfg")" = "$(printf '%s\n' 'if [ "$shim_lock" = y ]; then' \
    '	while [ -f "$prefix/roninos-secure-boot.cfg" ]; do' '		configfile "$prefix/roninos-secure-boot.cfg"' '	done' 'fi')" ] || { cat "$w/grub.cfg"; false; }
  # without the notice (roninos-branding installed) update-grub fails, rather than writing a menu whose
  # entries fail at the next start
  mkdir -p "$w/bin"; printf '#!/bin/sh\nprintf %%s "$DPKG_STATUS"\n' > "$w/bin/dpkg-query"; chmod +x "$w/bin/dpkg-query"
  ! PATH="$w/bin:$PATH" DPKG_STATUS=installed RONINOS_GRUB_SECURE_BOOT_CFG=/nonexistent RONINOS_GRUB_DIR="$w" sh "$x/etc/grub.d/01_roninos_secure_boot" >/dev/null 2>&1 || false
  # roninos-branding removed, not purged (this conffile stays): no error, nothing written
  rm "$w/roninos-secure-boot.cfg"
  run env PATH="$w/bin:$PATH" DPKG_STATUS=config-files RONINOS_GRUB_SECURE_BOOT_CFG=/nonexistent RONINOS_GRUB_DIR="$w" sh "$x/etc/grub.d/01_roninos_secure_boot"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ ! -e "$w/roninos-secure-boot.cfg" ]
  [ ! -e "$x/etc/grub.d/99_roninos_secure_boot" ]
}

@test "the Secure Boot notice: its three entries, keys that do what it says, only commands Debian's signed GRUB has (audit 21 Dec)" {
  command -v grub-script-check >/dev/null || { apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends grub-common >/dev/null 2>&1; }
  sb=packages/roninos-branding/files/grub/secure-boot.cfg
  grub-script-check "$sb"
  grep -qx 'menuentry "Secure Boot is on. Turn it off to start RoninOS." {' "$sb"
  grep -qE '^[[:space:]]*menuentry "Restart into your PC'"'"'s settings \(BIOS or UEFI\)" \{$' "$sb"
  grep -qx 'menuentry "Turn off the PC" {' "$sb"
  # sleep --interruptible stops on Esc (or F4, or Shift held), not on any key: the screen says Esc
  # (the first notice said "any key", and Enter and the arrows did nothing)
  grep -q '"  Press Esc to go back to the menu."' "$sb"
  ! grep -vE '^[[:space:]]*#' "$sb" | grep -qi 'any key' || false
  grep -qE '^[[:space:]]*sleep --interruptible [0-9]+$' "$sb"
  # the menu waits, shows even when RoninOS's own menu is hidden, and starts on the notice
  grep -qx 'set timeout=-1' "$sb"
  grep -qx 'set timeout_style=menu' "$sb"
  grep -qx 'set default=0' "$sb"
  # GRUB's text console: the picture's menu is 240 px wide, too narrow for the notice
  grep -qx 'terminal_output console' "$sb"
  # no menu of its own (configfile): Esc there went back to the entries that fail
  ! grep -vE '^[[:space:]]*#' "$sb" | grep -q 'configfile' || false
  # the firmware's settings only where the firmware can open them; otherwise the steps say how
  grep -q 'fwsetup --is-supported' "$sb"
  grep -qE '^[[:space:]]*fwsetup$' "$sb"
  grep -qE '^[[:space:]]*halt$' "$sb"
  grep -q 'press the key it shows for its settings' "$sb"
  # every command is one Debian's signed GRUB (grubx64.efi, its modules built in) carries
  cmds=$(grep -vE '^[[:space:]]*(#|$|\}|else|fi$)' "$sb" | sed -E 's/^[[:space:]]*//; s/^(if|elif) +//; s/[[:space:]].*//; s/;$//' | sort -u)
  for c in $cmds; do
    case $c in menuentry|echo|set|sleep|fwsetup|halt|terminal_output|'[') ;; *) echo "unexpected command: $c"; false ;; esac
  done
}

@test "the ISO's boot menu: the logo, the menu centred under it, no stock title, a red countdown, not a white bar (owner 17 Dec)" {
  d=$(mktemp -d); g="$d/binary/boot/grub"; mkdir -p "$g/live-theme"
  printf 'set default=0\nset gfxmode=auto\n' > "$g/config.cfg"
  printf 'menuentry "Live system (roninos)" {\n}\n' > "$g/grub.cfg"
  printf 'title-text: "Live Boot Menu with GRUB"\n+ progress_bar {\n fg_color = "#ffffff"\n}\n' > "$g/live-theme/theme.txt"
  (cd "$d" && sh "$OLDPWD/live/config/hooks/normal/0200-boot-menu.hook.binary")
  t="$g/live-theme/theme.txt"
  ! grep -q 'Live Boot Menu' "$t" || false
  ! sed -n '/+ progress_bar/,/}/p' "$t" | grep -q '#ffffff' || false     # no white bar
  grep -qx 'title-text: ""' "$t"
  grep -qx 'desktop-image: "../splash.png"' "$t"
  grep -qx 'desktop-color: "#000000"' "$t"
  grep -qx 'desktop-image-scale-method: "padding"' "$t"
  # the 800x600 picture is centred, its logo ends 25 px above the middle: the menu starts at the middle
  sed -n '/+ boot_menu/,/}/p' "$t" | grep -qx ' *left = 50%-120'
  sed -n '/+ boot_menu/,/}/p' "$t" | grep -qx ' *top = 50%+10'
  sed -n '/+ progress_bar/,/}/p' "$t" | grep -qx ' *fg_color = "#e3141f"'
  grep -q '"Start RoninOS"' "$g/grub.cfg"
}

@test "the ISO's safe graphics entry starts the installer on the text console with the graphics driver off, on every CPU core (audit 18 Dec)" {
  # live-build's fail-safe line had no username= (no desktop started), no nomodeset and nosmp (one core)
  d=$(mktemp -d); g="$d/binary/boot/grub"; mkdir -p "$g"
  printf 'set default=0\nset gfxmode=auto\n' > "$g/config.cfg"
  cat > "$g/grub.cfg" <<'EOF'
source /boot/grub/config.cfg

# Live boot
menuentry "Live system (roninos)" --hotkey=l {
	linux	/live/vmlinuz-7.3.10-roninos boot=live components quiet loglevel=3 splash username=ronin hostname=roninos nohibernate findiso=${iso_path}
	initrd	/live/initrd.img-7.3.10-roninos
}
menuentry "Live system (roninos fail-safe mode)" {
	linux	/live/vmlinuz-7.3.10-roninos boot=live components memtest noapic noapm nodma nomce nosmp nosplash vga=788
	initrd	/live/initrd.img-7.3.10-roninos
}
EOF
  cp "$g/grub.cfg" "$g/loopback.cfg"
  mkdir -p "$d/chroot/usr/share/roninos/grub"; cp packages/roninos-branding/files/grub/secure-boot.cfg "$d/chroot/usr/share/roninos/grub/"
  (cd "$d" && sh "${HOOK:-$OLDPWD/live/config/hooks/normal/0200-boot-menu.hook.binary}")
  for f in "$g/grub.cfg" "$g/loopback.cfg"; do
    safe=$(sed -n '/^menuentry "Start RoninOS (safe graphics)"/,/}/p' "$f" | grep -E '^[[:space:]]*linux[[:space:]]')
    [ "$safe" = "$(printf '\tlinux\t/live/vmlinuz-7.3.10-roninos boot=live components username=ronin hostname=roninos nohibernate findiso=${iso_path} nomodeset roninos.text')" ] || { echo "$f: $safe"; false; }
    # the normal entry is untouched, and so is the initrd line
    grep -qF 'boot=live components quiet loglevel=3 splash username=ronin hostname=roninos nohibernate findiso=${iso_path}' "$f"
    [ "$(grep -c 'initrd	/live/initrd.img-7.3.10-roninos' "$f")" -eq 2 ]
  done
}

@test "with Secure Boot on, the USB stick's boot menu says to turn it off, in place of entries that fail (audit 21 Dec)" {
  command -v grub-script-check >/dev/null || { apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends grub-common >/dev/null 2>&1; }
  d=$(mktemp -d); g="$d/binary/boot/grub"; mkdir -p "$g" "$d/chroot/usr/share/roninos/grub"
  cp packages/roninos-branding/files/grub/secure-boot.cfg "$d/chroot/usr/share/roninos/grub/"
  printf 'set default=0\nset gfxmode=auto\n' > "$g/config.cfg"
  cat > "$g/grub.cfg" <<'EOF'
source /boot/grub/config.cfg

# Live boot
menuentry "Live system (roninos)" --hotkey=l {
	linux	/live/vmlinuz-7.3.10-roninos boot=live components quiet splash
	initrd	/live/initrd.img-7.3.10-roninos
}
submenu 'Utilities...' --hotkey=u {
	menuentry "UEFI Firmware Settings" --hotkey=f {
		fwsetup
	}
}
EOF
  cp "$g/grub.cfg" "$g/loopback.cfg"
  (cd "$d" && sh "$OLDPWD/live/config/hooks/normal/0200-boot-menu.hook.binary")
  # the same notice as the installed system's, from roninos-branding
  cmp "$g/secure-boot.cfg" packages/roninos-branding/files/grub/secure-boot.cfg
  for f in "$g/grub.cfg" "$g/loopback.cfg"; do
    grub-script-check "$f"
    # right after config.cfg: with Secure Boot on, the notice's entries are the only ones
    [ "$(sed -n 2,4p "$f")" = "$(printf 'if [ "$shim_lock" = y ]; then\n\tsource /boot/grub/secure-boot.cfg\nelse')" ] || { cat "$f"; false; }
    [ "$(tail -n 1 "$f")" = fi ]
    grep -q '^menuentry "Start RoninOS"' "$f"
  done
  # without branding's notice the build stops: the stick would show only the entries that fail
  printf 'source /boot/grub/config.cfg\nmenuentry "Live system (roninos)" {\n}\n' > "$g/grub.cfg"; rm -f "$g/loopback.cfg" "$g/secure-boot.cfg"
  rm "$d/chroot/usr/share/roninos/grub/secure-boot.cfg"
  ! (cd "$d" && sh "$OLDPWD/live/config/hooks/normal/0200-boot-menu.hook.binary") 2>/dev/null || false
}

@test "a boot menu without RoninOS's entry stops the ISO's build" {
  # live-build names the entry after the kernel's flavour: with another name the menu kept live-build's
  # titles and a safe graphics entry that starts nothing (run 50914527108)
  d=$(mktemp -d); g="$d/binary/boot/grub"; mkdir -p "$g"
  printf 'set default=0\nset gfxmode=auto\n' > "$g/config.cfg"
  printf 'menuentry "Live system (other)" {\n}\n' > "$g/grub.cfg"
  run bash -c "cd '$d' && sh '$PWD/live/config/hooks/normal/0200-boot-menu.hook.binary'"
  [ "$status" -ne 0 ]
  [[ $output == *'no "Start RoninOS" entry'* ]]
  # the flavour the hook looks for is the one live-build is given
  fl=$(sed -n 's/^ *--linux-flavours \([^ ]*\).*/\1/p' live/auto/config)
  grep -qF "\"Live system ($fl)\"" live/config/hooks/normal/0200-boot-menu.hook.binary
}

@test "the ISO says it is RoninOS, and its boot menu makes no beep (audit 18 Dec)" {
  # live-build left "Debian GNU/Linux 0.1 \"Trixie\" - Snapshot amd64 LIVE Binary" in /.disk/info,
  # and GRUB's "play" beeped at every start from the stick
  d=$(mktemp -d); g="$d/binary/boot/grub"; mkdir -p "$g" "$d/binary/.disk"
  printf 'set default=0\nset gfxmode=auto\ninsmod play\nplay 960 440 1 0 4 440 1\n' > "$g/config.cfg"
  printf 'menuentry "Live system (roninos)" {\n}\n' > "$g/grub.cfg"
  echo 'Debian GNU/Linux 0.1 "Trixie" - Snapshot amd64 LIVE Binary 20261218' > "$d/binary/.disk/info"
  mkdir -p "$d/chroot/usr/lib"; cp packages/roninos-branding/files/os-release "$d/chroot/usr/lib/os-release"
  (cd "$d" && sh "$OLDPWD/live/config/hooks/normal/0200-boot-menu.hook.binary")
  ! grep -q 'play' "$g/config.cfg" || false
  v=$(sed -n 's/^VERSION="\(.*\)"$/\1/p' packages/roninos-branding/files/os-release)
  [ "$(cat "$d/binary/.disk/info")" = "RoninOS $v amd64" ]
}

@test "roninos-desktop installs GNOME's video player, image viewer, audio player and document viewer, and opens files with them" {
  deps=$(sed -n '/^Package: roninos-desktop/,/^Description/p' packages/roninos-desktop/debian/control)
  grep -qw showtime <<<"$deps"
  grep -qw loupe <<<"$deps"
  m=packages/roninos-desktop/files/mimeapps.list
  for t in video/mp4 video/x-matroska video/webm video/quicktime; do grep -qx "$t=org.gnome.Showtime.desktop" "$m"; done
  for t in image/png image/jpeg image/webp image/gif image/svg+xml; do grep -qx "$t=org.gnome.Loupe.desktop" "$m"; done
  # and audio in its audio player (Decibels)
  grep -qw decibels <<<"$deps"
  # and documents in its document viewer (Papers)
  grep -qw papers <<<"$deps"
  for t in application/pdf application/x-cbz image/vnd.djvu; do grep -qx "$t=org.gnome.Papers.desktop" "$m"; done
  # Flatseal, to review and change Flatpak apps' permissions
  grep -qw flatseal <<<"$deps"
  # PeaZip, the archive manager, opens archives
  grep -qw peazip <<<"$deps"
  for t in application/zip application/x-7z-compressed application/vnd.rar application/x-tar application/gzip; do grep -qx "$t=peazip.desktop" "$m"; done
  # GNOME Disks
  grep -qw gnome-disk-utility <<<"$deps"
  for t in audio/mpeg audio/flac audio/ogg audio/x-wav audio/mp4; do grep -qx "$t=org.gnome.Decibels.desktop" "$m"; done
}

@test "roninos-desktop opens terminals through xdg-terminal-exec, GNOME Terminal by default" {
  deps=$(sed -n '/^Package: roninos-desktop/,/^Description/p' packages/roninos-desktop/debian/control)
  grep -qw xdg-terminal-exec <<<"$deps"
  grep -qx 'files/xdg-terminals.list etc/xdg/' packages/roninos-desktop/debian/install
  grep -qx 'org.gnome.Terminal.desktop' packages/roninos-desktop/files/xdg-terminals.list
}

@test "roninos-desktop has what developers and creators need for apps to work at first launch" {
  deps=$(sed -n '/^Package: roninos-desktop/,/^Description/p' packages/roninos-desktop/debian/control)
  # development: git, download tools, C/C++, Python's pip and venv, and the newest Rust, Python, Node and Go
  for p in git curl wget unzip build-essential cmake pkg-config python3-pip python3-venv rustup uv fnm roninos-go; do grep -qw "$p" <<<"$deps"; done
  # video, image and 3D: ffmpeg, OpenCL on AMD and Intel, fonts for every script
  for p in ffmpeg ocl-icd-libopencl1 mesa-opencl-icd clinfo fonts-noto-core fonts-noto-cjk; do grep -qw "$p" <<<"$deps"; done
  # Japanese: Fcitx, Mozc, and what Qt apps and X11's GTK apps reach it through
  for p in fcitx5 fcitx5-mozc fcitx5-frontend-gtk3 fcitx5-frontend-gtk4 fcitx5-frontend-qt5 fcitx5-frontend-qt6; do grep -qE "(^|[ ,])$p(,|\$)" <<<"$deps"; done
  # Mesa's OpenCL driver (rusticl) is on for AMD and Intel (trixie has no intel-opencl-icd)
  grep -qx 'RUSTICL_ENABLE=radeonsi,iris' packages/roninos-desktop/files/environment.d/50-roninos-opencl.conf
  grep -qx 'files/environment.d/50-roninos-opencl.conf usr/lib/environment.d/' packages/roninos-desktop/debian/install
}

@test "the ISO gets every RoninOS package except the Nvidia drivers, which RoninHub installs for the card" {
  d=$(mktemp -d); o=$(mktemp -d)
  touch "$d"/roninos-desktop_1_all.deb "$d"/roninos-nvidia_620_all.deb "$d"/roninos-nvidia-legacy_580_all.deb \
        "$d"/roninos-nvidia-legacy-pin_580_all.deb "$d"/linux-image-7.3.10-roninos_7.3.10-1_amd64.deb \
        "$d"/nvidia-kernel-open-dkms_620.70.10-1+roninos1_amd64.deb
  # each driver's modules for the newest kernel and for the one before it, which is not in the ISO
  k=$(grep -om1 'linux-image-[0-9][^ ]*-roninos' packages/linux-roninos/debian/control); k=${k#linux-image-}
  for m in nvidia nvidia-legacy xone; do touch "$d/roninos-$m-modules_1_amd64.deb" "$d/roninos-$m-modules-${k}_1_amd64.deb" "$d/roninos-$m-modules-7.2.1.1-roninos_1_amd64.deb"; done
  for l in roninos-nvidia roninos-nvidia-legacy; do
    while read -r url sha ver; do case $url in \#*|"") continue ;; esac; touch "$d/${url##*/}"; done < packages/$l/mirror.list
  done
  live/select-debs.sh "$d" "$o"
  ls "$o" | sort > "$o.list"
  grep -qx roninos-desktop_1_all.deb "$o.list"
  grep -qx linux-image-7.3.10-roninos_7.3.10-1_amd64.deb "$o.list"
  ! grep -qE "nvidia|libxnvctrl0|libcuda1" "$o.list" || { cat "$o.list"; false; }
  grep -qx "roninos-xone-modules-${k}_1_amd64.deb" "$o.list"
  ! grep -F 7.2.1.1-roninos "$o.list" || false
  # and the installer's copy of both drivers has their kernel modules, built already, and 620's source is ours
  p=$(mktemp -d); live/nvidia-debs.sh "$d" "$p"
  [ -e "$p"/nvidia-kernel-open-dkms_620.70.10-1+roninos1_amd64.deb ]
  [ -e "$p/roninos-nvidia-modules-${k}_1_amd64.deb" ]
  [ -e "$p/roninos-nvidia-legacy-modules-${k}_1_amd64.deb" ]
  ! ls "$p" | grep -F 7.2.1.1-roninos || false
  ls "$p"/nvidia-driver_580*.deb "$p"/nvidia-driver_620*.deb "$p"/roninos-nvidia-legacy-pin_*.deb
  rm "$d/roninos-nvidia-legacy-modules-${k}_1_amd64.deb"
  run live/nvidia-debs.sh "$d" "$(mktemp -d)"
  [ "$status" -ne 0 ]
  [[ $output == *"roninos-nvidia-legacy-modules"* ]]
  touch "$d/roninos-nvidia-legacy-modules-${k}_1_amd64.deb"
  rm "$d"/nvidia-kernel-open-dkms_*.deb
  run live/nvidia-debs.sh "$d" "$(mktemp -d)"
  [ "$status" -ne 0 ]
  [[ $output == *"nvidia-kernel-open-dkms"* ]]
}

@test "a package named the way Mozilla names it reaches the ISO: live-build takes only <name>_<version>_<arch>.deb" {
  # 2026-12-15: firefox_162.0.1~build1_amd64_<hash>.deb was left out ("firefox is not installable")
  d=$(mktemp -d); o=$(mktemp -d); p=$(mktemp -d)
  for a in amd64 all; do
    mkdir -p "$p/$a/DEBIAN"
    printf 'Package: ff-%s\nVersion: 1:2.0~build1\nArchitecture: %s\nMaintainer: t <t@example.org>\nDescription: t\n' "$a" "$a" > "$p/$a/DEBIAN/control"
    dpkg-deb -b -Zgzip "$p/$a" "$d/ff-${a}_2.0~build1_${a}_9ad28bc7df840f0e8b34ffdcf0d46138.deb" >/dev/null
  done
  live/select-debs.sh "$d" "$o"
  [ "$(ls "$o" | sort | tr '\n' ' ')" = "ff-all_2.0~build1_all.deb ff-amd64_2.0~build1_amd64.deb " ]
}

@test "the ISO leaves out the packages to develop with: nothing in it asks for them, and they bring 200 more" {
  # 22 Dec: hyprland-dev and 21 more put 300 MB on every PC, to copy at install and to update after;
  # and RoninHub's debugging symbols were on it too
  d=$(mktemp -d); o=$(mktemp -d)
  touch "$d"/{hyprland_1_amd64,hyprland-dev_1_amd64,libaquamarine-dev_1_amd64,libhyprutils13_1_amd64,roninhub-dbgsym_1_amd64}.deb
  live/select-debs.sh "$d" "$o"
  [ "$(ls "$o" | sort | tr '\n' ' ')" = "hyprland_1_amd64.deb libhyprutils13_1_amd64.deb " ]
}

@test "the ISO's kernel and libraries are marked as brought by others, so an old one goes when nothing needs it" {
  # 22 Dec: live-build installs RoninOS's packages by name, which marks them all as the person's own
  t=$BATS_TEST_TMPDIR; mkdir -p "$t/bin"
  cat > "$t/bin/dpkg-query" <<'SH'
#!/bin/bash
printf '%s\n' "linux-image-7.3.10.2-roninos kernel" "linux-headers-7.3.10.2-roninos kernel" "linux-image-roninos kernel" "linux-headers-roninos kernel" \
  "roninos-xone-modules-7.3.10.2-roninos kernel" "libhyprutils13 libs" "libnobody1 libs" "hyprland x11" "zed editors"
SH
  # what apt would then take out: a library nothing asks for
  printf '#!/bin/bash\necho "Remv libnobody1 [1]"\n' > "$t/bin/apt-get"
  printf '#!/bin/bash\necho "$*" >> %s/marks\n' "$t" > "$t/bin/apt-mark"
  chmod +x "$t"/bin/*
  PATH="$t/bin:$PATH" sh live/config/hooks/normal/0320-marks.hook.chroot
  cat "$t/marks"
  [ "$(sed -n 1p "$t/marks")" = "auto libhyprutils13 libnobody1 linux-headers-7.3.10.2-roninos linux-image-7.3.10.2-roninos roninos-xone-modules-7.3.10.2-roninos" ]
  # which stays as it was: the image loses nothing
  [ "$(sed -n 2p "$t/marks")" = "manual libnobody1" ]
}

@test "the ISO build uses only tracked files: every RoninOS hook and the live user's package are in git" {
  # 2026-12-11: CI built an ISO without the boot-ready hook and user-setup, which only existed locally
  for h in live/config/hooks/normal/*; do
    [ -L "$h" ] && continue   # links into live-build's own hooks, written by lb config
    git ls-files --error-unmatch "$h" >/dev/null
  done
  git show HEAD:live/config/package-lists/roninos.list.chroot >/dev/null
  grep -qx 'user-setup' live/config/package-lists/roninos.list.chroot
  git ls-files --error-unmatch live/config/package-lists/roninos.list.chroot >/dev/null
}

@test "roninos-desktop has what streamers and musicians need: real-time audio, JACK and ALSA through PipeWire, OBS's virtual camera" {
  # owner 2026-12-11: download OBS and stream, or make music, without problems
  deps=$(sed -n '/^Package: roninos-desktop/,/^Description/p' packages/roninos-desktop/debian/control)
  for p in rtkit pipewire-jack pipewire-alsa v4l2loopback-dkms linux-headers-roninos; do grep -qw "$p" <<<"$deps"; done
  run tools/build-package.sh packages/roninos-desktop --out "$OUT"
  [ "$status" -eq 0 ]
  x=$(mktemp -d); dpkg-deb -x "$(ls "$OUT"/roninos-desktop_*_all.deb)" "$x"
  # JACK programs (Ardour, Bitwig, Reaper...) load PipeWire's libjack
  grep -qx '/usr/lib/x86_64-linux-gnu/pipewire-0.3/jack/' "$x/etc/ld.so.conf.d/pipewire-jack-x86_64-linux-gnu.conf"
  # OBS's virtual camera: the loopback device exists from boot (a Flatpak OBS cannot load the module),
  # loaded by its own service: with Secure Boot on the kernel refuses the
  # module, and that must not fail systemd-modules-load (2026-12-12, VM round)
  [ ! -e "$x/usr/lib/modules-load.d/roninos-v4l2loopback.conf" ]
  grep -q '^ExecStart=/usr/lib/roninos/virtual-camera$' "$x/usr/lib/systemd/system/roninos-virtual-camera.service"
  [ -L "$x/etc/systemd/system/multi-user.target.wants/roninos-virtual-camera.service" ] || dpkg-deb -I "$(ls "$OUT"/roninos-desktop_*_all.deb)" postinst | grep -q 'roninos-virtual-camera.service'
  b=$(mktemp -d); printf '#!/bin/sh\necho "modprobe: ERROR: could not insert v4l2loopback: Key was rejected by service" >&2; exit 1\n' > "$b/modprobe"; chmod +x "$b/modprobe"
  # it says why, and names Secure Boot only when that is on, as what to turn off (audit of PR 85)
  v=$b/sys/firmware/efi/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c; mkdir -p "${v%/*}"
  printf '\006\000\000\000\001' > "$v"
  run env PATH="$b:$PATH" RONINOS_SYSFS="$b/sys" sh "$x/usr/lib/roninos/virtual-camera"
  [ "$status" -eq 0 ]
  [[ $output == *"Key was rejected by service"* ]]; [[ $output == *"Turn Secure Boot off"* ]]
  printf '\006\000\000\000\000' > "$v"
  printf '#!/bin/sh\necho "modprobe: FATAL: Module v4l2loopback not found" >&2; exit 1\n' > "$b/modprobe"
  for s in "$b/sys" "$b/no-uefi"; do
    run env PATH="$b:$PATH" RONINOS_SYSFS="$s" sh "$x/usr/lib/roninos/virtual-camera"
    [ "$status" -eq 0 ]
    [[ $output == *"Module v4l2loopback not found"* ]]; [[ $output != *"Secure Boot"* ]]
  done
  printf '#!/bin/sh\necho "$*" > %s/args\n' "$b" > "$b/modprobe"
  run env PATH="$b:$PATH" sh "$x/usr/lib/roninos/virtual-camera"
  [ "$status" -eq 0 ]; [ "$(cat "$b/args")" = "v4l2loopback" ]
  grep -q '^options v4l2loopback .*exclusive_caps=1' "$x/usr/lib/modprobe.d/roninos-v4l2loopback.conf"
  grep -q 'card_label="OBS Virtual Camera"' "$x/usr/lib/modprobe.d/roninos-v4l2loopback.conf"
}

@test "Broadcom's wl WiFi driver: on the ISO, and loaded at boot only for the cards that need it" {
  # owner 2026-12-14: old Broadcom WiFi cards work out of the box, nothing changes for any other card
  deps=$(sed -n '/^Package: roninos-desktop/,/^Description/p' packages/roninos-desktop/debian/control)
  grep -qw broadcom-sta-dkms <<<"$deps"
  run tools/build-package.sh packages/roninos-desktop --out "$OUT"
  [ "$status" -eq 0 ]
  x=$(mktemp -d); dpkg-deb -x "$(ls "$OUT"/roninos-desktop_*_all.deb)" "$x"
  u="$x/usr/lib/systemd/system/roninos-broadcom-wifi.service"
  grep -qx 'ExecStart=/usr/lib/roninos/broadcom-wifi' "$u"
  # before udev loads drivers, so the free ones wl conflicts with never take the card first
  grep -q '^Before=.*systemd-udev-trigger.service' "$u"; grep -qx 'DefaultDependencies=no' "$u"
  # never after anything that waits for disks: those only show up once udev runs, which waits for this
  # (2026-12-14: After=local-fs.target left every installed system in emergency mode)
  run grep -E '^(After|Requires|Wants)=.*(local-fs|remote-fs|\.mount|\.device|sysinit\.target|basic\.target)' "$u"
  [ "$status" -eq 1 ] || { echo "waits for disks: $output"; false; }
  [ -L "$x/etc/systemd/system/sysinit.target.wants/roninos-broadcom-wifi.service" ] ||
    dpkg-deb -I "$(ls "$OUT"/roninos-desktop_*_all.deb)" postinst | grep -q 'roninos-broadcom-wifi.service'
  w=$(mktemp -d); mkdir -p "$w/sys/bus/pci/devices" "$w/run" "$w/bin"
  printf '# 14e44331 supported by b43\n14e44365\n14e443a0\n' > "$w/ids"
  printf '#!/bin/sh\necho "$*" >> %s/calls\n' "$w" > "$w/bin/modprobe"; chmod +x "$w/bin/modprobe"
  card() { mkdir -p "$w/sys/bus/pci/devices/$1"; echo "$2" > "$w/sys/bus/pci/devices/$1/vendor"; echo "$3" > "$w/sys/bus/pci/devices/$1/device"; }
  go() { run env PATH="$w/bin:$PATH" RONINOS_SYSFS="$w/sys" RONINOS_RUN="$w/run" RONINOS_BCM_IDS="$w/ids" sh "$x/usr/lib/roninos/broadcom-wifi"; }
  # an Intel card and a Broadcom one a free driver handles: nothing happens
  card 0000:00:14.3 0x8086 0x4365; card 0000:02:00.0 0x14e4 0x4331
  go
  [ "$status" -eq 0 ]; [ ! -e "$w/calls" ]; [ ! -e "$w/run/modprobe.d/roninos-broadcom-wifi.conf" ]
  # a card that needs wl: the free drivers stay away and wl loads
  card 0000:03:00.0 0x14e4 0x4365
  go
  [ "$status" -eq 0 ]
  for m in b43 b43legacy b44 bcma brcm80211 brcmsmac ssb; do grep -qx "blacklist $m" "$w/run/modprobe.d/roninos-broadcom-wifi.conf"; done
  [ "$(tail -n 1 "$w/calls")" = "wl" ]
  grep -qx -- '-r -q b43 b43legacy b44 brcmsmac bcma ssb' "$w/calls"
  [ ! -e "$w/run/roninos/broadcom-wifi.failed" ]
  # wl refused (Secure Boot on): the free drivers are let back, the boot goes on,
  # and the person is told why when they log in, not only in the journal (audit 2026-12-15)
  rm "$w/calls"
  printf '#!/bin/sh\necho "$*" >> %s/calls\n[ "$1" = wl ] && { echo "modprobe: ERROR: could not insert wl: $(cat %s/why)" >&2; exit 1; }\nexit 0\n' "$w" "$w" > "$w/bin/modprobe"
  printf '#!/bin/sh\nexit $(cat %s/built)\n' "$w" > "$w/bin/modinfo"; chmod +x "$w/bin/modinfo"
  sb() { mkdir -p "$w/sys/firmware/efi/efivars"; printf '\006\000\000\000'"\\00$1" > "$w/sys/firmware/efi/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c"; }
  echo "Key was rejected by service" > "$w/why"; echo 0 > "$w/built"; sb 1
  go
  [ "$status" -eq 0 ]
  [ ! -e "$w/run/modprobe.d/roninos-broadcom-wifi.conf" ]
  grep -q "Secure Boot" "$w/run/roninos/broadcom-wifi.failed"; [[ $output == *"Secure Boot"* ]]
  # Secure Boot off: the real reason, never Secure Boot
  sb 0; echo "Exec format error" > "$w/why"
  go
  [ "$status" -eq 0 ]
  ! grep -q "Secure Boot" "$w/run/roninos/broadcom-wifi.failed" || false
  grep -q "Exec format error" "$w/run/roninos/broadcom-wifi.failed"
  # not built for the running kernel (a DKMS build failed): said so, with how to build it again
  echo 1 > "$w/built"
  go
  [ "$status" -eq 0 ]
  grep -q "not built for this kernel" "$w/run/roninos/broadcom-wifi.failed"; grep -q "sudo dkms autoinstall" "$w/run/roninos/broadcom-wifi.failed"
  # the notice at login shows it; with nothing to say it says nothing
  n="$x/usr/lib/roninos/broadcom-wifi-notice"
  printf '#!/bin/sh\nprintf "%%s|" "$@" > %s/notified\n' "$w" > "$w/bin/notify-send"; chmod +x "$w/bin/notify-send"
  run env PATH="$w/bin:$PATH" RONINOS_RUN="$w/run" sh "$n"
  [ "$status" -eq 0 ]; grep -q "not built for this kernel" "$w/notified"
  rm "$w/notified" "$w/run/roninos/broadcom-wifi.failed"
  run env PATH="$w/bin:$PATH" RONINOS_RUN="$w/run" sh "$n"
  [ "$status" -eq 0 ]; [ ! -e "$w/notified" ]
  # review 2026-12-15: it ran before the shell's notification service was up, and was lost
  printf '#!/bin/sh\necho try >> %s/tries\n[ "$(wc -l < %s/tries)" -ge 3 ] || exit 1\nprintf "%%s|" "$@" > %s/notified\n' "$w" "$w" "$w" > "$w/bin/notify-send"
  echo "Secure Boot refused it" > "$w/run/roninos/broadcom-wifi.failed"
  run env PATH="$w/bin:$PATH" RONINOS_RUN="$w/run" RONINOS_NOTICE_WAIT=0 sh "$n"
  [ "$status" -eq 0 ]; [ "$(wc -l < "$w/tries")" -eq 3 ]; grep -q "Secure Boot refused it" "$w/notified"
  printf '#!/bin/sh\nexit 1\n' > "$w/bin/notify-send"
  run env PATH="$w/bin:$PATH" RONINOS_RUN="$w/run" RONINOS_NOTICE_WAIT=0 RONINOS_NOTICE_TRIES=3 sh "$n"
  [ "$status" -eq 1 ]
  grep -qx 'After=graphical-session.target dms.service' "$x/usr/lib/systemd/user/roninos-broadcom-wifi-notice.service"
  [ -L "$x/usr/lib/systemd/user/graphical-session.target.wants/roninos-broadcom-wifi-notice.service" ]
  grep -qx 'ExecStart=/usr/lib/roninos/broadcom-wifi-notice' "$x/usr/lib/systemd/user/roninos-broadcom-wifi-notice.service"
  grep -qw libnotify-bin <<<"$deps"
  # the package that builds wl keeps it from loading by itself: its id table matches every WiFi card
  run tools/build-package.sh packages/broadcom-sta --out "$OUT"
  [ "$status" -eq 0 ] || { echo "$output" | tail -n 30; false; }
  [ "$(ls "$OUT" | grep -c '^broadcom-sta')" -eq 1 ]
  b=$(mktemp -d); dpkg-deb -x "$(ls "$OUT"/broadcom-sta-dkms_*_amd64.deb)" "$b"
  [ "$(grep -v '^#' "$b/etc/modprobe.d/broadcom-sta-dkms.conf")" = "blacklist wl" ]
  grep -qx '14e44365' "$b/usr/share/broadcom-sta/broadcom-sta.ids"
  ls "$b"/usr/src/broadcom-sta-*/lib/wlc_hybrid.o_amd64 >/dev/null
}

@test "logging in unlocks the keyring: greetd's PAM file gets gnome-keyring's lines once, as newer greetd ships them" {
  # audit 2026-12-15: trixie-backports' greetd PAM file has only the common-* includes
  k=packages/roninos-desktop/files/libexec/keyring-pam
  w=$(mktemp -d)
  printf '#%%PAM-1.0\n@include common-auth\n@include common-account\n@include common-session\n' > "$w/greetd"
  RONINOS_PAM_GREETD="$w/greetd" sh "$k"
  cat "$w/greetd"
  [ "$(grep -c pam_gnome_keyring "$w/greetd")" -eq 2 ]
  # auth after common-auth (it needs the password), session after common-session
  [ "$(grep -n 'auth.*pam_gnome_keyring' "$w/greetd" | cut -d: -f1)" -gt "$(grep -n 'common-auth' "$w/greetd" | cut -d: -f1)" ]
  grep -qE '^-session[[:space:]]+optional[[:space:]]+pam_gnome_keyring\.so[[:space:]]+auto_start$' "$w/greetd"
  cp "$w/greetd" "$w/once"; RONINOS_PAM_GREETD="$w/greetd" sh "$k"; cmp "$w/greetd" "$w/once"     # twice: no change
  # a file that has them already (newer greetd) and no file at all: nothing happens
  printf '@include login\n-auth optional pam_gnome_keyring.so\n-session optional pam_gnome_keyring.so auto_start\n' > "$w/new"
  cp "$w/new" "$w/new.1"; RONINOS_PAM_GREETD="$w/new" sh "$k"; cmp "$w/new" "$w/new.1"
  RONINOS_PAM_GREETD="$w/none" sh "$k"; [ ! -e "$w/none" ]
  grep -q '/usr/lib/roninos/keyring-pam' packages/roninos-desktop/debian/postinst
  grep -q 'files/libexec/keyring-pam usr/lib/roninos/' packages/roninos-desktop/debian/install
}

@test "a pinned Debian file the pool no longer has comes from snapshot.debian.org (package, source, upstream tarball)" {
  [ -z "${OFFLINE:-}" ] || skip "needs the network"
  for f in hello_2.10-4_amd64.deb hello_2.9-2.dsc hello_2.9.orig.tar.gz; do
    run curl -fsS -o /dev/null "http://deb.debian.org/debian/pool/main/h/hello/$f"
    [ "$status" -ne 0 ]                     # really gone from the pool
    run tools/fetch-pinned "http://deb.debian.org/debian/pool/main/h/hello/$f" "$OUT/$f"
    [ "$status" -eq 0 ]; [[ "$output" == *"snapshot.debian.org"* ]]
  done
  dpkg-deb -f "$OUT/hello_2.10-4_amd64.deb" Version | grep -qx 2.10-4
  grep -qx 'Version: 2.9-2' "$OUT/hello_2.9-2.dsc"
  # the tarball is the one the .dsc names
  sum=$(sha256sum "$OUT/hello_2.9.orig.tar.gz" | cut -d' ' -f1)
  grep -q "$sum .* hello_2.9.orig.tar.gz" "$OUT/hello_2.9-2.dsc" || grep -q "$(md5sum "$OUT/hello_2.9.orig.tar.gz" | cut -d' ' -f1) .* hello_2.9.orig.tar.gz" "$OUT/hello_2.9-2.dsc"
}

@test "a pinned package whose version is not its source's (signed kernel, gcc-defaults) also comes from snapshot.debian.org" {
  [ -z "${OFFLINE:-}" ] || skip "needs the network"
  # linux-image-*_7.3.4-1~bpo13+1 comes from linux-signed-amd64 7.3.4+1~bpo13+1; cpp 13.1.0-3 from gcc-defaults 1.206
  f=cpp_13.1.0-3_amd64.deb
  run curl -fsS -o /dev/null "http://deb.debian.org/debian/pool/main/g/gcc-defaults/$f"
  [ "$status" -ne 0 ]
  run tools/fetch-pinned "http://deb.debian.org/debian/pool/main/g/gcc-defaults/$f" "$OUT/$f"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [[ "$output" == *"snapshot.debian.org"* ]]
  [ "$(dpkg-deb -f "$OUT/$f" Package Version)" = $'Package: cpp\nVersion: 4:13.1.0-3' ]
}

@test "fetch-pinned takes a file that is still there straight from its address, and fails cleanly on a name nobody has" {
  [ -z "${OFFLINE:-}" ] || skip "needs the network"
  run tools/fetch-pinned "http://deb.debian.org/debian/pool/main/h/hello/hello_2.10-3.dsc" "$OUT/a.dsc"
  [ "$status" -eq 0 ]; [[ "$output" != *snapshot* ]]
  run tools/fetch-pinned "http://deb.debian.org/debian/pool/main/h/hello/hello_9.99-1.dsc" "$OUT/b.dsc"
  [ "$status" -ne 0 ]; [ ! -e "$OUT/b.dsc" ]
  run tools/fetch-pinned "https://example.invalid/x.deb" "$OUT/c.deb"     # not Debian's pool: no second place to look
  [ "$status" -ne 0 ]
}

@test "fetch-pinned takes RoninOS's own copy when the upstream site does not answer, and only one that matches its sha256" {
  c=$(mktemp -d); printf 'upstream tarball\n' > "$c/src"; sum=$(sha256sum < "$c/src" | cut -d' ' -f1)
  cp "$c/src" "$c/$sum"
  UPSTREAM_COPIES="file://$c" run tools/fetch-pinned "https://example.invalid/1.1.tar.gz" "$OUT/a.tar.gz" "$sum"
  echo "$output"; [ "$status" -eq 0 ]
  cmp "$OUT/a.tar.gz" "$c/src"
  [[ $output == *"RoninOS's copy"* ]]
  # a copy that is not the pinned file is refused, and nothing is left behind
  printf 'something else\n' > "$c/$sum"
  UPSTREAM_COPIES="file://$c" run tools/fetch-pinned "https://example.invalid/1.1.tar.gz" "$OUT/b.tar.gz" "$sum"
  [ "$status" -ne 0 ]; [ ! -e "$OUT/b.tar.gz" ]
  # a site that answers with another file than the pinned one: the copy stands in (audit 2026-12-16)
  cp "$c/src" "$c/$sum"
  s=$(mktemp -d); printf 'something replaced upstream\n' > "$s/1.1.tar.gz"
  UPSTREAM_COPIES="file://$c" run tools/fetch-pinned "file://$s/1.1.tar.gz" "$OUT/d.tar.gz" "$sum"
  echo "$output"; [ "$status" -eq 0 ]
  cmp "$OUT/d.tar.gz" "$c/src"
  [[ $output == *"is not the pinned file, taken from RoninOS's copy"* ]]
  # and with no copy either, the caller still sees the mismatch, never "not found"
  UPSTREAM_COPIES="file://$s/none" run tools/fetch-pinned "file://$s/1.1.tar.gz" "$OUT/e.tar.gz" "$sum"
  [ "$status" -eq 0 ]; cmp "$OUT/e.tar.gz" "$s/1.1.tar.gz"
  ! echo "$sum  $OUT/e.tar.gz" | sha256sum -c --quiet - 2>/dev/null || false
  # without a sha256 there is nothing to check a copy against: no second place to look
  cp "$c/src" "$c/$sum"
  UPSTREAM_COPIES="file://$c" run tools/fetch-pinned "https://example.invalid/1.1.tar.gz" "$OUT/c.tar.gz"
  [ "$status" -ne 0 ]; [ ! -e "$OUT/c.tar.gz" ]
}

@test "every download of a pinned upstream file passes its sha256, so the copy can stand in" {
  grep -q 'fetch-pinned" "$b" "$work/orig" "$c"' tools/build-package.sh
  grep -q 'fetch-pinned" "$url" "$f" "$sum"' tools/build-package.sh
}

@test "a negated check in a test can fail: bats ignores '! cmd' except as a test's last line" {
  # audit 2026-12-13: nvidia.bats checked '! grep' mid-test, which could never fail
  run grep -nE '^\s*! ' tests/*.bats
  bad=$(grep -vE '\|\|' <<<"$output" || true)
  [ -z "$bad" ] || { echo "add '|| false':"; echo "$bad"; false; }
  # second audit of main 2026-12-16: nor does it fail a test on the first check of 'check && check'
  # (nvidia.bats: [ -n "$old" ] && [ ... ]); write them as two lines, or one [[ a && b ]]
  run grep -nE '^\s*(\[\[?|test)\s.*\]\]?\s*&&\s*(\[\[?\s|test\s|grep\s|cmp\s|diff\s|!\s)' tests/*.bats
  bad=$(grep -vE '\|\|' <<<"$output" || true)
  [ -z "$bad" ] || { echo "one check per line:"; echo "$bad"; false; }
}

# audit 2026-12-16 (sixth): RoninHub's helper changes and checks the NVIDIA driver (rules.cpp,
# service.cpp, and nvidia.bats tests it through the helper), so a pull request that changes RoninHub
# runs nvidia.bats too.
@test "a pull request that changes RoninHub also runs the Nvidia driver tests" {
  paths=$(sed -n 's/^ *paths="\(.*\)"$/\1/p' .github/workflows/ci.yml)
  echo "$paths"
  [[ " $paths " == *" tests/nvidia.bats "* ]]
  [[ " $paths " == *" packages/roninhub "* ]]
  # and the kernel both drivers are built for (review of 22 Dec)
  for p in kernel tools/kernel tools/base-image packages/linux-roninos; do [[ " $paths " == *" $p "* ]] || { echo "$p"; false; }; done
}

# 16 Dec: Debian's backports published cmake 4.4.5-1~bpo13+1 depending on procps only; installed as
# a build dependency it could not start (libarchive.so.13, libcurl.so.4... not there) and every
# package built with cmake failed. A version refused here is never installed to build; apt takes
# the next best one, and a fixed upload is taken again as soon as it comes.
@test "a broken backports version is never installed to build a package" {
  f=tools/build/refused-backports
  grep -qx 'Package: cmake cmake-data' "$f"
  grep -qx 'Pin: version 4.4.5-1~bpo13+1' "$f"
  grep -qx 'Pin-Priority: -1' "$f"
  # apt reads it without a complaint
  run apt-cache -o Dir::Etc::Preferences="$PWD/$f" policy cmake
  [ "$status" -eq 0 ]
  [[ $output != *E:* && $output != *W:* ]]
  # build-package puts it in place before any build dependency is installed
  n_ref=$(grep -n 'refused-backports' tools/build-package.sh | head -n1 | cut -d: -f1)
  n_dep=$(grep -n 'mk-build-deps -i' tools/build-package.sh | cut -d: -f1)
  [ -n "$n_ref" ]
  [ "$n_ref" -lt "$n_dep" ]
}

nvgl() { # <driver version or ""> <installed apps> → the flatpak calls the helper made
  n=$(mktemp -d); mkdir -p "$n/bin"
  [ -n "$1" ] && echo "$1" > "$n/version"
  cat > "$n/bin/flatpak" <<SH
#!/bin/sh
echo "flatpak \$*" >> "$n/calls"
case "\$*" in
  *"list --system --app"*) printf '%s' "$2" ;;
  *"info --system"*) exit 1 ;;
esac
SH
  chmod +x "$n/bin/flatpak"
  PATH="$n/bin:$PATH" RONINOS_NVIDIA_VERSION="$n/version" "$3" >/dev/null 2>&1; echo "rc=$?"
  grep -v -e 'list --system' -e 'info --system' "$n/calls" 2>/dev/null || true
}

@test "Flatpak games (Steam from Flathub) get the Nvidia driver's own graphics libraries at once after a driver change" {
  # Bazzite's workaround for flatpak issue 3907: Flatpak fetches the matching GL.nvidia only on its
  # next update, so a new driver left Steam on software rendering until then
  for p in roninos-nvidia roninos-nvidia-legacy; do
    h=packages/$p/files/flatpak-nvidia-gl
    [ "$(nvgl 620.70.10 org.example.Game "$h")" = "$(printf 'rc=0\nflatpak install --system -y --noninteractive flathub org.freedesktop.Platform.GL.nvidia-620-70-10//1.4 org.freedesktop.Platform.GL32.nvidia-620-70-10//1.4')" ]
    [ "$(nvgl 620.70.10 "" "$h")" = "rc=0" ]           # no apps: nothing to fetch
    [ "$(nvgl "" org.example.Game "$h")" = "rc=0" ]    # the driver is not loaded: nothing
    # two minutes after boot, at idle priority, with a time limit: never in the way of the boot,
    # and no wait for the network on every start (review 17 Dec)
    grep -qx 'OnBootSec=2min' packages/$p/debian/$p.roninos-flatpak-nvidia-gl.timer
    grep -qx 'TimeoutStartSec=15min' packages/$p/debian/$p.roninos-flatpak-nvidia-gl.service
    grep -qx 'IOSchedulingClass=idle' packages/$p/debian/$p.roninos-flatpak-nvidia-gl.service
    ! grep -q 'network-online' packages/$p/debian/$p.roninos-flatpak-nvidia-gl.service || false
    ! grep -q '^\[Install\]' packages/$p/debian/$p.roninos-flatpak-nvidia-gl.service || false
    grep -q 'dh_installsystemd --name=roninos-flatpak-nvidia-gl --no-start' packages/$p/debian/rules
    cat packages/$p/debian/*install | grep -q 'files/flatpak-nvidia-gl usr/lib/roninos/'
  done
}
