#!/usr/bin/env bats
# The Xbox Wireless Adapter (the USB dongle for Xbox One / Series controllers) works out of the box:
# xone-dkms (sid's, rebuilt) is its driver, roninos-xone fetches the firmware it needs from Microsoft
# the first time one is plugged in. Needs DEBS=<dir with built .debs>; run as root in the build
# container (tools/build/run.sh): it installs into it, DKMS build included.

# the build container has no udev, cabextract or gcab, and no apt lists (review 2026-12-17)
setup_file() {
  [ -z "${DEBS:-}" ] && return 0
  apt-get update -qq
  DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends cabextract gcab udev systemd curl ca-certificates >/dev/null
}
setup() { [ -n "${DEBS:-}" ] || skip "set DEBS to a directory of built packages"; W=$(mktemp -d); }
teardown() { rm -rf "$W"; }

IDS="02e6 02fe 02f9 091e"

# what xone's own install/firmware.sh pins for each adapter: the file inside Microsoft's .cab
pinned_bin() {
  case $1 in
    02e6) echo 080ce4091e53a4ef3e5fe29939f51fd91f46d6a88be6d67eb6e99a5723b3a223 ;;
    02fe) echo 48084d9fa53b9bb04358f3bb127b7495dc8f7bb0b3ca1437bd24ef2b6eabdf66 ;;
    02f9) echo 0023a7bae02974834500c665a281e25b1ba52c9226c84989f9084fa5ce591d9b ;;
    091e) echo e2710daf81e7b36d35985348f68a81d18bc537a2b0c508ffdfde6ac3eae1bad7 ;;
  esac
}

unpack() { x=$(mktemp -d); dpkg-deb -x "$(ls "$DEBS"/"$1"_*.deb)" "$x"; echo "$x"; }

# a fake /sys with one adapter plugged in: <pid> <driver of its interface or ""> [<pairing>]
adapter() {
  d="$W/sys/bus/usb/devices/1-4"; mkdir -p "$d" "$W/sys/bus/usb/drivers/xone-dongle" "$W/sys/bus/usb/drivers/mt76x2u"
  echo 045e > "$d/idVendor"; echo "$1" > "$d/idProduct"
  i="$W/sys/bus/usb/devices/1-4:1.0"; mkdir -p "$i"
  [ -z "$2" ] || ln -s "$W/sys/bus/usb/drivers/$2" "$i/driver"
  [ -z "${3:-}" ] || echo "$3" > "$i/pairing"
}

# a .cab like Microsoft's, made here (Microsoft's own may not be copied into this repository)
fake_cab() { # <file name in the cab> <content>
  mkdir -p "$W/cab"; printf '%s' "$2" > "$W/cab/$1"
  (cd "$W/cab" && gcab -c "$W/fw.cab" "$1")
}

# firmware.list with one line for <pid>, served from $W/fw.cab by a curl that copies it
fake_net() { # <pid> <file in cab> [<cab sha256>] [<bin sha256>]
  cs=${3:-$(sha256sum < "$W/fw.cab" | cut -c1-64)}; bs=${4:-$(sha256sum < "$W/cab/$2" | cut -c1-64)}
  echo "$1 https://catalog.s.download.windowsupdate.com/x/test.cab $cs $2 $bs" > "$W/list"
  mkdir -p "$W/bin"
  printf '#!/bin/sh\necho "$*" >> %s/curl.calls\nwhile [ $# -gt 1 ]; do [ "$1" = -o ] && o=$2; shift; done\ncp %s/fw.cab "$o"\n' "$W" "$W" > "$W/bin/curl"
  printf '#!/bin/sh\necho "$*" >> %s/modprobe.calls\n' "$W" > "$W/bin/modprobe"
  chmod +x "$W/bin/curl" "$W/bin/modprobe"
}

fetch() { # runs roninos-xone's firmware fetcher against the fake /sys
  run env PATH="$W/bin:$PATH" RONINOS_SYSFS="$W/sys" RONINOS_FIRMWARE="$W/fw" RONINOS_XONE_LIST="${LIST:-$W/list}" \
    RONINOS_XONE_TRIES="${TRIES:-1}" RONINOS_XONE_WAIT=0 RONINOS_XONE_SETTLE=0 sh "$x/usr/lib/roninos/xone-firmware"
}

