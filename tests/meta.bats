#!/usr/bin/env bats
# Mirrored upstream packages and the roninos-desktop meta package.

@test "mirror.sh refuses a .deb whose sha256 does not match" {
  src=$(mktemp -d); echo junk > "$src/x_1_amd64.deb"; out=$(mktemp -d)
  printf '[mirror.x]\nversion = "1"\nurl = "file://%s/x_1_amd64.deb"\nsha256 = "%064d"\n' "$src" 0 > "$out/versions.toml"
  VERSIONS_FILE="$out/versions.toml" run tools/mirror.sh --out "$out/debs"
  [ "$status" -ne 0 ]
  [[ "$output" == *"checksum mismatch for x"* ]]
  [ ! -e "$out/debs/x_1_amd64.deb" ]
}

@test "mirror.sh copies a verified .deb unchanged" {
  src=$(mktemp -d); echo payload > "$src/x_1_amd64.deb"; out=$(mktemp -d)
  sum=$(sha256sum "$src/x_1_amd64.deb" | cut -d' ' -f1)
  printf '[mirror.x]\nversion = "1"\nurl = "file://%s/x_1_amd64.deb"\nsha256 = "%s"\n' "$src" "$sum" > "$out/versions.toml"
  VERSIONS_FILE="$out/versions.toml" run tools/mirror.sh --out "$out/debs"
  [ "$status" -eq 0 ]
  cmp "$src/x_1_amd64.deb" "$out/debs/x_1_amd64.deb"
}

@test "mirror.sh copies every .deb of a [mirrorset.*] list, each checked against its sha256" {
  src=$(mktemp -d); out=$(mktemp -d); echo a > "$src/a_1_amd64.deb"; echo b > "$src/b_1_i386.deb"
  for f in a_1_amd64 b_1_i386; do printf '%s %s\n' "file://$src/$f.deb" "$(sha256sum "$src/$f.deb" | cut -d' ' -f1)"; done > "$out/set.list"
  printf '[mirrorset.s]\nversion = "1"\nlist = "%s/set.list"\n' "$out" > "$out/versions.toml"
  VERSIONS_FILE="$out/versions.toml" run tools/mirror.sh --out "$out/debs"
  [ "$status" -eq 0 ]
  cmp "$src/a_1_amd64.deb" "$out/debs/a_1_amd64.deb"; cmp "$src/b_1_i386.deb" "$out/debs/b_1_i386.deb"
  echo changed > "$src/b_1_i386.deb"; rm -rf "$out/debs"
  VERSIONS_FILE="$out/versions.toml" run tools/mirror.sh --out "$out/debs"
  [ "$status" -ne 0 ]; [[ "$output" == *"checksum mismatch for s"* ]]
}

@test "mirror.sh: a pinned .deb nobody has any more stops a build, but the daily check's first build goes on without it" {
  src=$(mktemp -d); out=$(mktemp -d); echo a > "$src/a_1_amd64.deb"
  { printf '%s %s\n' "file://$src/a_1_amd64.deb" "$(sha256sum "$src/a_1_amd64.deb" | cut -d' ' -f1)"
    printf '%s %064d\n' "file://$src/gone_1_amd64.deb" 0; } > "$out/set.list"
  printf '[mirrorset.s]\nversion = "1"\nlist = "%s/set.list"\n' "$out" > "$out/versions.toml"
  VERSIONS_FILE="$out/versions.toml" run tools/mirror.sh --out "$out/debs"
  [ "$status" -ne 0 ]; [[ "$output" == *"cannot download"*gone_1_amd64.deb* ]]
  rm -rf "$out/debs"
  MIRROR_MISSING_OK=1 VERSIONS_FILE="$out/versions.toml" run tools/mirror.sh --out "$out/debs"
  [ "$status" -eq 0 ]; [[ "$output" == *"skipped"*gone_1_amd64.deb* ]]
  cmp "$src/a_1_amd64.deb" "$out/debs/a_1_amd64.deb"
  # a file that is there but is not the pinned one is never let through
  echo changed > "$src/a_1_amd64.deb"; rm -rf "$out/debs"
  MIRROR_MISSING_OK=1 VERSIONS_FILE="$out/versions.toml" run tools/mirror.sh --out "$out/debs"
  [ "$status" -ne 0 ]; [[ "$output" == *"checksum mismatch for s"* ]]
}

