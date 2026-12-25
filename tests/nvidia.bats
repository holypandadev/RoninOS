#!/usr/bin/env bats
# roninos-nvidia (620, Turing and newer, open modules) and roninos-nvidia-legacy (580, Maxwell to
# Volta): RoninHub installs one with a single `apt-get install`, from the RoninOS repository that
# holds both branches. Needs DEBS=<built .debs> and NVDEBS=<the mirrored Nvidia .debs>;
# run as root in the build container (it installs into it, DKMS build included).

setup() { [ -n "${DEBS:-}" ] && [ -n "${NVDEBS:-}" ] || skip "set DEBS and NVDEBS"; }

repo() {
  dpkg --add-architecture i386
  # Debian's container image empties apt's cache after every dpkg run; RoninOS doesn't, and a
  # driver change relies on what it downloaded before removing anything
  rm -f /etc/apt/apt.conf.d/docker-clean
  R=$(mktemp -d); chmod 755 "$R"
  cp "$DEBS"/roninos-nvidia*_*.deb "$DEBS"/nvidia-kernel-open-dkms_*.deb "$NVDEBS"/*.deb "$R"/
  cp "$DEBS"/linux-*.deb "$R"/ 2>/dev/null || true   # the kernel RoninOS serves, as the gate allows
  (cd "$R" && dpkg-scanpackages --multiversion . /dev/null > Packages 2>/dev/null)
  # copy:, not file: apt copies the packages into its cache as from a real mirror, so a download
  # before a change can be checked, and an install from that cache alone (--no-download)
  echo "deb [trusted=yes] copy:$R ./" > /etc/apt/sources.list.d/roninos-test.list
  sed -i 's/^Components: main$/Components: main contrib non-free non-free-firmware/' /etc/apt/sources.list.d/debian.sources
  # as on RoninOS: trixie-backports, pinned for the kernel and the graphics stack
  printf 'Types: deb\nURIs: http://deb.debian.org/debian\nSuites: trixie-backports\nComponents: main contrib non-free non-free-firmware\nSigned-By: /usr/share/keyrings/debian-archive-keyring.pgp\n' > /etc/apt/sources.list.d/backports.sources
  cp packages/roninos-branding/files/preferences.d/roninos /etc/apt/preferences.d/
  apt-get update -qq
}

# the kernel DKMS built for (the one with headers) has the branch's four modules, under its license
built_for_kernel() { # license
  k=$(dpkg-query -W -f='${Depends}' linux-headers-roninos | grep -o 'linux-headers-[^ ,]*' | sed 's/^linux-headers-//' | head -n1)
  for m in nvidia nvidia-modeset nvidia-drm nvidia-uvm; do ls /lib/modules/$k/updates/dkms/$m.ko* >/dev/null || return 1; done
  modinfo -F license /lib/modules/$k/updates/dkms/nvidia.ko* | grep -qx "$1"
}

# they are the ones built with the kernel (packages/roninos-modules): DKMS skipped it (owner 21 Dec)
prebuilt() { # <driver package>
  local k; k=$(dpkg-query -W -f='${Depends}' linux-headers-roninos | grep -o 'linux-headers-[^ ,]*' | sed 's/^linux-headers-//' | head -n1)
  dpkg -S "/lib/modules/$k/updates/dkms/nvidia.ko.xz" | grep -q "^$1-modules-$k:" || { echo "nvidia.ko is not $1-modules-$k's"; return 1; }
  [ -z "$(ls -d /var/lib/dkms/nvidia/*/"$k" 2>/dev/null)" ] || { echo "DKMS built it too"; return 1; }
}

# 620's kernel modules' package is RoninOS's: Nvidia's, with packages/nvidia-kernel-open-dkms/patches
ours=$(dpkg-parsechangelog -l packages/nvidia-kernel-open-dkms/debian/changelog -S Version)
patched_620() {
  [ "$(dpkg-query -W -f='${db:Status-Abbrev}${Version}' nvidia-kernel-open-dkms)" = "ii $ours" ] || { dpkg-query -W nvidia-kernel-open-dkms; return 1; }
}