@test "xone-dkms is sid's driver rebuilt for RoninOS, for every Xbox Wireless Adapter, and blacklists nothing" {
  [ "$(ls "$DEBS" | grep -c '^xone-dkms_.*~roninos13+1_all\.deb$')" -eq 1 ]
  x=$(unpack xone-dkms)
  s=$(ls -d "$x"/usr/src/xone-*); [ -f "$s/dkms.conf" ]
  grep -q 'BUILT_MODULE_NAME\[.*\]="xone_dongle"' "$s/dkms.conf"
  for p in $IDS; do grep -q "USB_DEVICE(0x045e, 0x$p)" "$s/transport/dongle.c"; done
  # Debian's package blacklists xpad (Xbox 360 controllers) and mt76x2u (MT7612U WiFi adapters) on every PC
  run grep -rls '^[[:space:]]*blacklist' "$x/etc" "$x/usr/lib/modprobe.d"
  [ -z "$output" ] || { echo "blacklists: $output"; false; }
  grep -q 'GPL-2' "$x/usr/share/doc/xone-dkms/copyright"
}

@test "roninos-xone: xone_dongle loads before the WiFi driver that lists two of the adapters, udev fetches the firmware" {
  d=$(dpkg-deb -f "$(ls "$DEBS"/roninos-xone_*_all.deb)" Depends)
  for p in xone-dkms cabextract curl kmod; do [[ ", $d," == *", $p"[\ ,]* ]] || { echo "no $p in: $d"; false; }; done
  x=$(unpack roninos-xone)
  [ "$(grep -v '^#' "$x/usr/lib/modprobe.d/roninos-xone.conf")" = "softdep mt76x2u pre: xone_dongle" ]
  r="$x/usr/lib/udev/rules.d/70-roninos-xone.rules"
  udevadm verify --no-style "$r"
  for p in $IDS; do grep -q "$p" "$r"; done
  grep -q 'ENV{SYSTEMD_WANTS}+="roninos-xone-firmware.service"' "$r"; grep -q 'TAG+="systemd"' "$r"
  grep -q 'ACTION!="remove"' "$r"   # a tag set on add only is dropped by the bind uevent after it
  u="$x/usr/lib/systemd/system/roninos-xone-firmware.service"
  grep -qx 'ExecStart=/usr/lib/roninos/xone-firmware' "$u"; grep -qx 'After=network-online.target' "$u"
  sh -n "$x/usr/lib/roninos/xone-firmware"
  # one line per adapter, with what xone pins for the firmware inside Microsoft's file
  for p in $IDS; do
    l=$(awk -v p="$p" '$1 == p' "$x/usr/share/roninos-xone/firmware.list")
    [[ $l == "$p https://catalog.s.download.windowsupdate.com/"*".cab "* ]]
    [ "$(echo "$l" | awk '{print $5}')" = "$(pinned_bin "$p")" ]
  done
  [ "$(grep -cv '^#' "$x/usr/share/roninos-xone/firmware.list")" -eq 4 ]
}

@test "the firmware comes from Microsoft at first use: nothing of Microsoft's is in a package" {
  for f in "$DEBS"/xone-dkms_*.deb "$DEBS"/roninos-xone_*.deb; do
    run sh -c "dpkg-deb -c '$f' | grep -iE 'xone_dongle_[0-9a-f]{4}\.bin|FW_ACC|\.cab$'"
    [ "$status" -eq 1 ] || { echo "$output"; false; }
  done
}

@test "plugging an adapter in downloads its firmware, checks both sha256 and hands the adapter to its driver again" {
  x=$(unpack roninos-xone)
  fake_cab FW_ACC_00U.bin "firmware for 02fe"; fake_net 02fe FW_ACC_00U.bin
  adapter 02fe xone-dongle 0          # the driver gave up waiting for the file (pairing 0)
  fetch; echo "$output"
  [ "$status" -eq 0 ]
  [ "$(cat "$W/fw/xone_dongle_02fe.bin")" = "firmware for 02fe" ]
  grep -q 'https://catalog.s.download.windowsupdate.com/x/test.cab' "$W/curl.calls"
  [ "$(cat "$W/sys/bus/usb/drivers/xone-dongle/unbind")" = "1-4:1.0" ]
  [ "$(cat "$W/sys/bus/usb/drivers/xone-dongle/bind")" = "1-4:1.0" ]
  grep -qx 'xone_dongle' "$W/modprobe.calls"
  # plugged in again: the file is there, nothing is downloaded or rebound
  rm "$W/curl.calls" "$W/sys/bus/usb/drivers/xone-dongle/unbind" "$W/sys/bus/usb/drivers/xone-dongle/bind"
  fetch; [ "$status" -eq 0 ]
  [ ! -e "$W/curl.calls" ]; [ ! -e "$W/sys/bus/usb/drivers/xone-dongle/bind" ]
}