@test "the daily check looks for newer versions even when a pinned file is gone (the new version is the fix)" {
  grep -qE '^ +run: MIRROR_MISSING_OK=1 tools/build-all.sh' .github/workflows/watch.yml
  ! grep -rn 'MIRROR_MISSING_OK' .github/workflows --include='*.yml' | grep -v 'watch.yml' || false
}

@test "apps start dark for every user: GTK through dconf, Qt through the KDE platform theme" {
  P=packages/roninos-desktop
  grep -qx "color-scheme='prefer-dark'" $P/files/dconf/20-roninos-dark
  grep -qx "gtk-theme='adw-gtk3-dark'" $P/files/dconf/20-roninos-dark
  grep -qx 'files/dconf/20-roninos-dark etc/dconf/db/local.d/' $P/debian/install
  grep -qx 'Theme=Hatter-kde-dark' $P/files/kdeglobals
  grep -qx "cursor-theme='Bibata-Modern-Classic'" $P/files/dconf/20-roninos-dark
  grep -qx 'ColorScheme=BreezeDark' $P/files/kdeglobals
  grep -qx 'files/kdeglobals etc/xdg/' $P/debian/install
  # without it Qt reads neither file, and the shell finds no icon theme (checkerboard icons)
  grep -qE '(^|[ ,])plasma-integration(,|$)' $P/debian/control
}

# The rest needs every built package: DEBS=<dir>, run as root in the build container.
repo_setup() {
  [ -n "${DEBS:-}" ] || skip "set DEBS to a directory of built packages"
  R=$(mktemp -d); chmod 755 "$R"; cp "$DEBS"/*.deb "$R"/
  (cd "$R" && dpkg-scanpackages --multiversion . /dev/null > Packages 2>/dev/null)
  echo "deb [trusted=yes] file:$R ./" > /etc/apt/sources.list.d/roninos-test.list
  # firmware and microcode live in non-free-firmware
  sed -i 's/^Components: main$/Components: main contrib non-free non-free-firmware/' /etc/apt/sources.list.d/debian.sources
  apt-get update -qq
  # roninos-branding needs plymouth for the boot splash, so apt installs it with its dependencies
  DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends roninos-branding >/dev/null
}

@test "installing roninos-desktop removes and downgrades nothing" {
  repo_setup
  run apt-get -s install roninos-desktop
  [ "$status" -eq 0 ] || { grep -v '^W: Symlinking' <<<"$output" | tail -n 25; false; }
  ! grep -q '^Remv' <<<"$output" || false
  # "Inst pkg [old] (new ...)": a downgrade has new < old
  while read -r pkg old new; do
    if dpkg --compare-versions "$new" lt "$old"; then echo "downgrade: $pkg $old -> $new"; return 1; fi
  done < <(sed -nE 's/^Inst ([^ ]+) \[([^]]+)\] \(([^ ]+) .*/\1 \2 \3/p' <<<"$output")
}

@test "the desktop stack comes from backports or RoninOS rebuilds of sid, the rest from trixie" {
  repo_setup
  cand() { apt-cache policy "$1" | awk '/Candidate:/{print $2}'; }
  # the kernel is RoninOS's own (kernel/kernel.toml), from the RoninOS repository
  [ "$(cand linux-image-roninos)" = "$(dpkg-parsechangelog -l packages/linux-roninos/debian/changelog -S Version)" ]
  for p in mesa-vulkan-drivers; do
    [[ $(cand "$p") == *~bpo13* ]] || { echo "$p candidate $(cand "$p") is not from backports"; return 1; }
  done
  for p in hyprland libinput10 liblua5.5-0 quickshell; do   # quickshell 0.3.2 for Hyprland 0.57
    [[ $(cand "$p") == *~roninos13* ]] || { echo "$p candidate $(cand "$p") is not the RoninOS rebuild"; return 1; }
  done
  # the splash with our fix (the owner's RTX 3080 lost its signal with Debian's), over the one Debian has
  for p in plymouth libplymouth5 plymouth-label plymouth-themes; do
    [[ $(cand "$p") == *+roninos13* ]] || { echo "$p candidate $(cand "$p") is not RoninOS's"; return 1; }
  done
  [[ $(cand coreutils) != *~bpo* ]]
  [[ $(cand kitty) != *~bpo* ]]
  [ "$(apt-cache policy dms | awk '/Candidate/{print $2}')" != "(none)" ]
}