# every package of the branch's mirror list is installed at that version, 64- and 32-bit
all_at() { # list: each package at the version the list gives
  while read -r url sha want; do
    case $url in \#*|"") continue ;; esac
    f=${url##*/}; n=${f%%_*}; a=${f##*_}; a=${a%.deb}
    [ "$a" = all ] && q=$n || q=$n:$a
    v=$(dpkg-query -W -f='${Version}' "$q" 2>/dev/null || dpkg-query -W -f='${Version}' "$n" 2>/dev/null) || { echo "missing $q"; return 1; }
    [ "$v" = "$want" ] || { echo "$q is $v, not $want"; return 1; }
  done < "$1"
}

@test "each package depends on its whole branch at one version and conflicts with the other" {
  # the versions come from the mirror lists, which the daily check moves on
  v=$(awk '/\/nvidia-driver_/{print $3; exit}' packages/roninos-nvidia/mirror.list)
  lv=$(awk '/\/nvidia-driver_/{print $3; exit}' packages/roninos-nvidia-legacy/mirror.list)
  [[ $lv == 580.* ]]
  d=$(dpkg-deb -f "$DEBS"/roninos-nvidia_*_all.deb Depends)
  [[ "$d" == *"nvidia-kernel-open-dkms (>= $v+roninos1)"* ]]
  [[ "$d" == *"libglx-nvidia0:i386 (= $v)"* ]]
  [[ "$d" == *"linux-headers-roninos"* ]]; [[ "$d" == *"nvidia-vaapi-driver"* ]]
  # nvidia-smi (owner 19 Dec: missing; Nvidia's package of that name is an empty one, the command is in
  # nvidia-driver-cuda), and NVDEC and NVENC: nothing in Nvidia's repository pulls them in, and
  # nvidia-vaapi-driver, Steam's recording and OBS use them
  for p in nvidia-driver-cuda libnvcuvid1 libnvidia-encode1; do
    [[ "$d" == *"$p (= $v)"* ]] || { echo "620 lacks $p"; false; }
    [[ "$(dpkg-deb -f "$DEBS"/roninos-nvidia-legacy_*_all.deb Depends)" == *"$p (= $lv)"* ]] || { echo "580 lacks $p"; false; }
  done
  l=$(dpkg-deb -f "$DEBS"/roninos-nvidia-legacy_*_all.deb Depends)
  [[ "$l" == *"nvidia-kernel-dkms (= $lv)"* ]]; [[ "$l" == *"nvidia-vulkan-icd:i386 (= $lv)"* ]]
  [[ "$(dpkg-deb -f "$DEBS"/roninos-nvidia_*_all.deb Conflicts)" == *roninos-nvidia-legacy* ]]
  [[ "$(dpkg-deb -f "$DEBS"/roninos-nvidia-legacy_*_all.deb Conflicts)" == *roninos-nvidia* ]]
  [[ "$l" == *"roninos-nvidia-legacy-pin"* ]]
  x=$(mktemp -d); dpkg-deb -x "$DEBS"/roninos-nvidia-legacy-pin_*_all.deb "$x"
  grep -qx 'Pin: version 580.\*' "$x/etc/apt/preferences.d/roninos-nvidia-legacy.pref"
  # names, not regular expressions: a pattern at priority 1001 slowed every apt run by ~28 s (audit 2026-12-12)
  pref="$x/etc/apt/preferences.d/roninos-nvidia-legacy.pref"
  ! grep -q '^Package: */' "$pref" || false
  while read -r url _sha _v; do case $url in \#*|"") continue ;; esac
    f=${url##*/}; n=${f%%_*}; a=${f##*_}; a=${a%.deb}; [ "$a" = i386 ] && n=$n:i386
    grep -Eq "^Package:(.* )?$n( |\$)" "$pref" || { echo "$n is not pinned"; false; }
  done < packages/roninos-nvidia-legacy/mirror.list
  # every mirrored .deb is one of the list's, unchanged
  for p in roninos-nvidia roninos-nvidia-legacy; do
    while read -r url sha _v; do case $url in \#*|"") continue ;; esac
      echo "$sha  $NVDEBS/${url##*/}" | sha256sum -c --quiet -; done < packages/$p/mirror.list
  done
}

# the udev rules in force (the first of /etc, /run, /usr/lib, /lib for each name; a link to /dev/null
# turns a name off) that name nvidia-persistenced, with .service or without: only RoninOS's must be left
persistenced_rules_in_force() {
  local dirs="/etc/udev/rules.d /run/udev/rules.d /usr/lib/udev/rules.d /lib/udev/rules.d" n d f
  for n in $(for d in $dirs; do ls "$d" 2>/dev/null; done | grep '\.rules$' | sort -u); do
    for d in $dirs; do
      f=$d/$n; [ -e "$f" ] || [ -L "$f" ] || continue
      [ "$(readlink -f "$f")" = /dev/null ] || ! grep -qE '^[^#]*nvidia-persistenced' "$f" || echo "$f"
      break
    done
  done
}

@test "the check for other rules finds any active one asking for the daemon, with .service or without, and skips a masked one (audit of PR 74)" {
  d=/run/udev/rules.d; mkdir -p $d /etc/udev/rules.d
  echo 'ACTION=="add", ENV{SYSTEMD_WANTS}+="nvidia-persistenced"' > $d/71-plain.rules
  echo 'ACTION=="add", ENV{SYSTEMD_WANTS}+="nvidia-persistenced.service"' > $d/72-unit.rules
  echo '# nvidia-persistenced, in a comment only' > $d/73-comment.rules
  echo 'ACTION=="add", ENV{SYSTEMD_WANTS}+="nvidia-persistenced"' > $d/74-masked.rules; ln -s /dev/null /etc/udev/rules.d/74-masked.rules
  run persistenced_rules_in_force
  rm -f $d/7[1-4]-*.rules /etc/udev/rules.d/74-masked.rules
  echo "$output"
  [ "$output" = "$(printf '%s\n' $d/71-plain.rules $d/72-unit.rules)" ]
}

@test "the driver's settings: modesetting with a framebuffer, video memory kept across suspend, session variables" {
  for p in roninos-nvidia roninos-nvidia-legacy; do
    x=$(mktemp -d); dpkg-deb -x "$DEBS"/${p}_*_all.deb "$x"
    grep -qx 'options nvidia_drm modeset=1 fbdev=1' "$x/etc/modprobe.d/roninos-nvidia.conf"
    grep -q 'NVreg_PreserveVideoMemoryAllocations=1' "$x/etc/modprobe.d/roninos-nvidia.conf"
    s=$x/usr/lib/roninos/session-env.d/50-nvidia.sh; sh -n "$s"
    # only Nvidia screens: VA-API and GLX go to Nvidia
    sys=$(mktemp -d); mkdir -p "$sys/card1/device"; echo 0x10de > "$sys/card1/device/vendor"
    [ "$(env -i RONINOS_DRM="$sys" sh -c "set -a; . $s; echo \$LIBVA_DRIVER_NAME/\$__GLX_VENDOR_LIBRARY_NAME/\$NVD_BACKEND")" = nvidia/nvidia/direct ]
    # a laptop whose Intel or AMD GPU drives the screen keeps Mesa for GL; Nvidia renders on demand
    mkdir -p "$sys/card0/device"; echo 0x8086 > "$sys/card0/device/vendor"
    [ "$(env -i RONINOS_DRM="$sys" sh -c "set -a; . $s; echo \$LIBVA_DRIVER_NAME/\$__GLX_VENDOR_LIBRARY_NAME/\$NVD_BACKEND")" = //direct ]
    # the Nvidia driver did not load (only the firmware's framebuffer, or no screen at all): Mesa,
    # never Nvidia's GL, or the fallback picture breaks too
    sys=$(mktemp -d); mkdir -p "$sys/card0"
    [ "$(env -i RONINOS_DRM="$sys" sh -c "set -a; . $s; echo \$LIBVA_DRIVER_NAME/\$__GLX_VENDOR_LIBRARY_NAME/\$NVD_BACKEND")" = //direct ]
    [ "$(env -i RONINOS_DRM="$(mktemp -d)" sh -c "set -a; . $s; echo \$LIBVA_DRIVER_NAME/\$__GLX_VENDOR_LIBRARY_NAME/\$NVD_BACKEND")" = //direct ]
  done
}

@test "580 and 620: one rule starts the persistence daemon when the nvidia driver comes up, and 620's card rule is off (audit 20 Dec)" {
  command -v udevadm >/dev/null || { apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends udev >/dev/null; }
  for p in roninos-nvidia roninos-nvidia-legacy; do
    x=$(mktemp -d); dpkg-deb -x "$DEBS"/${p}_*_all.deb "$x"
    r=$x/usr/lib/udev/rules.d/61-roninos-nvidia-persistenced.rules
    [ "$(ls "$x/usr/lib/udev/rules.d")" = 61-roninos-nvidia-persistenced.rules ]
    # the event of the driver, not of the card: a card whose module is refused starts nothing
    grep -qx 'ACTION=="add", SUBSYSTEM=="drivers", DEVPATH=="/bus/pci/drivers/nvidia", TAG+="systemd", ENV{SYSTEMD_WANTS}+="nvidia-persistenced.service"' "$r"
    ! grep -v '^#' "$r" | grep -q 'SUBSYSTEM=="pci"' || false
    run udevadm verify --resolve-names=never "$r"; echo "$output"; [ "$status" -eq 0 ]
    eval "rule_$(echo $p | tr - _)=\$r"
    case $p in
      roninos-nvidia)
        # 620's own rule, on the card: a link to /dev/null of the same name in /etc turns it off (udev(7));
        # Nvidia's updates write only their copy in /usr/lib
        l=$x/etc/udev/rules.d/60-nvidia-persistenced.rules
        [ -L "$l" ]; t=$(readlink "$l"); case $t in /*) ;; *) t=$(realpath -m "${l%/*}/$t"); t=${t#"$x"} ;; esac
        [ "$t" = /dev/null ] ;;
      *) [ ! -e "$x/etc/udev" ] ;;
    esac
  done
  # one rule: the same in both packages
  cmp "$rule_roninos_nvidia" "$rule_roninos_nvidia_legacy"
  # udevadm verify can fail: two broken copies are refused
  sed 's/SUBSYSTEM==/SUBSYTEM==/' "$rule_roninos_nvidia" > "$x/broken.rules"
  run udevadm verify --resolve-names=never "$x/broken.rules"; [ "$status" -ne 0 ]
  sed 's/persistenced.service"$/persistenced.service/' "$rule_roninos_nvidia" > "$x/broken.rules"
  run udevadm verify --resolve-names=never "$x/broken.rules"; [ "$status" -ne 0 ]
}

# 22 Dec: with the video memory almost full a failed mapping took a node out of a tree still using it, and
# closing the game locked the driver for good (NVIDIA/open-gpu-kernel-modules#1542)
@test "620's kernel modules are Nvidia's own package with RoninOS's patches: its scripts and the rest unchanged" {
  v=$(awk '/\/nvidia-driver_/{print $3; exit}' packages/roninos-nvidia/mirror.list)
  [[ $ours =~ ^"$v"\+roninos[1-9][0-9]*$ ]]
  read -r url sha _v < <(sed -n 's/^# patched by RoninOS (packages\/nvidia-kernel-open-dkms): //p' packages/roninos-nvidia/mirror.list)
  # the build takes the file make-list.sh checked against Nvidia's signed index
  grep -qF "{ url = \"$url\", sha256 = \"$sha\", dest = \"fetched/nvidia.deb\" }" versions.toml
  w=$(mktemp -d); tools/fetch-pinned "$url" "$w/nvidia.deb" "$sha"
  echo "$sha  $w/nvidia.deb" | sha256sum -c --quiet -
  d=$(echo "$DEBS"/nvidia-kernel-open-dkms_*.deb); [ "$(dpkg-deb -f "$d" Version)" = "$ours" ]
  # the driver's other packages ask for exactly Nvidia's version
  [[ "$(dpkg-deb -f "$d" Provides)" == *"nvidia-kernel-open-dkms (= $v)"* ]]
  [ "$(dpkg-deb -f "$d" Depends)" = "$(dpkg-deb -f "$w/nvidia.deb" Depends)" ]
  dpkg-deb -R "$w/nvidia.deb" "$w/a"; dpkg-deb -R "$d" "$w/b"
  for p in packages/nvidia-kernel-open-dkms/patches/*.patch; do patch -s -d "$(echo "$w"/a/usr/src/nvidia-*)" -p1 --fuzz=0 --no-backup-if-mismatch < "$p"; done
  run diff -rq "$w/a" "$w/b"; echo "$output"
  [ "$(sed "s|$w/||g" <<<"$output" | sort)" = "$(printf '%s\n' 'Files a/DEBIAN/control and b/DEBIAN/control differ' \
    'Files a/DEBIAN/md5sums and b/DEBIAN/md5sums differ' 'Only in b/usr/share/doc/nvidia-kernel-open-dkms: roninos-patches' | sort)" ]
  # each file is the one its md5sums names
  (cd "$w/b" && md5sum --quiet -c DEBIAN/md5sums)
}

@test "apt-get install roninos-nvidia installs 620 whole, its modules built already for the RoninOS kernel" {
  repo
  run env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends roninos-nvidia
  [ "$status" -eq 0 ] || { echo "$output" | tail -n 30; false; }
  run all_at packages/roninos-nvidia/mirror.list; echo "$output"; [ "$status" -eq 0 ]
  patched_620
  k=$(dpkg-query -W -f='${Depends}' linux-headers-roninos | grep -o 'linux-headers-[^ ,]*' | sed 's/^linux-headers-//' | head -n1); [ -n "$k" ] && [ -d /lib/modules/$k ]
  for m in nvidia nvidia-modeset nvidia-drm nvidia-uvm; do ls /lib/modules/$k/updates/dkms/$m.ko*; done
  modinfo -F license /lib/modules/$k/updates/dkms/nvidia.ko* | grep -qx 'Dual MIT/GPL'
  run prebuilt roninos-nvidia; echo "$output"; [ "$status" -eq 0 ]
  command -v nvidia-smi
  # the persistence daemon: not enabled for every boot, and only RoninOS's rule asks for it (on the driver)
  [ ! -e /etc/systemd/system/multi-user.target.wants/nvidia-persistenced.service ]
  run persistenced_rules_in_force; echo "$output"; [ "$output" = /usr/lib/udev/rules.d/61-roninos-nvidia-persistenced.rules ]
}

# the code of the function the patch changes, as it is in the module DKMS built (addresses left out)
mapping_code() {
  local k f; k=$(dpkg-query -W -f='${Depends}' linux-headers-roninos | grep -o 'linux-headers-[^ ,]*' | sed 's/^linux-headers-//' | head -n1)
  f=$(mktemp --suffix=.ko)
  # DKMS compresses the module or not, as the kernel does its own
  case $(echo /lib/modules/$k/updates/dkms/nvidia.ko*) in
    *.xz) xz -dc /lib/modules/$k/updates/dkms/nvidia.ko.xz > "$f" ;;
    *.zst) zstd -qdc /lib/modules/$k/updates/dkms/nvidia.ko.zst > "$f" ;;
    *) cp /lib/modules/$k/updates/dkms/nvidia.ko "$f" ;;
  esac
  objdump -d --no-show-raw-insn --no-addresses --disassemble=intermapRegisterDmaMapping "$f" | grep -oE '^[[:space:]]+[a-z]+' > "$1"
  [ "$(wc -l < "$1")" -gt 50 ]
}

@test "a PC with Nvidia's own 620 module package takes RoninOS's as an update: nothing removed, the module built again" {
  repo   # 620 is in, from the test before
  read -r url sha v < <(sed -n 's/^# patched by RoninOS (packages\/nvidia-kernel-open-dkms): //p' packages/roninos-nvidia/mirror.list)
  w=$(mktemp -d); mapping_code "$w/ours"
  # as on a kernel RoninOS gives no modules for: DKMS builds them (packages/roninos-modules)
  k=$(ls /usr/share/roninos-modules); mv /usr/share/roninos-modules "$w/marks"; mv "/lib/modules/$k/updates/dkms" "$w/modules"
  tools/fetch-pinned "$url" "$w/nvidia.deb" "$sha"
  # as before this package: Nvidia's own (roninos-nvidia of today asks for ours, hence the force)
  run env DEBIAN_FRONTEND=noninteractive dpkg -i --force-downgrade --force-depends "$w/nvidia.deb"
  [ "$status" -eq 0 ] || { echo "$output" | tail -n 30; false; }
  [ "$(dpkg-query -W -f='${Version}' nvidia-kernel-open-dkms)" = "$v" ]
  mapping_code "$w/nvidias"
  ! cmp -s "$w/ours" "$w/nvidias" || false
  run env DEBIAN_FRONTEND=noninteractive apt-get -y -o Dpkg::Options::=--force-confold --no-remove --only-upgrade install nvidia-kernel-open-dkms
  [ "$status" -eq 0 ] || { echo "$output" | tail -n 30; false; }
  patched_620
  built_for_kernel 'Dual MIT/GPL'
  mapping_code "$w/updated"
  cmp "$w/ours" "$w/updated"
  mv "$w/marks" /usr/share/roninos-modules
  # and back to the modules built already: nothing of DKMS's own stays
  dkms remove -m nvidia -v "${v%-*}" -k "$k" >/dev/null 2>&1 || true
  DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --reinstall "roninos-nvidia-modules-$k" >/dev/null
  run prebuilt roninos-nvidia; echo "$output"; [ "$status" -eq 0 ]
  apt-get check -qq
}

@test "apt-get install roninos-nvidia-legacy installs 580 whole, even with 620 in the same repository" {
  repo
  # the 620 test ran in this container first: take every package it installed back out
  DEBIAN_FRONTEND=noninteractive apt-get purge -y -qq roninos-nvidia $(dpkg-query -W -f='${binary:Package} ${Version}\n' | awk -v v="$(awk '/\/nvidia-driver_/{print $3; exit}' packages/roninos-nvidia/mirror.list)" '$2 == v || index($2, v "+roninos") == 1 {print $1}') >/dev/null
  # RoninHub's two steps: apt cannot pick 580 while 620 is in the same repository until the pin is in
  DEBIAN_FRONTEND=noninteractive apt-get install -y -qq roninos-nvidia-legacy-pin >/dev/null
  run env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends roninos-nvidia-legacy
  [ "$status" -eq 0 ] || { echo "$output" | tail -n 30; false; }
  run all_at packages/roninos-nvidia-legacy/mirror.list; echo "$output"; [ "$status" -eq 0 ]
  k=$(dpkg-query -W -f='${Depends}' linux-headers-roninos | grep -o 'linux-headers-[^ ,]*' | sed 's/^linux-headers-//' | head -n1)
  for m in nvidia nvidia-modeset nvidia-drm nvidia-uvm; do ls /lib/modules/$k/updates/dkms/$m.ko*; done
  modinfo -F license /lib/modules/$k/updates/dkms/nvidia.ko* | grep -qx NVIDIA
  run prebuilt roninos-nvidia-legacy; echo "$output"; [ "$status" -eq 0 ]
  command -v nvidia-smi
  # the persistence daemon is not started at every boot (it fails with no card): udev starts it, as 620's
  [ ! -e /etc/systemd/system/multi-user.target.wants/nvidia-persistenced.service ]
  ! deb-systemd-helper --quiet was-enabled nvidia-persistenced.service || false
  run persistenced_rules_in_force; echo "$output"; [ "$output" = /usr/lib/udev/rules.d/61-roninos-nvidia-persistenced.rules ]
  # the suspend services NVreg_PreserveVideoMemoryAllocations needs are on
  ls /etc/systemd/system/systemd-suspend.service.wants/nvidia-suspend.service /etc/systemd/system/systemd-hibernate.service.wants/nvidia-hibernate.service
  ls /etc/systemd/system/systemd-suspend.service.wants/nvidia-resume.service
}

# RoninHub's steps when the card changes branch (helper rules.cpp driverSteps): first the new branch is
# downloaded, with nothing removed (for 620 planned without the 580 pin); then a run purges the other
# branch's meta packages, pin and the packages the new branch lacks (its kernel modules), then the install
# runs, each with --no-remove. They take nothing that is only recommended, and in a system whose apt does
# (owner 25 Dec) no update then brings it, or another branch's packages, after them.
no_update_adds_nvidia() {
  apt-config dump APT::Install-Recommends | grep -qE '"(1|true)"'
  apt-get -s full-upgrade > "$BATS_TEST_TMPDIR/next"; grep -E '^(Inst|Remv) ' "$BATS_TEST_TMPDIR/next" | cut -c1-120
  ! grep -qE '^(Inst|Remv) .*nvidia' "$BATS_TEST_TMPDIR/next" || false
}
@test "a PC on the 580 driver moves to 620 (a newer card): RoninHub's steps" {
  repo   # the 580 test ran in this container just before: 580 is installed, with its pin
  dpkg-query -W -f='${Status}' roninos-nvidia-legacy-pin | grep -q 'install ok installed'
  apt-get clean
  p=$(mktemp -d); find /etc/apt/preferences.d -maxdepth 1 -type f ! -name roninos-nvidia-legacy.pref -exec cp {} "$p"/ \;
  run env DEBIAN_FRONTEND=noninteractive apt-get -y --no-install-recommends -d -o Dir::Etc::PreferencesParts="$p" install -- roninos-nvidia
  [ "$status" -eq 0 ] || { echo "$output" | tail -n 30; false; }
  # downloaded, nothing changed yet: 580 and its pin are still in
  dpkg-query -W -f='${Status}\n' roninos-nvidia-legacy roninos-nvidia-legacy-pin | grep -c 'install ok installed' | grep -qx 2
  ls /var/cache/apt/archives/nvidia-driver_620*.deb
  # from here on nothing more comes from the network (--no-download: only what was downloaded)
  run env DEBIAN_FRONTEND=noninteractive apt-get -y --no-install-recommends --no-download purge -- roninos-nvidia-legacy roninos-nvidia-legacy-pin nvidia-kernel-dkms
  [ "$status" -eq 0 ] || { echo "$output" | tail -n 30; false; }
  run env DEBIAN_FRONTEND=noninteractive apt-get -y --no-install-recommends --no-download install --no-remove -- roninos-nvidia
  [ "$status" -eq 0 ] || { echo "$output" | tail -n 30; false; }
  run all_at packages/roninos-nvidia/mirror.list; echo "$output"; [ "$status" -eq 0 ]
  patched_620
  built_for_kernel 'Dual MIT/GPL'
  run prebuilt roninos-nvidia; echo "$output"; [ "$status" -eq 0 ]
  no_update_adds_nvidia
}

# From here on CI runs the tests in a machine of their own (tag "second-half", .github/workflows/ci.yml):
# each one starts from the driver the one before it left, and the first puts 620 in if nothing did.
# bats test_tags=second-half
@test "a PC on the 620 driver moves to 580 (an older card): RoninHub's steps" {
  repo
  dpkg-query -W -f='${Status}' roninos-nvidia 2>/dev/null | grep -q 'install ok installed' ||
    DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends roninos-nvidia >/dev/null
  apt-get clean
  run env DEBIAN_FRONTEND=noninteractive apt-get -y --no-install-recommends install --no-remove -- roninos-nvidia-legacy-pin
  [ "$status" -eq 0 ] || { echo "$output" | tail -n 30; false; }
  run env DEBIAN_FRONTEND=noninteractive apt-get -y --no-install-recommends -d install --allow-downgrades -- roninos-nvidia-legacy
  [ "$status" -eq 0 ] || { echo "$output" | tail -n 30; false; }
  dpkg-query -W -f='${Status}' roninos-nvidia | grep -q 'install ok installed'   # 620 still in
  ls /var/cache/apt/archives/nvidia-driver_580*.deb
  # with the pin in, removing 620 takes the X driver down to 580, from the download just made
  run env DEBIAN_FRONTEND=noninteractive apt-get -y --no-install-recommends --no-download purge --allow-downgrades -- roninos-nvidia nvidia-kernel-open-dkms nvidia-powerd libnvidia-tileiras
  [ "$status" -eq 0 ] || { echo "$output" | tail -n 30; false; }
  run env DEBIAN_FRONTEND=noninteractive apt-get -y --no-install-recommends --no-download install --no-remove --allow-downgrades -- roninos-nvidia-legacy
  [ "$status" -eq 0 ] || { echo "$output" | tail -n 30; false; }
  run all_at packages/roninos-nvidia-legacy/mirror.list; echo "$output"; [ "$status" -eq 0 ]
  built_for_kernel NVIDIA
  run prebuilt roninos-nvidia-legacy; echo "$output"; [ "$status" -eq 0 ]
  no_update_adds_nvidia
}

# review 20 Dec: "It's installed but didn't start. Install it again": RoninHub's last step puts the
# kernel module's package in again, so DKMS builds the module again; a plain install of the installed
# meta package changed nothing.
# bats test_tags=second-half
@test "a driver that didn't start is put in again: its module is built again (RoninHub's last step)" {
  repo   # 580 is in, from the test before
  k=$(dpkg-query -W -f='${Depends}' linux-headers-roninos | grep -o 'linux-headers-[^ ,]*' | sed 's/^linux-headers-//' | head -n1)
  rm -f /lib/modules/$k/updates/dkms/nvidia*.ko*
  run env DEBIAN_FRONTEND=noninteractive apt-get -y --no-install-recommends install --no-remove --allow-downgrades --reinstall -- roninos-nvidia-legacy nvidia-kernel-dkms
  [ "$status" -eq 0 ] || { echo "$output" | tail -n 30; false; }
  built_for_kernel NVIDIA
}

# audit 2026-12-15 (fifth): a removal that fails, for real, through RoninHub's helper. dpkg stops
# while it takes 580 out (its DKMS package's prerm fails), part of 580 may be gone already; the
# helper puts 580 back whole, and the PC keeps the driver it had.
# bats test_tags=second-half
@test "a PC on the 580 driver whose removal fails keeps 580 whole: RoninHub's helper puts it back" {
  repo
  dpkg-query -W -f='${Status}' roninos-nvidia-legacy | grep -q 'install ok installed'   # test 6 left 580 in
  apt-get install -y -qq "$(readlink -f "$DEBS"/roninhub_*_amd64.deb)" dbus-daemon >/dev/null
  prerm=/var/lib/dpkg/info/nvidia-kernel-dkms.prerm
  cp "$prerm" "$BATS_TEST_TMPDIR/prerm"
  printf '#!/bin/sh\necho "test: this removal fails" >&2\nexit 1\n' > "$prerm"
  mkdir -p /run/dbus; rm -f /run/dbus/pid; dbus-daemon --system --fork 3>&-
  r=$(busctl --system call org.roninos.Hub1 /org/roninos/Hub1 org.roninos.Hub1 InstallDriver s nvidia)
  j=$(echo "$r" | sed -E 's/^s "(.*)"$/\1/')
  for _ in $(seq 1800); do
    r=$(busctl --system call org.roninos.Hub1 /org/roninos/Hub1 org.roninos.Hub1 JobStatus s "$j")
    case $r in "bbs true "*) break ;; esac
    sleep 1
  done
  cp "$BATS_TEST_TMPDIR/prerm" "$prerm"
  kill "$(cat /run/dbus/pid)" 2>/dev/null || true
  echo "$r"
  run dpkg -l 'roninos-nvidia*' 'nvidia-kernel*'; echo "$output"
  # the removal really stopped: the driver change got no further than the step that removes 580
  ! dpkg-query -W -f='${Status}' roninos-nvidia 2>/dev/null | grep -q 'install ok installed' || false
  # 580 whole: what dpkg had taken out before it stopped is back
  dpkg-query -W -f='${Status}' roninos-nvidia-legacy-pin | grep -q 'install ok installed'
  run all_at packages/roninos-nvidia-legacy/mirror.list; echo "$output"; [ "$status" -eq 0 ]
  built_for_kernel NVIDIA
  [[ $r == "bbs true false "* ]]
  [[ $r == *"the one you had was put back"* ]]
}

# audit 2026-12-16 (sixth): a PC after its first kernel update keeps the old kernel, headers
# included. Debian's dkms turns autoinstall_all_kernels on (framework.conf.d), and builds for every
# kernel with headers: tests 3 to 7 run that way. Without it, DKMS (3.2.2, dkms_common.postinst)
# builds a newly installed driver only for the running kernel and the newest one, so the old kernel
# gets no module, and that is not a failed build. Two real kernels: RoninOS's own runs, Debian
# trixie's older one stays installed with its headers.
# bats test_tags=second-half
@test "a PC with an older kernel still installed moves to 620 through RoninHub's helper: DKMS builds where it builds, the change holds" {
  repo
  dpkg-query -W -f='${Status}' roninos-nvidia-legacy | grep -q 'install ok installed'   # test 7 left 580 in
  k=$(dpkg-query -W -f='${Depends}' linux-headers-roninos | grep -o 'linux-headers-[^ ,]*' | sed 's/^linux-headers-//' | head -n1)
  v=$(apt-cache madison linux-headers-amd64 | awk -F'|' '$3 ~ /trixie\/main/ && $3 !~ /backports/ {gsub(/ /, "", $2); print $2; exit}')
  old=$(apt-cache show "linux-headers-amd64=$v" | sed -n 's/^Depends: //p' | grep -o 'linux-headers-[^ ,]*' | sed 's/^linux-headers-//' | head -n1)
  [ -n "$old" ]
  [ "$old" != "$k" ]
  run env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "linux-headers-$old"
  [ "$status" -eq 0 ] || { echo "$output" | tail -n 30; false; }
  [ -e "/lib/modules/$old/build/include" ]
  [ -e "/lib/modules/$k/build/include" ]
  # DKMS without autoinstall_all_kernels (an admin took Debian's file out)
  all=/etc/dkms/framework.conf.d/autoinstall_all_kernels.conf
  grep -q '^autoinstall_all_kernels="yes"' "$all"
  mv "$all" "$BATS_TEST_TMPDIR/all.conf"
  # this container's own kernel isn't installed; on the PC, the running kernel is RoninOS's
  dpkg-divert --local --rename --add /usr/bin/uname >/dev/null
  printf '#!/bin/sh\n[ "$1" = -r ] && { echo %s; exit 0; }\nexec /usr/bin/uname.distrib "$@"\n' "$k" > /usr/bin/uname
  chmod 755 /usr/bin/uname
  apt-get install -y -qq "$(readlink -f "$DEBS"/roninhub_*_amd64.deb)" dbus-daemon >/dev/null
  mkdir -p /run/dbus; rm -f /run/dbus/pid; dbus-daemon --system --fork 3>&-
  RONINHUB_RUNNING_KERNEL=$k /usr/libexec/roninhub-helper 3>&- & h=$!
  for _ in $(seq 30); do busctl --system status org.roninos.Hub1 >/dev/null 2>&1 && break; sleep 1; done
  r=$(busctl --system call org.roninos.Hub1 /org/roninos/Hub1 org.roninos.Hub1 InstallDriver s nvidia)
  j=$(echo "$r" | sed -E 's/^s "(.*)"$/\1/')
  for _ in $(seq 1800); do
    r=$(busctl --system call org.roninos.Hub1 /org/roninos/Hub1 org.roninos.Hub1 JobStatus s "$j")
    case $r in "bbs true "*) break ;; esac
    sleep 1
  done
  kill "$h" 2>/dev/null || true; kill "$(cat /run/dbus/pid)" 2>/dev/null || true
  rm -f /usr/bin/uname; dpkg-divert --local --rename --remove /usr/bin/uname >/dev/null
  mv "$BATS_TEST_TMPDIR/all.conf" "$all"
  echo "$r"
  ls -R "/lib/modules/$old/updates" "/lib/modules/$k/updates" 2>&1 || true
  # the change held: 620 whole, built for the running kernel
  [[ $r == "bbs true true "* ]]
  run all_at packages/roninos-nvidia/mirror.list; echo "$output"; [ "$status" -eq 0 ]
  patched_620
  built_for_kernel 'Dual MIT/GPL'
  # and DKMS really left the older kernel without it
  ! ls /lib/modules/$old/updates/dkms/nvidia.ko* 2>/dev/null || false
}