@test "a driver that found the firmware by itself (pairing on) is left alone; an adapter with no driver yet is bound" {
  x=$(unpack roninos-xone)
  fake_cab FW_ACC_00U.bin "fw"; fake_net 02e6 FW_ACC_00U.bin
  adapter 02e6 xone-dongle 1
  fetch; [ "$status" -eq 0 ]; [ -s "$W/fw/xone_dongle_02e6.bin" ]
  [ ! -e "$W/sys/bus/usb/drivers/xone-dongle/unbind" ]; [ ! -e "$W/sys/bus/usb/drivers/xone-dongle/bind" ]
  rm -rf "$W/sys" "$W/fw"; adapter 02e6 ""
  fetch; [ "$status" -eq 0 ]
  [ ! -e "$W/sys/bus/usb/drivers/xone-dongle/unbind" ]
  [ "$(cat "$W/sys/bus/usb/drivers/xone-dongle/bind")" = "1-4:1.0" ]
}

@test "a file that is not the pinned one is never installed: the .cab, or the firmware inside it" {
  x=$(unpack roninos-xone)
  fake_cab FW_ACC_00U.bin "fw"; adapter 02e6 xone-dongle 0
  fake_net 02e6 FW_ACC_00U.bin 0000000000000000000000000000000000000000000000000000000000000000
  fetch; echo "$output"
  [ "$status" -ne 0 ]; [[ $output == *"Microsoft's file is not the pinned one"* ]]
  [ ! -e "$W/fw/xone_dongle_02e6.bin" ]; [ ! -e "$W/sys/bus/usb/drivers/xone-dongle/bind" ]
  fake_net 02e6 FW_ACC_00U.bin "" 1111111111111111111111111111111111111111111111111111111111111111
  fetch; echo "$output"
  [ "$status" -ne 0 ]; [[ $output == *"FW_ACC_00U.bin in Microsoft's file is not the pinned one"* ]]
  [ ! -e "$W/fw/xone_dongle_02e6.bin" ]
  [ -z "$(ls -A "$W/fw" 2>/dev/null)" ]
}

@test "without internet nothing fails and boot waits for nothing: the log says it is tried again once online" {
  x=$(unpack roninos-xone)
  adapter 091e xone-dongle 0
  # real curl, with no way out: it fails as it does on a PC without network
  run env https_proxy=http://127.0.0.1:9 RONINOS_SYSFS="$W/sys" RONINOS_FIRMWARE="$W/fw" \
    RONINOS_XONE_LIST="$x/usr/share/roninos-xone/firmware.list" RONINOS_XONE_TRIES=2 RONINOS_XONE_WAIT=0 \
    RONINOS_XONE_SETTLE=0 sh "$x/usr/lib/roninos/xone-firmware"
  echo "$output"
  [ "$status" -eq 0 ]; [[ $output == *"tried again when the PC goes online"* ]]
  [ ! -e "$W/fw/xone_dongle_091e.bin" ]
  # the service is only pulled in by the adapter's udev rule: no [Install], nothing ordered after it
  u="$x/usr/lib/systemd/system/roninos-xone-firmware.service"
  ! grep -qE '^\[Install\]|^(Before|RequiredBy|WantedBy)=' "$u" || false
  grep -qx 'Type=oneshot' "$u"
  # and systemd accepts the unit as written
  mkdir -p /usr/lib/roninos; cp "$x/usr/lib/roninos/xone-firmware" /usr/lib/roninos/
  run systemd-analyze verify "$u"; echo "$output"; [ "$status" -eq 0 ]
}

@test "an adapter that waited offline (or one built into the PC) gets its firmware when the PC goes online" {
  x=$(unpack roninos-xone)
  h="$x/usr/lib/NetworkManager/dispatcher.d/90-roninos-xone"; [ -x "$h" ]; sh -n "$h"
  mkdir -p "$W/bin"; printf '#!/bin/sh\necho "$*" >> %s/systemctl.calls\n' "$W" > "$W/bin/systemctl"; chmod +x "$W/bin/systemctl"
  for a in up connectivity-change; do PATH="$W/bin:$PATH" sh "$h" wlan0 "$a"; done
  [ "$(grep -c '^start --no-block roninos-xone-firmware.service$' "$W/systemctl.calls")" -eq 2 ]
  for a in down pre-up dhcp4-change; do PATH="$W/bin:$PATH" sh "$h" wlan0 "$a"; done
  [ "$(wc -l < "$W/systemctl.calls")" -eq 2 ]
}

@test "an adapter the WiFi driver took is not touched; the log says to unplug it and plug it in again" {
  x=$(unpack roninos-xone)
  fake_cab FW_ACC_00U.bin "fw"; fake_net 02e6 FW_ACC_00U.bin
  adapter 02e6 mt76x2u
  fetch; echo "$output"
  [[ $output == *mt76x2u* ]]; [[ $output == *"plug"* ]]
  [ ! -e "$W/sys/bus/usb/drivers/mt76x2u/unbind" ]; [ ! -e "$W/sys/bus/usb/drivers/xone-dongle/bind" ]
}