@test "what RoninOS takes from backports comes only from the RoninOS repository, never straight from Debian" {
  # a new kernel, Mesa, firmware, ... reaches people only after the daily check tested RoninOS with it
  repo_setup
  f=packages/roninos-branding/files/preferences.d/roninos
  grep -q '^# BEGIN gate' "$f"
  # the gate names every package of the list, and each one's candidate is the list's version
  n=0
  while read -r url sha ver; do
    file=${url##*/}; name=${file%%_*}; arch=${file%.deb}; arch=${arch##*_}
    [ "$arch" = i386 ] && continue
    for p in mesa-vulkan-drivers libgl1-mesa-dri firmware-amd-graphics libwayland-client0; do
      [ "$name" = "$p" ] || continue
      c=$(apt-cache policy "$p" | awk '/Candidate:/{print $2}')
      [ "$c" = "$ver" ] || { echo "$p candidate $c, list $ver"; return 1; }
      n=$((n+1))
    done
  done < <(grep -v '^#' mirror/backports.list)
  [ "$n" -eq 4 ]
  # Debian's own copies are pinned out
  sed -n '/^# BEGIN gate/,/^# END gate/p' "$f" | grep -qx 'Pin: release o=Debian Backports'
  sed -n '/^# BEGIN gate/,/^# END gate/p' "$f" | grep -qx 'Pin-Priority: -1'
}

@test "every development package the backports gate pins is served, so it can be installed" {
  # audit 2026-12-13: libhyprtoolkit-dev, libxkbcommon-x11-dev and libwayland-egl-backend-dev were
  # pinned to a version only RoninOS's repository may give, and it did not have them.
  # Not served on purpose: the kernel's own tools (cpupower, bpf), which RoninOS does not build against.
  f=packages/roninos-branding/files/preferences.d/roninos
  served=$(grep -v '^#' mirror/backports.list | awk '{n=$1; sub(/.*\//, "", n); sub(/_.*/, "", n); print n}' | sort -u)
  missing=""
  for p in $(sed -n '/^# BEGIN gate/,/^# END gate/p' "$f" | sed -n 's/^Package: //p' | tr ' ' '\n' | grep -- '-dev$' | sort -u); do
    case $p in libcpupower-dev|linux-bpf-dev) continue ;; esac
    grep -qx -- "$p" <<<"$served" || missing="$missing $p"
  done
  [ -z "$missing" ] || { echo "pinned, not served:$missing"; false; }
}

@test "32-bit games and Windows apps install: Wine and the 32-bit graphics stack follow the same versions as 64-bit" {
  repo_setup
  dpkg --add-architecture i386; apt-get update -qq
  # the same 32-bit set the ISO installs (live/config/hooks/normal/0400-multiarch-i386.hook.chroot)
  i386=$(sed -n '/apt-get install/,/^$/p' live/config/hooks/normal/0400-multiarch-i386.hook.chroot | grep -o '[a-z0-9.+-]*:i386')
  [ -n "$i386" ]
  run apt-get -s install --no-install-recommends roninos-desktop $i386 libwayland-client0:i386
  [ "$status" -eq 0 ] || { grep -v '^W: Symlinking' <<<"$output" | tail -n 25; false; }
  cand() { apt-cache policy "$1" | awk '/Candidate:/{print $2}'; }
  for p in mesa-vulkan-drivers libgl1-mesa-dri libwayland-client0; do
    [ "$(cand "$p:i386")" = "$(cand "$p:amd64")" ] || { echo "$p: i386 $(cand "$p:i386"), amd64 $(cand "$p:amd64")"; false; }
  done
}

@test "apt stays quick with RoninOS's pins: no pattern pins, which cost about 28 s per apt call" {
  # 2026-12-11: regex Package: lines made every apt call (RoninHub's .deb page, update checks) take ~28 s
  ! grep -q '^Package: /' packages/roninos-branding/files/preferences.d/roninos || false
  repo_setup
  dpkg --add-architecture i386; apt-get update -qq
  s=$(date +%s%N); apt-cache policy bat >/dev/null; e=$(date +%s%N)
  echo "apt-cache policy: $(( (e - s) / 1000000 )) ms"
  [ $(( (e - s) / 1000000 )) -lt 5000 ]
}

@test "roninos-desktop adds Flathub without network access" {
  repo_setup
  apt-get install -y -qq --no-install-recommends flatpak >/dev/null
  x=$(mktemp -d); dpkg-deb -x "$DEBS"/roninos-desktop_*_all.deb "$x"
  # no way out: any download attempt fails
  http_proxy=http://127.0.0.1:9 https_proxy=http://127.0.0.1:9 flatpak remote-add --system --if-not-exists flathub "$x/usr/share/roninos/flathub.flatpakrepo"
  flatpak remotes --system | grep -q '^flathub'
}

@test "OBS's virtual camera builds for the RoninOS kernel: v4l2loopback-dkms is the RoninOS rebuild of sid" {
  # 2026-12-11: trixie's 0.15.0 fails against kernel 7.3 (v4l2_fh_add, setup_timer) and broke the ISO
  repo_setup
  v=$(apt-cache policy v4l2loopback-dkms | awk '/Candidate:/{print $2}')
  [[ $v == *~roninos13* ]] || { echo "v4l2loopback-dkms candidate $v is not the RoninOS rebuild"; false; }
  dpkg --compare-versions "$v" ge 0.15.4
}

# The tests below install roninos-desktop alone (dpkg --force-depends): take it out again, or apt
# refuses everything after them in this container.
teardown() { dpkg --purge --force-depends roninos-desktop >/dev/null 2>&1 || true; }

@test "roninos-desktop turns the firewall on: nothing comes in unless asked for, everything goes out" {
  repo_setup
  dpkg-deb -f "$DEBS"/roninos-desktop_*_all.deb Depends | tr ',' '\n' | grep -qx ' *ufw'
  DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends ufw unattended-upgrades >/dev/null
  grep -qx 'ENABLED=no' /etc/ufw/ufw.conf      # Debian's own default
  dpkg --force-depends -i "$DEBS"/roninos-desktop_*_all.deb >/dev/null 2>&1
  grep -qx 'ENABLED=yes' /etc/ufw/ufw.conf
  grep -qx 'DEFAULT_INPUT_POLICY="DROP"' /etc/default/ufw
  grep -qx 'DEFAULT_OUTPUT_POLICY="ACCEPT"' /etc/default/ufw
  # as Fedora Workstation's: the ports above 1024 open, nothing below but a shared hotspot's DHCP and
  # DNS (the rules with real packets: tests/firewall-netns.sh, in CI)
  [ -x /usr/lib/roninos/firewall-setup ]
  grep -qx -- '-A ufw-user-input -p tcp -m multiport --dports 1025:65535 -j ACCEPT' /etc/ufw/user.rules
  grep -qx -- '-A ufw-user-input -p udp -m multiport --dports 1025:65535 -j ACCEPT' /etc/ufw/user.rules
  grep -qx -- '-A ufw6-user-input -p tcp -m multiport --dports 1025:65535 -j ACCEPT' /etc/ufw/user6.rules
  grep -qx -- '-A ufw-user-input -p udp --dport 67 -j ACCEPT' /etc/ufw/user.rules
  ! grep -qE -- '--dports? ([0-9,:]*,)?(22|631|445|139)([ ,:]|$)' /etc/ufw/user.rules /etc/ufw/user6.rules || false
}