@test "other USB devices, and Microsoft devices that are not the adapter, are left alone" {
  x=$(unpack roninos-xone)
  fake_cab FW_ACC_00U.bin "fw"; fake_net 02e6 FW_ACC_00U.bin
  adapter 0b12 ""   # an Xbox Series controller on a cable
  mkdir -p "$W/sys/bus/usb/devices/2-1"; echo 046d > "$W/sys/bus/usb/devices/2-1/idVendor"; echo 02e6 > "$W/sys/bus/usb/devices/2-1/idProduct"
  fetch; [ "$status" -eq 0 ]
  [ ! -e "$W/curl.calls" ]; [ -z "$(ls -A "$W/fw" 2>/dev/null)" ]
}

@test "Microsoft's real files download and match every pin (the real path a PC takes)" {
  [ -z "${OFFLINE:-}" ] || skip "needs the network"
  x=$(unpack roninos-xone)
  for p in $IDS; do
    rm -rf "$W/sys"; adapter "$p" xone-dongle 1
    run env RONINOS_SYSFS="$W/sys" RONINOS_FIRMWARE="$W/fw" RONINOS_XONE_LIST="$x/usr/share/roninos-xone/firmware.list" \
      RONINOS_XONE_WAIT=0 RONINOS_XONE_SETTLE=0 sh "$x/usr/lib/roninos/xone-firmware"
    echo "$output"; [ "$status" -eq 0 ]
    [ "$(sha256sum < "$W/fw/xone_dongle_$p.bin" | cut -c1-64)" = "$(pinned_bin "$p")" ]
  done
}

@test "xone comes built for the RoninOS kernel, and DKMS builds it for a kernel it does not; modprobe takes the softdep" {
  rm -f /etc/apt/apt.conf.d/docker-clean
  R=$(mktemp -d); chmod 755 "$R"
  cp "$DEBS"/xone-dkms_*.deb "$DEBS"/roninos-xone_*.deb "$DEBS"/roninos-xone-modules*.deb "$R"/
  cp "$DEBS"/linux-*.deb "$R"/ 2>/dev/null || true   # the kernel RoninOS serves, as the gate allows
  (cd "$R" && dpkg-scanpackages --multiversion . /dev/null > Packages 2>/dev/null)
  echo "deb [trusted=yes] copy:$R ./" > /etc/apt/sources.list.d/roninos-test.list
  printf 'Types: deb\nURIs: http://deb.debian.org/debian\nSuites: trixie-backports\nComponents: main contrib non-free non-free-firmware\nSigned-By: /usr/share/keyrings/debian-archive-keyring.pgp\n' > /etc/apt/sources.list.d/backports.sources
  cp packages/roninos-branding/files/preferences.d/roninos /etc/apt/preferences.d/
  apt-get update -qq
  run env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends linux-headers-roninos roninos-xone
  [ "$status" -eq 0 ] || { echo "$output" | tail -n 40; false; }
  k=$(dpkg-query -W -f='${Depends}' linux-headers-roninos | grep -o 'linux-headers-[^ ,]*' | sed 's/^linux-headers-//' | head -n1)
  echo "kernel $k"; [[ $k == 7.* ]]
  for m in xone_gip xone_dongle xone_wired xone_gip_gamepad; do
    f=$(find /lib/modules/$k -name "$m.ko*" | head -n1); [ -n "$f" ] || { echo "no $m for $k"; false; }
    dpkg -S "$f" | grep -q "^roninos-xone-modules-$k:" || { echo "$f was built here"; false; }
  done
  # as on a kernel RoninOS gives no modules for: without the mark and the files, DKMS builds them
  w=$(mktemp -d); mv /usr/share/roninos-modules /lib/modules/$k/updates/dkms "$w"/
  v=$(basename /usr/src/xone-*); run dkms install -m xone -v "${v#xone-}" -k "$k"
  [ "$status" -eq 0 ] || { echo "$output" | tail -n 40; false; }
  for m in xone_gip xone_dongle xone_wired xone_gip_gamepad; do ls /lib/modules/$k/updates/dkms/$m.ko*; done
  a=$(modinfo -F alias "$(find /lib/modules/$k -name 'xone_dongle.ko*' | head -n1)")
  for p in 02E6 02FE 02F9 091E; do grep -q "^usb:v045Ep${p}d" <<<"$a"; done
  # why the softdep is needed: the kernel's WiFi driver lists two of the adapters too
  if [ -f /lib/modules/$k/modules.alias ]; then grep -q 'usb:v045Ep02E6d.* mt76x2u$' /lib/modules/$k/modules.alias; fi
  modprobe -S "$k" -c | grep -qx 'softdep mt76x2u pre: xone_dongle'
  # installing the driver must not make any other driver unloadable
  ! modprobe -S "$k" -c | grep -qE '^blacklist (xpad|mt76x2u)$' || false
}