@test "a PC updating to the firewall gets it on once; one its owner turns off later stays off" {
  repo_setup
  DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends ufw >/dev/null
  x=$(mktemp -d); dpkg-deb -e "$DEBS"/roninos-desktop_*_all.deb "$x"
  "$x"/postinst configure 0.7.5 >/dev/null 2>&1      # from a version without it
  grep -qx 'ENABLED=yes' /etc/ufw/ufw.conf
  sed -i 's/^ENABLED=yes/ENABLED=no/' /etc/ufw/ufw.conf
  "$x"/postinst configure 0.7.6 >/dev/null 2>&1      # a later update
  grep -qx 'ENABLED=no' /etc/ufw/ufw.conf
}

@test "Debian's security fixes install on their own, and only those: no Nvidia, nothing from RoninOS or backports" {
  repo_setup
  dpkg-deb -f "$DEBS"/roninos-desktop_*_all.deb Depends | tr ',' '\n' | grep -qx ' *unattended-upgrades'
  DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends unattended-upgrades >/dev/null
  dpkg --force-depends -i "$DEBS"/roninos-desktop_*_all.deb >/dev/null 2>&1
  apt-config dump | grep -qx 'APT::Periodic::Update-Package-Lists "1";'
  apt-config dump | grep -qx 'APT::Periodic::Unattended-Upgrade "1";'
  run sh -c "apt-config dump | sed -n 's/^Unattended-Upgrade::Origins-Pattern:: \"\(.*\)\";$/\1/p'"
  echo "$output"
  [ -n "$output" ]
  ! grep -v 'label=Debian-Security' <<<"$output" || false
  apt-config dump | grep -q '^Unattended-Upgrade::Package-Blacklist:: "nvidia-'
  # what unattended-upgrades itself makes of it
  run unattended-upgrade --dry-run --debug
  echo "$output" | grep -E 'Allowed origins' 
  ! grep -E 'Allowed origins.*(roninos|backports|o=Debian,a=stable,|label=Debian,)' <<<"$output" || false
}

# audit of lab/roninhub-audit8: RoninHub dated the lists only by its own refresh, which only an
# administrator runs; apt's daily refresh left no mark it could read. apt-get update exits 0 offline
# too, so its own update-stamp can't tell; Post-Invoke-Success doesn't run when nothing could be
# fetched (it does when only some source failed: apt 3.0 on trixie, checked 2026-12-16).
@test "apt marks a refresh that fetched the lists, never one with no network, for RoninHub to date them" {
  repo_setup
  dpkg --force-depends -i "$DEBS"/roninos-desktop_*_all.deb >/dev/null 2>&1
  s=/var/lib/apt/periodic/update-success-stamp
  rm -f "$s"
  apt-get update -qq
  [ -e "$s" ]
  rm -f "$s"
  # no network: nothing can be fetched (every source points where nothing answers)
  echo "deb [trusted=yes] http://127.0.0.1:9/gone ./" > "$BATS_TEST_TMPDIR/gone.list"
  apt-get update -qq -o Dir::Etc::SourceList="$BATS_TEST_TMPDIR/gone.list" -o Dir::Etc::SourceParts=/nonexistent || true
  [ ! -e "$s" ]
  # review of #52: only RoninOS's source failing (a bad signature, gone, unreachable) leaves no
  # mark either, though Debian's answers and apt runs Post-Invoke-Success all the same
  R=$(mktemp -d); chmod 755 "$R"; export GNUPGHOME=$(mktemp -d)
  gpg -q --batch --passphrase '' --quick-gen-key t@t rsa3072 sign never
  gpg --export > "$R/key.pgp"
  printf 'Package: mark-test\nVersion: 1\nArchitecture: all\nFilename: ./m.deb\nSize: 1\nSHA256: %064d\n' 0 > "$R/Packages"
  printf 'Origin: RoninOS\nSuite: ./\nDate: %s\nSHA256:\n %s %s Packages\n' "$(date -Ru)" "$(sha256sum < "$R/Packages" | cut -d' ' -f1)" "$(stat -c %s "$R/Packages")" > "$R/Release"
  gpg -q --batch --clearsign -o "$R/InRelease" "$R/Release"; cp "$R/InRelease" "$R/good"
  (cd "$R" && exec python3 -m http.server 8779 >/dev/null 2>&1 3>&-) & web=$!
  sleep 1
  echo "deb [signed-by=$R/key.pgp] http://127.0.0.1:8779 ./" > /etc/apt/sources.list.d/roninos-mark.list
  apt-get update -qq; [ -e "$s" ]                       # both answer
  rm -f "$s"; apt-get update -qq; [ -e "$s" ]           # both answer that nothing changed
  sed 's/^Origin: RoninOS/Origin: RoninOS2/' "$R/good" > "$R/InRelease"; rm -f "$s"
  apt-get update -qq || true; [ ! -e "$s" ]             # a signature that doesn't match
  cp "$R/good" "$R/InRelease"; apt-get update -qq; [ -e "$s" ]
  kill "$web"; wait "$web" 2>/dev/null || true; rm -f "$s"
  apt-get update -qq || true; [ ! -e "$s" ]             # unreachable
  # an outside source failing is no reason to doubt RoninOS's and Debian's
  rm -f /etc/apt/sources.list.d/roninos-mark.list
  echo "deb [trusted=yes] http://127.0.0.1:9/gone ./" > /etc/apt/sources.list.d/zz-outside.list
  apt-get update -qq || true; [ -e "$s" ]
  rm -f /etc/apt/sources.list.d/zz-outside.list; unset GNUPGHOME
}