@test "an update with every built driver makes the modules' index once, and the initramfs only if someone put a driver there" {
  k=$(dpkg-deb -f "$DEBS"/linux-headers-roninos_*.deb Depends | grep -o 'linux-headers-[^ ,]*-roninos'); k=${k#linux-headers-}
  mkdir -p "$W/bin" "$W/root" "$W/initramfs-tools"
  # the real packages' scripts, on a folder of this test's
  printf '#!/bin/sh\necho depmod >> %s/log\nsleep 0.1\ncd %s/root/lib/modules/$2 && find updates -name "*.ko.xz" -printf "%%p:\\n" > modules.dep\n' "$W" "$W" > "$W/bin/depmod"
  printf '#!/bin/sh\necho initramfs >> %s/log\n' "$W" > "$W/bin/dpkg-trigger"; printf '#!/bin/sh\n' > "$W/bin/update-initramfs"
  chmod +x "$W/bin/"*
  for m in nvidia xone xpadneo v4l2loopback broadcom; do
    deb=$(ls "$DEBS/roninos-$m-modules-$k"_*.deb); dpkg-deb -x "$deb" "$W/root"
    dpkg-deb -I "$deb" postinst | sed "s,/lib/modules,$W/root/lib/modules,g; s,/etc/initramfs-tools,$W/initramfs-tools,g" > "$W/$m"
  done
  touch "$W/root/lib/modules/$k/modules.order"
  all() { : > "$W/log"; for m in nvidia xone xpadneo v4l2loopback broadcom; do PATH="$W/bin:$PATH" sh -e "$W/$m" configure || return 1; done; sort "$W/log" | uniq -c | xargs; }
  run all; echo "$output"; [ "$status" -eq 0 ]; [ "$output" = "1 depmod" ]
  run all; [ -z "$output" ]
  # a new version of one, with the same names: the index is made again, once
  sleep 0.1; f=$W/root/lib/modules/$k/updates/dkms/nvidia.ko.xz; cp "$f" "$f.new"; mv "$f.new" "$f"
  run all; [ "$output" = "1 depmod" ]
  # an index that has not all of them, or one from the future
  sed -i /xpadneo/d "$W/root/lib/modules/$k/modules.dep"; run all; [ "$output" = "1 depmod" ]
  touch -d '+1 year' "$W/root/lib/modules/$k/modules.dep"; run all; [ "$output" = "1 depmod" ]
  # no index at all
  rm "$W/root/lib/modules/$k/modules.dep"; run all; [ "$output" = "1 depmod" ]
  # Nvidia's driver loaded early, as some guides say (the names with _ too), and a line that is only a comment
  printf '# xone_dongle\nnvidia_drm modeset=1\n' > "$W/initramfs-tools/modules"; run all; [ "$output" = "1 initramfs" ]
}

# <deb> as an older version of its driver had it: the -dkms package's source and scripts, or the mark that says
# which version the built modules are of
older() {
  local x c n m v old; x=$(mktemp -d); dpkg-deb -R "$1" "$x"
  c=$(ls "$x"/usr/src/*/dkms.conf 2>/dev/null || true)
  if [ -n "$c" ]; then
    n=$(basename "$(dirname "$c")"); m=$(bash -c '. "$1" >/dev/null 2>&1; echo "$PACKAGE_NAME"' _ "$c"); v=${n#"$m"-}
    mv "$x/usr/src/$n" "$x/usr/src/$m-0.1"
    sed -i "s/${v//./\\.}/0.1/g" "$x/usr/src/$m-0.1/dkms.conf" "$x"/DEBIAN/p[or]*[mt]
  fi
  for n in "$x"/usr/share/roninos-modules/*/*; do [ ! -f "$n" ] || mv "$n" "$(dirname "$n")/$(basename "$n" | sed 's/-[^-]*$//')-0.1"; done
  # a version just below the driver's: dkms refuses to be with a very old broadcom-sta-dkms
  v=$(dpkg-deb -f "$1" Version); case $v in *+k[0-9]*) old=${v%+k*}~old+k${v##*+k} ;; *) old=$v~old ;; esac
  sed -i -E "/^Breaks:/d; s/^Version: .*/Version: $old/; s/^(Depends: roninos-[a-z0-9-]+-modules-[^ ]*) .*/\\1 (= $old)/" "$x/DEBIAN/control"
  rm -f "$x/DEBIAN/md5sums"; dpkg-deb -b -Znone "$x" "$2" >/dev/null; rm -rf "$x"
}

@test "a new version of a driver compiles nothing on a PC that keeps the kernel before: it comes built for both" {
  rm -f /etc/apt/apt.conf.d/docker-clean; export DEBIAN_FRONTEND=noninteractive
  k=$(dpkg-deb -f "$DEBS"/linux-headers-roninos_*.deb Depends | grep -o 'linux-headers-[^ ,]*-roninos'); k=${k#linux-headers-}
  p=$(sed -n 's/^.*\/linux-headers-\([^_]*\)_.*dest = "fetched\/linux-headers-previous.deb".*/\1/p' versions.toml)
  [ -n "$p" ]; [ "$p" != "$k" ]
  printf 'Types: deb\nURIs: http://deb.debian.org/debian\nSuites: trixie-backports\nComponents: main contrib non-free non-free-firmware\nSigned-By: /usr/share/keyrings/debian-archive-keyring.pgp\n' > /etc/apt/sources.list.d/backports.sources
  sed -i 's/^Components: main$/Components: main contrib non-free non-free-firmware/' /etc/apt/sources.list.d/debian.sources
  cp packages/roninos-branding/files/preferences.d/roninos /etc/apt/preferences.d/
  # nothing of the tests before: one had DKMS build xone here
  apt-get purge -y -qq 'xone-dkms*' 'roninos-xone*' >/dev/null 2>&1 || true
  rm -rf /usr/share/roninos-modules /lib/modules/*/updates
  A=$(mktemp -d) B=$(mktemp -d); chmod 755 "$A" "$B"
  # the two kernels: no more of them than DKMS looks at to build (the headers' folder)
  for v in "$p" "$k"; do for t in image headers; do
    x=$(mktemp -d); mkdir -p "$x/DEBIAN"; [ $t = image ] || mkdir -p "$x/lib/modules/$v/build/include"
    printf 'Package: linux-%s-%s\nVersion: 1\nArchitecture: amd64\nMaintainer: t <t@t>\nProvides: linux-%s-generic\nDescription: t\n' $t "$v" $t > "$x/DEBIAN/control"
    dpkg-deb -b "$x" "$A/linux-$t-${v}_1_amd64.deb" >/dev/null; cp "$A/linux-$t-${v}_1_amd64.deb" "$B/"
  done; done
  dkmsof() { case $1 in nvidia) echo nvidia-kernel-open-dkms ;; nvidia-legacy) echo nvidia-kernel-dkms ;; broadcom) echo broadcom-sta-dkms ;; *) echo "$1-dkms" ;; esac; }
  for m in nvidia nvidia-legacy xone xpadneo v4l2loopback broadcom; do
    for f in "$DEBS/$(dkmsof $m)"_*.deb "$DEBS/roninos-$m-modules"_*.deb "$DEBS/roninos-$m-modules-$k"_*.deb "$DEBS/roninos-$m-modules-$p"_*.deb; do
      cp "$f" "$B/"; older "$f" "$A/$(dpkg-deb -f "$f" Package)_old_amd64.deb"
    done
  done
  serve() { (cd "$1" && dpkg-scanpackages --multiversion . /dev/null > Packages 2>/dev/null); echo "deb [trusted=yes] file:$1 ./" > /etc/apt/sources.list.d/roninos-test.list; apt-get update -qq; }
  for set in "nvidia xone xpadneo v4l2loopback broadcom" nvidia-legacy; do
    # what Nvidia's -dkms package asks for, of its branch, the same in both
    v=$(dpkg-deb -f "$DEBS/$(dkmsof "${set%% *}")"_*.deb Version); echo "== $set"
    for n in firmware-nvidia-gsp nvidia-kernel-support nvidia-modprobe; do
      rm -f "$A/$n"_* "$B/$n"_*; cp "$DEBS/${n}_${v%%.*}".*.deb "$A/"; cp "$DEBS/${n}_${v%%.*}".*.deb "$B/"
    done
    serve "$A"
    want="linux-image-$p linux-headers-$p linux-image-$k linux-headers-$k"
    for m in $set; do want+=" $(dkmsof $m) roninos-$m-modules roninos-$m-modules-$k roninos-$m-modules-$p"; done
    run apt-get install -y --allow-downgrades --no-install-recommends $want
    [ "$status" -eq 0 ] || { echo "$output" | tail -n 40; false; }
    [ -z "$(dkms status | grep -v ': added$')" ]
    for m in $set; do for v in "$p" "$k"; do dpkg-query -L "roninos-$m-modules-$v" | grep -q "^/usr/share/roninos-modules/$v/.*-0\.1$"; done; done
    serve "$B"
    # one driver's update alone, chosen in RoninHub: the modules for the other kernel come with it
    first=${set%% *}
    run apt-get install -s --no-remove --only-upgrade "$(dkmsof "$first")" "roninos-$first-modules"
    grep -q "^Inst roninos-$first-modules-$p " <<<"$output"
    run apt-get -y -o Dpkg::Options::=--force-confold --no-remove full-upgrade
    [ "$status" -eq 0 ] || { echo "$output" | tail -n 60; false; }
    ! grep -E 'Building module|Cleaning build area' <<<"$output" || false
    [ -z "$(dkms status | grep -v ': added$')" ]
    for m in $set; do for v in "$p" "$k"; do
      new=$(dpkg-deb -f "$DEBS/roninos-$m-modules-$v"_*.deb Version)
      [ "$(dpkg-query -W -f='${db:Status-Abbrev}${Version}' "roninos-$m-modules-$v")" = "ii $new" ]
      dpkg --verify "roninos-$m-modules-$v"
    done; done
    apt-get purge -y -qq $(for m in $set; do echo "$(dkmsof $m) roninos-$m-modules roninos-$m-modules-$k roninos-$m-modules-$p"; done) \
      firmware-nvidia-gsp $(dpkg-query -W -f='${Package}\n' nvidia-kernel-support nvidia-modprobe 2>/dev/null) >/dev/null
  done
}

@test "Secure Boot refusing the adapter's driver is said with how to turn it off, and leaves no failed service at every start (audit 18 Dec)" {
  x=$(unpack roninos-xone)
  fake_cab FW_ACC_00U.bin "fw"; fake_net 02e6 FW_ACC_00U.bin
  printf '#!/bin/sh\necho "$*" >> %s/modprobe.calls\necho "modprobe: ERROR: Key was rejected by service" >&2\nexit 1\n' "$W" > "$W/bin/modprobe"
  v="$W/sb"; printf '\x06\x00\x00\x00\x01' > "$v"
  xf() { run env PATH="$W/bin:$PATH" RONINOS_SYSFS="$W/sys" RONINOS_FIRMWARE="$W/fw" RONINOS_XONE_LIST="$W/list" \
    RONINOS_XONE_TRIES=1 RONINOS_XONE_WAIT=0 RONINOS_XONE_SETTLE=0 RONINOS_SECUREBOOT_VAR="$v" sh "$x/usr/lib/roninos/xone-firmware"; }
  # 02e6/02fe: the WiFi driver took it
  adapter 02e6 mt76x2u
  xf; echo "$output"
  [ "$status" -eq 0 ]
  [[ $output == *"Turn Secure Boot off in the firmware settings"* ]]
  [[ $output != *"mokutil"* ]]
  # 02f9/091e: no driver takes it at all; it said nothing before, and downloaded the firmware for nothing
  rm -rf "$W/sys"; printf '091e https://catalog.s.download.windowsupdate.com/x/test.cab 0 FW_ACC_00U.bin 0\n' > "$W/list"
  adapter 091e ""
  xf; echo "$output"
  [ "$status" -eq 0 ]
  [[ $output == *"Turn Secure Boot off in the firmware settings"* ]]
  [ ! -e "$W/curl.calls" ]
  # Secure Boot off (the driver loads): the old advice for a taken adapter
  fake_net 02e6 FW_ACC_00U.bin; printf '#!/bin/sh\nexit 0\n' > "$W/bin/modprobe"; rm -rf "$W/sys"; adapter 02e6 mt76x2u
  xf
  [[ $output == *"plug it in again"* ]]
}

@test "with Secure Boot on the adapter's driver cannot load: the log says so instead of 'plug it in again' (audit 17 Dec)" {
  # xone is a DKMS module, signed with the PC's own key, which Secure Boot does not know
  x=$(unpack roninos-xone)
  fake_cab FW_ACC_00U.bin "fw"; fake_net 02e6 FW_ACC_00U.bin
  printf '#!/bin/sh\necho "modprobe: ERROR: could not insert '"'"'xone_dongle'"'"': Key was rejected by service" >&2\nexit 1\n' > "$W/bin/modprobe"   # Secure Boot refuses it
  adapter 02e6 mt76x2u
  v="$W/sb"; printf '\x06\x00\x00\x00\x01' > "$v"
  run env PATH="$W/bin:$PATH" RONINOS_SYSFS="$W/sys" RONINOS_FIRMWARE="$W/fw" RONINOS_XONE_LIST="$W/list" \
    RONINOS_XONE_TRIES=1 RONINOS_XONE_WAIT=0 RONINOS_XONE_SETTLE=0 RONINOS_SECUREBOOT_VAR="$v" sh "$x/usr/lib/roninos/xone-firmware"
  echo "$output"
  [[ $output == *"Secure Boot"* ]]
  [[ $output != *"plug it in again"* ]]
  # the kernel's other refusal of an unsigned driver (ENOKEY, lockdown): the same advice (audit 18 Dec)
  printf '#!/bin/sh\necho "modprobe: ERROR: could not insert '"'"'xone_dongle'"'"': Required key not available" >&2\nexit 1\n' > "$W/bin/modprobe"
  run env PATH="$W/bin:$PATH" RONINOS_SYSFS="$W/sys" RONINOS_FIRMWARE="$W/fw" RONINOS_XONE_LIST="$W/list" \
    RONINOS_XONE_TRIES=1 RONINOS_XONE_WAIT=0 RONINOS_XONE_SETTLE=0 RONINOS_SECUREBOOT_VAR="$v" sh "$x/usr/lib/roninos/xone-firmware"
  [[ $output == *"Secure Boot"* ]] || { echo "$output"; false; }
  # Secure Boot off: the advice that helps then
  printf '\x06\x00\x00\x00\x00' > "$v"
  run env PATH="$W/bin:$PATH" RONINOS_SYSFS="$W/sys" RONINOS_FIRMWARE="$W/fw" RONINOS_XONE_LIST="$W/list" \
    RONINOS_XONE_TRIES=1 RONINOS_XONE_WAIT=0 RONINOS_XONE_SETTLE=0 RONINOS_SECUREBOOT_VAR="$v" sh "$x/usr/lib/roninos/xone-firmware"
  [[ $output == *"plug it in again"* ]]
}

@test "an adapter id is compared as text: 2e06 or 20e5 is not the listed 02e6 (audit 18 Dec)" {
  x=$(unpack roninos-xone); W=$(mktemp -d)
  fake_cab FW_ACC_00U.bin "fw"; fake_net 02e6 FW_ACC_00U.bin
  for other in 2e06 20e5 2e6; do
    rm -rf "$W/sys"; adapter "$other" xone-dongle 0
    fetch
    [ "$status" -eq 0 ]
    [ ! -e "$W/curl.calls" ] || { echo "$other was taken for 02e6"; false; }
  done
}

@test "installing or upgrading roninos-xone never waits for a firmware download (audit 18 Dec)" {
  # dh's own start would run the service and hold dpkg for up to a minute, offline included;
  # the postinst starts it with --no-block instead
  x=$(mktemp -d); dpkg-deb -e "$(ls "$DEBS"/roninos-xone_*.deb)" "$x"
  ! grep -q 'deb-systemd-invoke' "$x/postinst" || false
  grep -q 'systemctl start --no-block roninos-xone-firmware.service' "$x/postinst"
}

@test "the firmware is saved under the very name the driver asks for, for every adapter listed (audit 18 Dec)" {
  x=$(unpack xone-dkms); s=$(ls -d "$x"/usr/src/xone-*)
  # the driver asks for xone_dongle_<its usb product id, 4 lowercase hex digits>.bin
  grep -q 'sprintf(fwname, "xone_dongle_%04x.bin", fw_product);' "$s/transport/dongle.c"
  y=$(unpack roninos-xone)
  grep -q 'mv -f "$FW/.xone_dongle_$pid.bin.new" "$FW/xone_dongle_$pid.bin"' "$y/usr/lib/roninos/xone-firmware"
  n=0
  while read -r p _; do
    case $p in ''|'#'*) continue ;; esac
    [[ $p =~ ^[0-9a-f]{4}$ ]] || { echo "not 4 lowercase hex digits: $p"; false; }
    [ "$(printf 'xone_dongle_%04x.bin' "0x$p")" = "xone_dongle_$p.bin" ]
    grep -q "USB_DEVICE(0x045e, 0x$p)" "$s/transport/dongle.c" || { echo "the driver does not take 045e:$p"; false; }
    n=$((n + 1))
  done < "$y/usr/share/roninos-xone/firmware.list"
  [ "$n" -eq 4 ]
}

@test "a driver that is missing (DKMS not built yet), not refused, is not blamed on Secure Boot (audit 18 Dec)" {
  x=$(unpack roninos-xone)
  fake_cab FW_ACC_00U.bin "fw"; fake_net 02e6 FW_ACC_00U.bin
  printf '#!/bin/sh\necho "modprobe: FATAL: Module xone_dongle not found in directory /lib/modules/7.3.4" >&2\nexit 1\n' > "$W/bin/modprobe"
  adapter 02e6 mt76x2u
  v="$W/sb"; printf '\x06\x00\x00\x00\x01' > "$v"
  run env PATH="$W/bin:$PATH" RONINOS_SYSFS="$W/sys" RONINOS_FIRMWARE="$W/fw" RONINOS_XONE_LIST="$W/list" \
    RONINOS_XONE_TRIES=1 RONINOS_XONE_WAIT=0 RONINOS_XONE_SETTLE=0 RONINOS_SECUREBOOT_VAR="$v" sh "$x/usr/lib/roninos/xone-firmware"
  echo "$output"
  [[ $output != *"mokutil"* ]]
  [[ $output == *"plug it in again"* ]]
}