@test "an install from apt alone gets the login screen: roninos-desktop pulls in dms-greeter" {
  # audit 2026-12-13: only the ISO's package list had it; greetd came without its greeter
  dpkg-deb -f "$DEBS"/roninos-desktop_*_all.deb Depends | tr ',' '\n' | grep -qx ' *dms-greeter'
  dpkg-deb -f "$DEBS"/roninos-desktop_*_all.deb Depends | tr ',' '\n' | grep -qx ' *greetd'
}

@test "an Xbox Wireless Adapter works on every install: roninos-desktop pulls in roninos-xone and its driver" {
  # roninos-xone brings xone-dkms (the driver) and fetches Microsoft's firmware at first plug
  dpkg-deb -f "$DEBS"/roninos-desktop_*_all.deb Depends | tr ',' '\n' | grep -qx ' *roninos-xone'
  dpkg-deb -f "$DEBS"/roninos-xone_*_all.deb Depends | tr ',' '\n' | grep -qE '^ *xone-dkms( |$)'
}

@test "a new backports version the RoninOS repository serves is taken in one update, with the pins already installed" {
  # audit 2026-12-15 (N3): the gate pinned exact versions, so the first update only brought the new
  # pins and the new kernel or firmware came in a second one; the daily check's upgrade test failed.
  f=packages/roninos-branding/files/preferences.d/roninos
  w=$(mktemp -d); mkdir -p "$w/repo" "$w/prefs" "$w/state/lists/partial" "$w/cache/archives/partial"
  cp "$f" "$w/prefs/roninos"
  # a package of the gate, at the version the pins name and one newer, from a repository whose
  # Origin is RoninOS
  p=libudis86-0
  mk() { d=$w/b-$1; mkdir -p "$d/DEBIAN"
    printf 'Package: %s\nVersion: %s\nArchitecture: amd64\nMaintainer: t <t@t>\nDescription: t\n' "$p" "$1" > "$d/DEBIAN/control"
    dpkg-deb --root-owner-group -b "$d" "$w/repo/${p}_$1_amd64.deb" >/dev/null; }
  old=$(awk -v p="$p" '$1=="Package:" { x = (" " $0 " ") ~ (" " p " ") } x && $1=="Pin:" && $2=="version" { print $3; exit }' "$f")
  [ -z "$old" ] || mk "$old"
  old=${old:-1.0-1}; [ -e "$w/repo/${p}_${old}_amd64.deb" ] || mk "$old"
  mk "$old.1"
  (cd "$w/repo" && dpkg-scanpackages --multiversion . /dev/null > Packages 2>/dev/null &&
   apt-ftparchive -o APT::FTPArchive::Release::Origin=RoninOS -o APT::FTPArchive::Release::Label=RoninOS release . > Release)
  echo "deb [trusted=yes] file:$w/repo ./" > "$w/sources.list"
  o=(-o Dir::Etc::SourceList="$w/sources.list" -o Dir::Etc::SourceParts=/nonexistent -o Dir::Etc::PreferencesParts="$w/prefs"
     -o Dir::State::Lists="$w/state/lists" -o Dir::Cache="$w/cache" -o APT::Architecture=amd64 -o APT::Architectures::=amd64)
  apt-get "${o[@]}" update -qq 2>/dev/null
  c=$(apt-cache "${o[@]}" policy "$p" | awk '/Candidate:/{print $2}')
  [ "$c" = "$old.1" ] || { echo "candidate $c, not the newer $old.1 the RoninOS repository serves"; false; }
  # where only Debian has them (building RoninOS, CI review 2026-12-15): the tested version still
  # installs from Debian, and a newer one of Debian's never does
  (cd "$w/repo" && apt-ftparchive -o APT::FTPArchive::Release::Origin="Debian Backports" -o APT::FTPArchive::Release::Label="Debian Backports" release . > Release)
  apt-get "${o[@]}" -o Acquire::AllowReleaseInfoChange=true update -qq 2>/dev/null
  c=$(apt-cache "${o[@]}" policy "$p" | awk '/Candidate:/{print $2}')
  [ "$c" = "$old" ] || { echo "from Debian: candidate $c, not the tested $old"; false; }
}

@test "the apps RoninOS comes with can be removed alone: recommended by roninos-desktop, in the ISO's list (owner 18 Dec)" {
  for p in firefox zed showtime loupe decibels papers flatseal gnome-disk-utility peazip; do
    # also with a version or an alternative after it (review 20 Dec: "firefox (>= 1)" got past -x)
    ! dpkg-deb -f "$DEBS"/roninos-desktop_*_all.deb Depends | tr ',|' '\n\n' | grep -qE "^ *$p( |$)" || false
    dpkg-deb -f "$DEBS"/roninos-desktop_*_all.deb Recommends | tr ',' '\n' | grep -qx " *$p"
    grep -qx "$p" "$BATS_TEST_DIRNAME/../live/config/package-lists/roninos.list.chroot"
  done
  # what the system needs stays required
  for p in roninhub nautilus gnome-terminal; do
    dpkg-deb -f "$DEBS"/roninos-desktop_*_all.deb Depends | tr ',' '\n' | grep -qx " *$p" ||
      dpkg-deb -f "$DEBS"/roninos-session_*_all.deb Depends | tr ',' '\n' | grep -qx " *$p"
  done
}

@test "the built kernel packages carry those dependencies" {
  [ -n "${DEBS:-}" ] || skip "set DEBS to a directory of built packages"
  dpkg-deb -f "$DEBS"/linux-image-*-roninos_*_amd64.deb Depends | grep -q 'initramfs-tools.*linux-initramfs-tool'
  dpkg-deb -f "$DEBS"/linux-headers-*-roninos_*_amd64.deb Depends | grep -qw 'gcc-14'
}

@test "installing wireguard on RoninOS brings no other kernel" {
  repo_setup
  run apt-get -s install linux-image-roninos linux-headers-roninos wireguard
  [ "$status" -eq 0 ]
  grep -q '^Inst wireguard ' <<<"$output"
  others=$(grep -oE '^Inst linux-(image|headers)-[^ ]+' <<<"$output" | grep -v roninos || true)
  [ -z "$others" ] || { echo "$others"; false; }
}
