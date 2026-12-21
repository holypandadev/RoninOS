#!/usr/bin/env bats
# roninos-install-probe: which disks the installer offers, and what it knows about Windows on them.
# Runs the real script against fake lsblk/findmnt/parted/ntfsresize/mdir.

setup() {
  probe="$BATS_TEST_DIRNAME/../packages/roninos-installer/backend/roninos-install-probe"
  fake=$(mktemp -d); export PATH="$fake:$PATH" RONINOS_PROBE_NO_SUDO=1
  G=$((1024 ** 3))
  # sda: the live USB stick (64 GB); nvme0n1: Windows 11 (1 TB); vdb: blank (100 GB); vdc: too small (20 GB)
  cat > "$fake/lsblk.json" <<EOF
{"blockdevices":[
 {"name":"sda","path":"/dev/sda","type":"disk","size":$((64*G)),"model":"USB Stick","rota":false,"rm":true,
  "children":[{"name":"sda1","path":"/dev/sda1","type":"part","size":$((64*G)),"fstype":"iso9660","start":0}]},
 {"name":"nvme0n1","path":"/dev/nvme0n1","type":"disk","size":$((1000*G)),"model":"Samsung 980 PRO  ","rota":false,"rm":false,
  "children":[
   {"name":"nvme0n1p1","path":"/dev/nvme0n1p1","type":"part","size":$((100*1024*1024)),"fstype":"vfat","parttype":"C12A7328-F81F-11D2-BA4B-00A0C93EC93B","start":2048},
   {"name":"nvme0n1p2","path":"/dev/nvme0n1p2","type":"part","size":$((16*1024*1024)),"parttype":"e3c9e316-0b5c-4db8-817d-f92df00215ae","start":206848},
   {"name":"nvme0n1p3","path":"/dev/nvme0n1p3","type":"part","size":$((990*G)),"fstype":"ntfs","parttype":"ebd0a0a2-b9e5-4433-87c0-68b6b72699c7","start":239616}]},
 {"name":"vdb","path":"/dev/vdb","type":"disk","size":$((100*G)),"model":null,"rota":true,"rm":false},
 {"name":"vdc","path":"/dev/vdc","type":"disk","size":$((20*G)),"model":"Small","rota":true,"rm":false},
 {"name":"vdd","path":"/dev/vdd","type":"disk","size":$((500*G)),"model":"Linux disk","rota":false,"rm":false,
  "children":[
   {"name":"vdd1","path":"/dev/vdd1","type":"part","size":$((512*1024*1024)),"fstype":"vfat","parttype":"c12a7328-f81f-11d2-ba4b-00a0c93ec93b","start":2048},
   {"name":"vdd2","path":"/dev/vdd2","type":"part","size":$((400*G)),"fstype":"crypto_LUKS","start":1050624},
   {"name":"vdd3","path":"/dev/vdd3","type":"part","size":$((90*G)),"fstype":"ext4","start":839911424}]},
 {"name":"vde","path":"/dev/vde","type":"disk","size":$((200*G)),"model":"Work disk","rota":false,"rm":false,
  "children":[
   {"name":"vde1","path":"/dev/vde1","type":"part","size":$((150*G)),"fstype":"BitLocker","start":2048},
   {"name":"vde2","path":"/dev/vde2","type":"part","size":$((50*G)),"fstype":null,"start":314574848}]},
 {"name":"zram0","path":"/dev/zram0","type":"disk","size":$((100*G)),"model":null,"rota":false,"rm":false},
 {"name":"sr0","path":"/dev/sr0","type":"rom","size":$((3*G)),"model":"DVD","rota":true,"rm":true}]}
EOF
  cat > "$fake/lsblk" <<'EOF'
#!/bin/sh
case "$*" in *-J*) cat "$(dirname "$0")/lsblk.json" ;; *PKNAME*/dev/sda1*) echo sda ;; "-s -lnpo NAME,TYPE /dev/sda1") printf '/dev/sda1 part\n/dev/sda disk\n' ;; *) exit 1 ;; esac
EOF
  printf '#!/bin/sh\n[ "$3" = /run/live/medium ] && echo /dev/sda1\n' > "$fake/findmnt"
  printf '#!/bin/sh\ncase "$*" in *bootmgfw*) [ "$3" = /dev/nvme0n1p1 ] ;; *) exit 1 ;; esac\n' > "$fake/mdir"
  # 312 GB in use; 0 free after Windows' partition
  printf '#!/bin/sh\necho "You might resize at %s bytes or 312000 MB (freeing 678000 MB)."\n' $((312*G)) > "$fake/ntfsresize"
  # no hiberfil.sys: Windows was shut down fully
  printf '#!/bin/sh\nexit 1\n' > "$fake/ntfscat"
  printf '#!/bin/sh\necho "BYT;"\n' > "$fake/parted"
  chmod +x "$fake"/*
}

teardown() { rm -rf "$fake"; }

disk() { jq -c --arg p "$1" '.disks[] | select(.path == $p)' <<<"$output"; }

@test "the installer never offers the live USB stick it runs from, nor disks too small, zram or DVDs" {
  run "$probe"
  [ "$status" -eq 0 ]
  [ "$(jq -r '[.disks[].path] | join(" ")' <<<"$output")" = "/dev/nvme0n1 /dev/vdb /dev/vdd /dev/vde" ]
  [ "$(jq -r .minRoninOS <<<"$output")" = $((40 * G)) ]
}

@test "a disk is described in plain terms: model, size, SSD or not" {
  run "$probe"
  [ "$(disk /dev/nvme0n1 | jq -r '.model, .ssd')" = $'Samsung 980 PRO\ntrue' ]
  [ "$(disk /dev/vdb | jq -r '.model, .ssd, .used, .windows')" = $'Disk\nfalse\n0\nnull' ]
}

@test "what is on a disk is said from its partitions, mounted or not: nothing on it is never called empty" {
  run "$probe"
  [ "$status" -eq 0 ]
  [ "$(disk /dev/vdb | jq -c .contents)" = '[]' ]
  [ "$(disk /dev/vdd | jq -c .contents)" = '["Linux","encrypted data"]' ]
  [ "$(disk /dev/vde | jq -c .contents)" = '["BitLocker","data"]' ]
  [ "$(disk /dev/nvme0n1 | jq -c .contents)" = '["Windows"]' ]
}

@test "Windows is found from its boot loader, and the slider keeps 10 GB of room above what it uses" {
  run "$probe"
  w=$(disk /dev/nvme0n1 | jq -c .windows)
  [ "$(jq -r .partition <<<"$w")" = /dev/nvme0n1p3 ]
  [ "$(jq -r .minSize <<<"$w")" = $((322 * G)) ]
  [ "$(jq -r .maxSize <<<"$w")" = $((950 * G)) ]          # 990 GB partition, RoninOS keeps 40 GB
  [ "$(jq -r '.hibernated, .usable' <<<"$w")" = $'false\ntrue' ]
}

@test "an NTFS disk without Windows' boot loader is not called Windows" {
  printf '#!/bin/sh\nexit 1\n' > "$fake/mdir"
  run "$probe"
  [ "$(disk /dev/nvme0n1 | jq -r .windows)" = null ]
}

@test "hibernated Windows (Fast Startup) can't be shrunk: alongside is not usable" {
  printf '#!/bin/sh\necho "You might resize at %s bytes."\necho "Windows is hibernated, refused to resize."\nexit 1\n' $((312 * G)) > "$fake/ntfsresize"
  run "$probe"
  [ "$(disk /dev/nvme0n1 | jq -r '.windows.hibernated, .windows.usable')" = $'true\nfalse' ]
}

@test "Windows hibernated by Fast Startup is caught from hiberfil.sys, even when ntfsresize says nothing" {
  # audit 2026-12-15: ntfs-3g skips its hibernation check when opened read-only or forced, so
  # ntfsresize --info --force may never mention it; Windows writes HIBR at the start of hiberfil.sys
  printf '#!/bin/sh\ncase "$*" in *hiberfil.sys*) printf "HIBR"; head -c 4092 /dev/zero ;; *) exit 1 ;; esac\n' > "$fake/ntfscat"
  run "$probe"
  [ "$(disk /dev/nvme0n1 | jq -r '.windows.hibernated, .windows.usable')" = $'true\nfalse' ]
  for sig in hibr WAKE wake RSTR rstr; do
    printf '#!/bin/sh\nprintf "%s"; head -c 4092 /dev/zero\n' "$sig" > "$fake/ntfscat"
    run "$probe"
    [ "$(disk /dev/nvme0n1 | jq -r '.windows.hibernated')" = true ] || { echo "$sig"; false; }
  done
}

@test "only the start of hiberfil.sys is read: the file is as big as a good part of the PC's memory" {
  # review 2026-12-15: the whole file (gigabytes) was read into memory to look at 4 bytes, and after
  # 60 seconds of reading a hibernated Windows counted as shut down
  printf '#!/bin/sh\nprintf "HIBR"; exec cat /dev/zero\n' > "$fake/ntfscat"
  SECONDS=0
  run "$probe"
  [ "$(disk /dev/nvme0n1 | jq -r '.windows.hibernated, .windows.usable')" = $'true\nfalse' ]
  [ "$SECONDS" -lt 20 ]
  printf '#!/bin/sh\nexec cat /dev/zero\n' > "$fake/ntfscat"
  SECONDS=0
  run "$probe"
  [ "$(disk /dev/nvme0n1 | jq -r '.windows.hibernated, .windows.usable')" = $'false\ntrue' ]
  [ "$SECONDS" -lt 20 ]
  ! pgrep -xf "cat /dev/zero" >/dev/null || false      # nothing is left reading
}

@test "when hiberfil.sys can't be read in time, Windows is not offered for shrinking" {
  printf '#!/bin/sh\nexec sleep 30\n' > "$fake/ntfscat"
  export RONINOS_PROBE_HIBERFILE_WAIT=1
  SECONDS=0
  run "$probe"
  [ "$(disk /dev/nvme0n1 | jq -r '.windows.hibernated, .windows.usable')" = $'true\nfalse' ]
  [ "$SECONDS" -lt 20 ]
}

@test "Windows shut down fully (hiberfil.sys zeroed) can be shrunk" {
  printf '#!/bin/sh\nhead -c 4096 /dev/zero\n' > "$fake/ntfscat"
  run "$probe"
  [ "$(disk /dev/nvme0n1 | jq -r '.windows.hibernated, .windows.usable')" = $'false\ntrue' ]
}

@test "the install itself checks hiberfil.sys again before it shrinks Windows" {
  grep -q 'ntfscat -f "$win" /hiberfil.sys' "$BATS_TEST_DIRNAME/../packages/roninos-installer/backend/roninos-install"
}

@test "Windows with too little free space for RoninOS: alongside is not usable" {
  printf '#!/bin/sh\necho "You might resize at %s bytes."\n' $((960 * G)) > "$fake/ntfsresize"
  run "$probe"
  [ "$(disk /dev/nvme0n1 | jq -r '.windows.hibernated, .windows.usable')" = $'false\nfalse' ]
}

@test "free space after Windows' partition counts for RoninOS" {
  printf '#!/bin/sh\necho "BYT;"\necho "1:%sB:%sB:%sB:free;"\n' $((239616 * 512 + 990 * G)) $((1000 * G)) $((10 * G)) > "$fake/parted"
  run "$probe"
  [ "$(disk /dev/nvme0n1 | jq -r .windows.maxSize)" = $((960 * G)) ]
  [ "$(disk /dev/nvme0n1 | jq -r .windows.freeAfter)" = $((10 * G)) ]   # the app draws the split from it
}

@test "after a try that shrank Windows and failed: the slider never offers Windows more than it has" {
  # nvme0n1p3 shrunk to 300 GB, 690 GB free after it: Windows can't grow, the install takes that room
  sed -i "s/\"size\":$((990 * G)),\"fstype\":\"ntfs\"/\"size\":$((300 * G)),\"fstype\":\"ntfs\"/" "$fake/lsblk.json"
  printf '#!/bin/sh\necho "BYT;"\necho "1:%sB:%sB:%sB:free;"\n' $((239616 * 512 + 300 * G)) $((1000 * G)) $((690 * G)) > "$fake/parted"
  run "$probe"
  [ "$(disk /dev/nvme0n1 | jq -r .windows.size)" = $((300 * G)) ]
  [ "$(disk /dev/nvme0n1 | jq -r .windows.maxSize)" = $((300 * G)) ]
  [ "$(disk /dev/nvme0n1 | jq -r .windows.usable)" = true ]
}

# parted's answer for one disk: its partition table, then free regions as "start size" pairs (GB).
parted_says() {
  local d=$1 label=$2; shift 2
  { echo '#!/bin/sh'; echo 'echo "BYT;"'
    echo "[ \"\$3\" = $d ] || exit 0"
    echo "echo \"$d:$((500 * G))B:virtblk:512:512:$label:Virtio Block Device:;\""
    while [ $# -gt 0 ]; do echo "echo \"1:$(($1 * G))B:$((($1 + $2) * G - 1))B:$(($2 * G))B:free;\""; shift 2; done
  } > "$fake/parted"; chmod +x "$fake/parted"
}

@test "free space on a disk with other systems on it can take RoninOS: the biggest free part is offered" {
  parted_says /dev/vdd gpt 491 9 300 100
  run "$probe"
  [ "$status" -eq 0 ]
  [ "$(disk /dev/vdd | jq -r '.freeSpace, .freeUsable')" = "$((100 * G))"$'\ntrue' ]
}

@test "free space is not offered when it is too small, on an old MBR disk, or on an empty disk" {
  parted_says /dev/vdd gpt 300 39
  run "$probe"
  [ "$(disk /dev/vdd | jq -r .freeUsable)" = false ]
  parted_says /dev/vdd msdos 300 100
  run "$probe"
  [ "$(disk /dev/vdd | jq -r .freeUsable)" = false ]
  parted_says /dev/vdb gpt 0 100
  run "$probe"
  [ "$(disk /dev/vdb | jq -r .freeUsable)" = false ]      # nothing on it: "Use a whole disk" says it all
}

@test "a disk without an EFI partition needs 1 GB more free space, for RoninOS's own" {
  parted_says /dev/vde gpt 0 40
  run "$probe"
  [ "$(disk /dev/vde | jq -r .freeUsable)" = false ]
  parted_says /dev/vde gpt 0 41
  run "$probe"
  [ "$(disk /dev/vde | jq -r .freeUsable)" = true ]
}

@test "the keyboard switch accepts only layout names, never code" {
  run "$probe" --keyboard 'us"});os.execute("x' ''
  [ "$status" -ne 0 ]
}

@test "the live desktop gets English (US) beside a non-Latin keyboard too (Try RoninOS first; audit 18 Dec)" {
  printf '#!/bin/sh\necho "$@" >> "%s/hyprctl.log"\n' "$fake" > "$fake/hyprctl"; chmod +x "$fake/hyprctl"
  run env RONINOS_KEYBOARD_XKB="$BATS_TEST_DIRNAME/../packages/roninos-installer/data/roninos-keyboard-xkb" "$probe" --keyboard ru ''
  [ "$status" -eq 0 ]
  grep -qF 'kb_layout = "us,ru", kb_variant = ",", kb_options = "grp:alt_shift_toggle"' "$fake/hyprctl.log"
  rm "$fake/hyprctl.log"
  run env RONINOS_KEYBOARD_XKB="$BATS_TEST_DIRNAME/../packages/roninos-installer/data/roninos-keyboard-xkb" "$probe" --keyboard es nodeadkeys
  grep -qF 'kb_layout = "es", kb_variant = "nodeadkeys", kb_options = ""' "$fake/hyprctl.log"
}

fake_pci() {  # fake_pci SYSFS NAME VENDOR CLASS
  mkdir -p "$1/bus/pci/devices/$2"; echo "$3" > "$1/bus/pci/devices/$2/vendor"; echo "$4" > "$1/bus/pci/devices/$2/class"
}

@test "an Nvidia graphics card with Secure Boot on is reported, so the installer can ask to turn it off" {
  sys=$(mktemp -d); export RONINOS_PROBE_SYSFS="$sys"
  fake_pci "$sys" 0000:00:02.0 0x8086 0x030000          # Intel graphics
  fake_pci "$sys" 0000:01:00.0 0x10de 0x030000          # Nvidia graphics
  mkdir -p "$sys/firmware/efi/efivars"; printf '\x06\x00\x00\x00\x01' > "$sys/firmware/efi/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c"
  run "$probe"
  [ "$status" -eq 0 ]
  [ "$(jq -c '[.nvidia, .secureBoot]' <<<"$output")" = '[true,true]' ]
  rm -rf "$sys"
}

@test "no Nvidia graphics (an Nvidia sound or USB part doesn't count) and Secure Boot off: nothing to ask" {
  sys=$(mktemp -d); export RONINOS_PROBE_SYSFS="$sys"
  fake_pci "$sys" 0000:00:02.0 0x1002 0x030000          # AMD graphics
  fake_pci "$sys" 0000:01:00.1 0x10de 0x040300          # Nvidia HDMI audio
  mkdir -p "$sys/firmware/efi/efivars"; printf '\x06\x00\x00\x00\x00' > "$sys/firmware/efi/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c"
  run "$probe"
  [ "$(jq -c '[.nvidia, .secureBoot]' <<<"$output")" = '[false,false]' ]
  rm -rf "$sys"
}

@test "no Secure Boot variable at all (old firmware) counts as off" {
  sys=$(mktemp -d); export RONINOS_PROBE_SYSFS="$sys"
  run "$probe"
  [ "$(jq -c '[.nvidia, .secureBoot]' <<<"$output")" = '[false,false]' ]
  rm -rf "$sys"
}

fake_gpu() {  # fake_gpu SYSFS NAME DEVICE: an Nvidia graphics card with that PCI device id
  fake_pci "$1" "$2" 0x10de 0x030000; echo "$3" > "$1/bus/pci/devices/$2/device"
}

@test "the driver for this PC's Nvidia card: 620 for Turing and newer, 580 for Maxwell to Volta, none for older (owner 18 Dec)" {
  sys=$(mktemp -d); export RONINOS_PROBE_SYSFS="$sys"
  fake_pci "$sys" 0000:01:00.1 0x10de 0x040300          # its HDMI audio: not a card
  [ "$("$probe" --nvidia)" = "" ]
  fake_gpu "$sys" 0000:01:00.0 0x2206; [ "$("$probe" --nvidia)" = nvidia ]           # RTX 3080 (GA102)
  echo 0x1e87 > "$sys/bus/pci/devices/0000:01:00.0/device"; [ "$("$probe" --nvidia)" = nvidia ]          # RTX 2080 (TU104)
  echo 0x1b80 > "$sys/bus/pci/devices/0000:01:00.0/device"; [ "$("$probe" --nvidia)" = nvidia-legacy ]   # GTX 1080 (GP104)
  echo 0x13c2 > "$sys/bus/pci/devices/0000:01:00.0/device"; [ "$("$probe" --nvidia)" = nvidia-legacy ]   # GTX 970 (GM204)
  echo 0x1d81 > "$sys/bus/pci/devices/0000:01:00.0/device"; [ "$("$probe" --nvidia)" = nvidia-legacy ]   # Titan V (GV100)
  echo 0x1184 > "$sys/bus/pci/devices/0000:01:00.0/device"; [ "$("$probe" --nvidia)" = "" ]              # GTX 770 (Kepler)
  # two cards: the newest one decides
  fake_gpu "$sys" 0000:02:00.0 0x2684; [ "$("$probe" --nvidia)" = nvidia ]           # RTX 4090
  run "$probe"; [ "$(jq -r .nvidiaDriver <<<"$output")" = nvidia ]
  rm -rf "$sys"
}

@test "the install puts in Nvidia's driver from the internet, never fails the install over it, and says why when it can't (owner 18 Dec)" {
  s="$BATS_TEST_DIRNAME/../packages/roninos-installer/backend/roninos-install-nvidia"
  T=$(mktemp -d); mkdir -p "$T/etc" "$T/lib/modules/7.3.4+deb13-amd64/updates/dkms"; echo "nameserver 127.0.0.53" > "$T/etc/resolv.conf"
  live=$(mktemp); echo "nameserver 192.168.40.1" > "$live"
  fake=$(mktemp -d); export CALLS="$fake/calls"
  # chroot stand-in: logs the command, apt "installs" the modules DKMS would build
  cat > "$fake/chroot" <<'EOS'
#!/bin/sh
shift; while [ "${1#*=}" != "$1" ] || [ "$1" = env ]; do shift; done
echo "$* | $(cat "$T/etc/resolv.conf")" >> "$CALLS"
case "$*" in *" -d install "*) [ -n "${DL_FAILS:-}" ] && exit 100; exit 0 ;; esac
case "$*" in *" install "*roninos-nvidia*) [ -n "${APT_FAILS:-}" ] && exit 100; [ -n "${NO_MODULES:-}" ] || touch "$T/lib/modules/7.3.4+deb13-amd64/updates/dkms/nvidia.ko.xz" ;; esac
case "$*" in *update*) [ -z "${OFFLINE:-}" ] || exit 100 ;; esac
case "$*" in "dpkg-query "*) echo bash ;; esac
exit 0
EOS
  # timeout stand-in: logs its limit and what it runs
  printf '#!/bin/sh\necho "timeout $1: $*" >> "$CALLS"\ncase "$*" in *" -d install "*) [ -z "${DL_TIMES_OUT:-}" ] || exit 124 ;; esac\nshift\nexec "$@"\n' > "$fake/timeout"
  chmod +x "$fake/chroot" "$fake/timeout"; export T
  run env PATH="$fake:$PATH" RONINOS_NVIDIA_FLAVOUR=nvidia RONINOS_LIVE_RESOLV="$live" RONINOS_SECURE_BOOT=0 bash "$s" "$T"
  [ "$status" -eq 0 ]
  grep -q ' update | nameserver 192.168.40.1' "$CALLS"            # the live system's DNS while it downloads
  grep -q 'apt-get .*install .*-- roninos-nvidia | ' "$CALLS"
  [ "$(cat "$T/etc/resolv.conf")" = "nameserver 127.0.0.53" ]               # and the new system's own after
  [ ! -e "$T/var/lib/roninos/nvidia-pending" ]
  # downloaded first, within 10 minutes; then put in (DKMS's build) with no network needed (audit 20 Dec:
  # one run with a 25-minute limit kept the install at 82% for up to 28 minutes on a bad connection)
  grep -q '^timeout 600: .* -d install .*-- roninos-nvidia$' "$CALLS"
  grep -q '^timeout 1200: .*install .*-- roninos-nvidia$' "$CALLS"
  ! grep -q '^timeout 1500' "$CALLS" || false
  [ "$(grep -n -- ' -d install ' "$CALLS" | head -n 1 | cut -d: -f1)" -lt "$(grep -n -- '--no-remove .*[^d] install -- roninos-nvidia | ' "$CALLS" | grep -v -- ' -d ' | head -n 1 | cut -d: -f1)" ]
  # a download that fails: nothing put in, the note left, and what it got of the packages not left behind
  rm -f "$CALLS" "$T"/lib/modules/*/updates/dkms/*
  run env PATH="$fake:$PATH" DL_FAILS=1 RONINOS_NVIDIA_FLAVOUR=nvidia RONINOS_LIVE_RESOLV="$live" RONINOS_SECURE_BOOT=0 bash "$s" "$T"
  [ "$status" -eq 1 ]
  [ "$(cat "$T/var/lib/roninos/nvidia-pending")" = nvidia ]
  grep -q 'apt-get clean' "$CALLS"
  ! grep -q -- '[^d] install -- roninos-nvidia | ' <<<"$(grep -v -- ' -d ' "$CALLS")" || false
  # it failed fast (a 404: a batch published since the list was read): the list read again, one more try
  [ "$(grep -c '^timeout 180: .* update$' "$CALLS")" -eq 2 ]; [ "$(grep -c '^timeout 600: .* -d install ' "$CALLS")" -eq 2 ]
  rm -f "$T/var/lib/roninos/nvidia-pending"
  # the 10 minutes ran out: a slow connection, no second try to wait on (21 Dec)
  rm -f "$CALLS"
  run env PATH="$fake:$PATH" DL_TIMES_OUT=1 RONINOS_NVIDIA_FLAVOUR=nvidia RONINOS_LIVE_RESOLV="$live" RONINOS_SECURE_BOOT=0 bash "$s" "$T"
  [ "$status" -eq 1 ]; [ "$(cat "$T/var/lib/roninos/nvidia-pending")" = nvidia ]
  [ "$(grep -c '^timeout 180: .* update$' "$CALLS")" -eq 1 ]; [ "$(grep -c '^timeout 600: .* -d install ' "$CALLS")" -eq 1 ]
  rm -f "$T/var/lib/roninos/nvidia-pending"
  # the 580 driver: its version pin first, then the driver
  rm -f "$CALLS" "$T"/lib/modules/*/updates/dkms/*
  run env PATH="$fake:$PATH" RONINOS_NVIDIA_FLAVOUR=nvidia-legacy RONINOS_LIVE_RESOLV="$live" RONINOS_SECURE_BOOT=0 bash "$s" "$T"
  [ "$status" -eq 0 ]
  [ "$(grep -v '^timeout' "$CALLS" | grep -o -- '-- roninos-nvidia-legacy[a-z-]*' | tr '\n' ' ')" = "-- roninos-nvidia-legacy-pin -- roninos-nvidia-legacy-pin -- roninos-nvidia-legacy -- roninos-nvidia-legacy " ]   # each downloaded, then put in; the pin before 580's download
  grep -q '^timeout 600: .* -d install .*--allow-downgrades .*-- roninos-nvidia-legacy$' "$CALLS"
  # no internet: nothing installed, the reason said, a note left for later
  rm -f "$CALLS"
  run env PATH="$fake:$PATH" OFFLINE=1 RONINOS_NVIDIA_FLAVOUR=nvidia RONINOS_LIVE_RESOLV="$live" RONINOS_SECURE_BOOT=0 bash "$s" "$T"
  [ "$status" -eq 1 ]
  [[ $output == *"no internet"* ]]
  ! grep -q ' install ' "$CALLS" || false
  [ "$(cat "$T/var/lib/roninos/nvidia-pending")" = nvidia ]
  [ "$(cat "$T/etc/resolv.conf")" = "nameserver 127.0.0.53" ]
  # apt installed it but DKMS built no module: not counted as done
  rm -f "$T/var/lib/roninos/nvidia-pending" "$T"/lib/modules/*/updates/dkms/*
  run env PATH="$fake:$PATH" NO_MODULES=1 RONINOS_NVIDIA_FLAVOUR=nvidia RONINOS_LIVE_RESOLV="$live" RONINOS_SECURE_BOOT=0 bash "$s" "$T"
  [ "$status" -eq 1 ]; [ -e "$T/var/lib/roninos/nvidia-pending" ]
  # Secure Boot on: the driver would not load; nothing installed (the installer said so before)
  rm -f "$CALLS" "$T/var/lib/roninos/nvidia-pending"
  run env PATH="$fake:$PATH" RONINOS_NVIDIA_FLAVOUR=nvidia RONINOS_LIVE_RESOLV="$live" RONINOS_SECURE_BOOT=1 bash "$s" "$T"
  [ "$status" -eq 0 ]; [ ! -e "$CALLS" ]; [[ $output == *"Secure Boot"* ]]
  # no Nvidia card: nothing at all
  run env PATH="$fake:$PATH" RONINOS_NVIDIA_FLAVOUR= RONINOS_LIVE_RESOLV="$live" RONINOS_SECURE_BOOT=0 bash "$s" "$T"
  [ "$status" -eq 0 ]; [ ! -e "$CALLS" ]
  rm -rf "$T" "$fake" "$live"
}

@test "Nvidia's 620 driver goes in from the USB stick, built already, with no internet (owner 19 Dec)" {
  s="$BATS_TEST_DIRNAME/../packages/roninos-installer/backend/roninos-install-nvidia"
  k=7.3.4+deb13-amd64
  T=$(mktemp -d); mkdir -p "$T/etc" "$T/lib/modules/$k/updates/dkms"; echo "nameserver 127.0.0.53" > "$T/etc/resolv.conf"
  off=$(mktemp -d); mkdir -p "$off/pool"; echo "Package: roninos-nvidia" > "$off/pool/Packages"; touch "$off/pool/roninos-nvidia_0.1_amd64.deb"
  echo tarball > "$off/nvidia-620.70.10-$k.dkms.tar.gz"
  fake=$(mktemp -d); export CALLS="$fake/calls" T
  cat > "$fake/chroot" <<'EOS'
#!/bin/sh
shift; while [ "${1#*=}" != "$1" ] || [ "$1" = env ]; do shift; done
echo "$*" >> "$CALLS"
case "$*" in *"Dir::Etc::SourceList"*update) [ -n "${LOCAL_FAILS:-}" ] && exit 100; exit 0 ;; esac
case "$*" in *" update") [ -z "${OFFLINE:-}" ] || exit 100 ;; esac
case "$*" in "dkms ldtarball --archive /tmp/roninos-nvidia/nvidia-620.70.10-"*) [ -e "$T/etc/dkms/no-autoinstall" ] || exit 9 ;; esac
case "$*" in "dkms install -m nvidia -v 620.70.10 -k "*) touch "$T/lib/modules/$8/updates/dkms/nvidia.ko.xz" ;; esac
case "$*" in *" install -- roninos-nvidia") [ -n "${OFFLINE:-}" ] || touch "$T/lib/modules/7.3.4+deb13-amd64/updates/dkms/nvidia.ko.xz" ;; esac
case "$*" in "dpkg-query "*) echo bash; [ -n "${NEW_PKGS:-}" ] && [ -e "$T/after" ] && printf '%s\n' $NEW_PKGS; touch "$T/after" ;; esac
exit 0
EOS
  chmod +x "$fake/chroot"
  run env PATH="$fake:$PATH" OFFLINE=1 RONINOS_NVIDIA_OFFLINE="$off" RONINOS_NVIDIA_FLAVOUR=nvidia RONINOS_SECURE_BOOT=0 bash "$s" "$T"
  echo "$output"; cat "$CALLS"
  [ "$status" -eq 0 ]
  # the USB stick's packages only, DKMS's build turned off while they go in, its built driver loaded after
  grep -q 'apt-get .*-o Dir::Etc::SourceList=/tmp/roninos-nvidia.list .*update' "$CALLS"
  grep -q 'apt-get .*-o Dir::Etc::SourceList=/tmp/roninos-nvidia.list .*install -- roninos-nvidia$' "$CALLS"
  grep -qx "dkms ldtarball --archive /tmp/roninos-nvidia/nvidia-620.70.10-$k.dkms.tar.gz" "$CALLS"
  grep -qx "dkms install -m nvidia -v 620.70.10 -k $k" "$CALLS"
  [ ! -e "$T/etc/dkms/no-autoinstall" ]; [ ! -e "$T/tmp/roninos-nvidia.list" ]
  [ -z "$(ls -A "$T/tmp/roninos-nvidia" 2>/dev/null)" ]
  [ ! -e "$T/var/lib/roninos/nvidia-pending" ]
  [ "$(cat "$T/etc/resolv.conf")" = "nameserver 127.0.0.53" ]
  # the USB stick's copy fails: from the internet as before
  rm -f "$CALLS" "$T"/lib/modules/*/updates/dkms/* "$T/after"
  run env PATH="$fake:$PATH" LOCAL_FAILS=1 RONINOS_NVIDIA_OFFLINE="$off" RONINOS_NVIDIA_FLAVOUR=nvidia RONINOS_SECURE_BOOT=0 bash "$s" "$T"
  [ "$status" -eq 0 ]; grep -q 'apt-get .*install -- roninos-nvidia$' "$CALLS"
  ! grep -q 'dkms ldtarball' "$CALLS" || false
  [ ! -e "$T/etc/dkms/no-autoinstall" ]
  # the 580 driver is not on the stick: the internet
  rm -f "$CALLS" "$T/after"
  run env PATH="$fake:$PATH" RONINOS_NVIDIA_OFFLINE="$off" RONINOS_NVIDIA_FLAVOUR=nvidia-legacy RONINOS_SECURE_BOOT=0 bash "$s" "$T"
  ! grep -q 'SourceList' "$CALLS" || false
  rm -rf "$T" "$fake" "$off"
}

@test "a Nvidia driver that could not go in is taken out again, so dpkg is not left half done (audit 19 Dec)" {
  s="$BATS_TEST_DIRNAME/../packages/roninos-installer/backend/roninos-install-nvidia"
  T=$(mktemp -d); mkdir -p "$T/etc" "$T/lib/modules/7.3.4+deb13-amd64/updates/dkms"
  fake=$(mktemp -d); export CALLS="$fake/calls" T
  cat > "$fake/chroot" <<'EOS'
#!/bin/sh
shift; while [ "${1#*=}" != "$1" ] || [ "$1" = env ]; do shift; done
echo "$*" >> "$CALLS"
case "$*" in *" install -- roninos-nvidia") exit 100 ;; esac
case "$*" in "dpkg-query "*) [ -e "$T/after" ] && printf '%s\n' nvidia-driver-libs libnvidia-gl roninos-nvidia; [ -e "$T/after" ] || printf '%s\n' bash; touch "$T/after" ;; esac
exit 0
EOS
  chmod +x "$fake/chroot"
  run env PATH="$fake:$PATH" RONINOS_NVIDIA_OFFLINE=/nonexistent RONINOS_NVIDIA_FLAVOUR=nvidia RONINOS_SECURE_BOOT=0 bash "$s" "$T"
  echo "$output"; cat "$CALLS"
  [ "$status" -eq 1 ]
  grep -qx 'dpkg --configure -a' "$CALLS"
  grep -qx 'dpkg --purge --force-depends --force-remove-reinstreq libnvidia-gl nvidia-driver-libs roninos-nvidia' "$CALLS"
  [ "$(cat "$T/var/lib/roninos/nvidia-pending")" = nvidia ]
  rm -rf "$T" "$fake"
}

@test "the Nvidia step never purges blind, and a stop half way leaves DKMS and the DNS file as they were (review 20 Dec)" {
  s="$BATS_TEST_DIRNAME/../packages/roninos-installer/backend/roninos-install-nvidia"
  k=7.3.4+deb13-amd64
  T=$(mktemp -d); mkdir -p "$T/etc" "$T/lib/modules/$k/updates/dkms"; echo "nameserver 127.0.0.53" > "$T/etc/resolv.conf"
  off=$(mktemp -d); mkdir -p "$off/pool"; echo "Package: roninos-nvidia" > "$off/pool/Packages"
  echo tarball > "$off/nvidia-620.70.10-$k.dkms.tar.gz"
  fake=$(mktemp -d); export CALLS="$fake/calls" T
  cat > "$fake/chroot" <<'EOS'
#!/bin/sh
shift; while [ "${1#*=}" != "$1" ] || [ "$1" = env ]; do shift; done
echo "$*" >> "$CALLS"
case "$*" in "dpkg-query "*) [ -n "${NO_LIST:-}" ] && exit 1; [ -e "$T/after" ] && printf '%s\n' bash roninos-nvidia; [ -e "$T/after" ] || printf '%s\n' bash; touch "$T/after" ;; esac
case "$*" in "dkms ldtarball "*) [ -n "${STOP:-}" ] && kill -TERM "$PPID" && sleep 1 ;; esac
case "$*" in *" install -- roninos-nvidia") exit 100 ;; esac
exit 0
EOS
  chmod +x "$fake/chroot"
  # dpkg could not list the new system's packages: every package would count as the driver's
  run env PATH="$fake:$PATH" NO_LIST=1 RONINOS_NVIDIA_OFFLINE=/nonexistent RONINOS_NVIDIA_FLAVOUR=nvidia RONINOS_SECURE_BOOT=0 bash "$s" "$T"
  [ "$status" -eq 1 ]
  ! grep -q 'dpkg --purge' "$CALLS" || false
  ! grep -q ' install ' "$CALLS" || false
  [ "$(cat "$T/etc/resolv.conf")" = "nameserver 127.0.0.53" ]
  # and RoninHub offers the driver afterwards, as after any other failure (second review 20 Dec)
  [ "$(cat "$T/var/lib/roninos/nvidia-pending")" = nvidia ]
  # stopped while the stick's driver goes in (DKMS's build turned off then): turned on again, DNS back
  rm -f "$CALLS" "$T/after"
  sed -i 's/exit 100 ;; esac/exit 0 ;; esac/' "$fake/chroot"
  run env PATH="$fake:$PATH" STOP=1 RONINOS_NVIDIA_OFFLINE="$off" RONINOS_NVIDIA_FLAVOUR=nvidia RONINOS_LIVE_RESOLV=/dev/null RONINOS_SECURE_BOOT=0 bash "$s" "$T"
  [ "$status" -ne 0 ]
  grep -q '^dkms ldtarball ' "$CALLS"
  [ ! -e "$T/etc/dkms/no-autoinstall" ]
  [ "$(cat "$T/etc/resolv.conf")" = "nameserver 127.0.0.53" ]
  rm -rf "$T" "$fake" "$off"
}

@test "the install calls the Nvidia step, and makes the initramfs again when the driver went in" {
  # Debian's DKMS compresses the modules (nvidia.ko.xz): looking for nvidia*.ko alone took a driver that went
  # in for one that did not (VM install, 19 Dec)
  grep -q 'ls "$T"/lib/modules/\*/updates/dkms/nvidia\*.ko\* >/dev/null 2>&1 && nvidia_in=1' "$BATS_TEST_DIRNAME/../packages/roninos-installer/backend/roninos-install"
  f="$BATS_TEST_DIRNAME/../packages/roninos-installer/backend/roninos-install"
  grep -q 'roninos-install-nvidia" "\$T"' "$f"
  grep -q 'roninos-install-nvidia' "$BATS_TEST_DIRNAME/../packages/roninos-installer/debian/rules"
  grep -q 'nvidia_in' "$f"
}

fake_bcm_ids() {  # the Broadcom wl driver's list, as /usr/share/broadcom-sta/broadcom-sta.ids has it
  printf '# commented out devices are supported by a free driver\n# 14e44331 supported by b43\n14e44365\n14e443a0\n' > "$1"
  export RONINOS_PROBE_BCM_IDS="$1"
}

@test "a Broadcom WiFi card that needs the wl driver is reported, so Secure Boot can be asked about" {
  sys=$(mktemp -d); export RONINOS_PROBE_SYSFS="$sys"; fake_bcm_ids "$sys/ids"
  fake_pci "$sys" 0000:02:00.0 0x14e4 0x028000; echo 0x4365 > "$sys/bus/pci/devices/0000:02:00.0/device"
  run "$probe"
  [ "$status" -eq 0 ]
  [ "$(jq -c '[.broadcomWl, .nvidia]' <<<"$output")" = '[true,false]' ]
  rm -rf "$sys"
}

@test "a Broadcom card a free driver handles, an Intel card, or no list at all: no wl" {
  sys=$(mktemp -d); export RONINOS_PROBE_SYSFS="$sys"; fake_bcm_ids "$sys/ids"
  fake_pci "$sys" 0000:02:00.0 0x14e4 0x028000; echo 0x4331 > "$sys/bus/pci/devices/0000:02:00.0/device"   # b43
  fake_pci "$sys" 0000:03:00.0 0x8086 0x028000; echo 0x4365 > "$sys/bus/pci/devices/0000:03:00.0/device"   # Intel, same device number
  run "$probe"
  [ "$(jq -c '.broadcomWl' <<<"$output")" = 'false' ]
  export RONINOS_PROBE_BCM_IDS="$sys/none"
  fake_pci "$sys" 0000:04:00.0 0x14e4 0x028000; echo 0x4365 > "$sys/bus/pci/devices/0000:04:00.0/device"
  run "$probe"
  [ "$status" -eq 0 ]
  [ "$(jq -c '.broadcomWl' <<<"$output")" = 'false' ]
  rm -rf "$sys"
}

@test "a disk formatted whole, with no partition table, is not called empty" {
  # audit 2026-12-15: ext4, LUKS or btrfs straight on the disk showed as "empty"
  G=$((1024 ** 3))
  cat > "$fake/lsblk.json" <<EOF2
{"blockdevices":[
 {"name":"vdf","path":"/dev/vdf","type":"disk","size":$((100*G)),"model":"Ext4 disk","rota":false,"rm":false,"fstype":"ext4"},
 {"name":"vdg","path":"/dev/vdg","type":"disk","size":$((100*G)),"model":"Locked disk","rota":false,"rm":false,"fstype":"crypto_LUKS"},
 {"name":"vdh","path":"/dev/vdh","type":"disk","size":$((100*G)),"model":"Blank disk","rota":false,"rm":false,"fstype":null}]}
EOF2
  run "$probe"
  [ "$(disk /dev/vdf | jq -c .contents)" = '["Linux"]' ]
  [ "$(disk /dev/vdg | jq -c .contents)" = '["encrypted data"]' ]
  [ "$(disk /dev/vdh | jq -c .contents)" = '[]' ]
}

# --- a failed install next to another system leaves that system's boot as it was
undo() { "$BATS_TEST_DIRNAME/../packages/roninos-installer/backend/roninos-install-undo-boot" "$@"; }
fake_efibootmgr() { # entries now (Boot0003 RoninOS added by the failed install), order now
  cat > "$fake/efibootmgr" <<'EOF2'
#!/bin/sh
echo "efibootmgr $*" >> "$(dirname "$0")/calls"
case "$*" in
  "") printf 'BootCurrent: 0001\nBootOrder: 0003,0000,0001\nBoot0000* Windows Boot Manager\tHD(1)\nBoot0001* UEFI USB\tPci()\nBoot0003* RoninOS\tHD(1)/File(\\EFI\\RoninOS\\shimx64.efi)\n' ;;
esac
EOF2
  chmod +x "$fake/efibootmgr"
}

@test "a failed install next to Windows takes its boot entry and boot loader away, and puts the boot order back" {
  # audit 2026-12-15: GRUB stayed first in the shared EFI partition and the PC started a dead grub>
  fake_efibootmgr
  esp=$(mktemp -d); mkdir -p "$esp/EFI/RoninOS" "$esp/EFI/Microsoft/Boot"; touch "$esp/EFI/RoninOS/grubx64.efi"
  run undo "$esp" "0000,0001" "0000 0001" ""
  echo "$output"; [ "$status" -eq 0 ]
  grep -qx 'efibootmgr -q -b 0003 -B' "$fake/calls"
  grep -qx 'efibootmgr -q -o 0000,0001' "$fake/calls"
  [ ! -e "$esp/EFI/RoninOS" ]; [ -d "$esp/EFI/Microsoft/Boot" ]
}

@test "an EFI/RoninOS folder that was there before the install is left alone" {
  fake_efibootmgr
  esp=$(mktemp -d); mkdir -p "$esp/EFI/RoninOS"; touch "$esp/EFI/RoninOS/old"
  keep=$(mktemp -d); mkdir -p "$keep/RoninOS"; touch "$keep/RoninOS/old"
  run undo "$esp" "0003,0000,0001" "0000 0001 0003" "$keep/RoninOS"
  [ "$status" -eq 0 ]
  [ -e "$esp/EFI/RoninOS/old" ]
  ! grep -q -- '-B' "$fake/calls" || false
}

@test "after a failed install next to another RoninOS, that RoninOS's boot loader and boot entry come back" {
  # audit 2026-12-15: grub-install rewrote the other RoninOS's EFI/RoninOS and replaced its boot
  # entry (same name), and the undo only left the folder alone: that PC no longer started
  cat > "$fake/efibootmgr" <<'EOF2'
#!/bin/sh
d=$(dirname "$0"); echo "efibootmgr $*" >> "$d/calls"
case "$*" in
  "") printf 'BootOrder: 0004,0000\nBoot0000* Windows Boot Manager\tHD(1)\n'
      [ -e "$d/deleted" ] || printf 'Boot0004* RoninOS\tHD(1)\n'
      [ ! -e "$d/created" ] || printf 'Boot0005* RoninOS\tHD(1)/File(\\EFI\\RoninOS\\shimx64.efi)\n' ;;
  "-q -b 0004 -B") touch "$d/deleted" ;;
  *" -c "*) touch "$d/created" ;;
esac
EOF2
  printf '#!/bin/sh\necho /dev/nvme0n1p1\n' > "$fake/findmnt"
  printf '#!/bin/sh\ncase "$*" in *PKNAME*) echo nvme0n1 ;; *PARTN*) echo 1 ;; esac\n' > "$fake/lsblk"
  chmod +x "$fake/efibootmgr" "$fake/findmnt" "$fake/lsblk"
  esp=$(mktemp -d); mkdir -p "$esp/EFI/RoninOS"; echo new > "$esp/EFI/RoninOS/grubx64.efi"; echo new > "$esp/EFI/RoninOS/only-new"
  keep=$(mktemp -d); mkdir -p "$keep/RoninOS"; echo old > "$keep/RoninOS/grubx64.efi"; echo old > "$keep/RoninOS/shimx64.efi"
  # before: its entry was 0002, first in the order
  run undo "$esp" "0002,0000" "0000 0002" "$keep/RoninOS"
  echo "$output"; cat "$fake/calls"; [ "$status" -eq 0 ]
  [ "$(cat "$esp/EFI/RoninOS/grubx64.efi")" = old ]; [ ! -e "$esp/EFI/RoninOS/only-new" ]
  grep -qx 'efibootmgr -q -b 0004 -B' "$fake/calls"
  grep -q -- '-c -d /dev/nvme0n1 -p 1 -L RoninOS -l \\EFI\\RoninOS\\shimx64.efi' "$fake/calls"
  grep -qx 'efibootmgr -q -o 0005,0000' "$fake/calls"
}

@test "after a failed install, another RoninOS with its EFI partition on another disk gets its boot entry back there" {
  # audit 2026-12-15 (fifth): the entry was only rebuilt on the EFI partition of this install
  cat > "$fake/efibootmgr" <<'EOF2'
#!/bin/sh
d=$(dirname "$0"); echo "efibootmgr $*" >> "$d/calls"
case "$*" in
  "") printf 'BootOrder: 0004,0000\nBoot0000* Windows Boot Manager\tHD(1)\n'
      [ -e "$d/deleted" ] || printf 'Boot0004* RoninOS\tHD(1)\n'
      [ ! -e "$d/created" ] || printf 'Boot0005* RoninOS\tHD(1)/File(\\EFI\\RoninOS\\shimx64.efi)\n' ;;
  "-q -b 0004 -B") touch "$d/deleted" ;;
  *" -c "*) touch "$d/created" ;;
esac
EOF2
  printf '#!/bin/sh\necho /dev/nvme0n1p1\n' > "$fake/findmnt"
  cat > "$fake/lsblk" <<'EOF2'
#!/bin/sh
case "$*" in
  *PARTUUID*) printf '/dev/nvme0n1p1 11111111-2222-3333-4444-555555555555\n/dev/sdb1 0a0b0c0d-1111-2222-3333-444455556666\n' ;;
  *PKNAME*/dev/sdb1*) echo sdb ;;  *PARTN*/dev/sdb1*) echo 1 ;;
  *PKNAME*) echo nvme0n1 ;;  *PARTN*) echo 1 ;;
esac
EOF2
  chmod +x "$fake/efibootmgr" "$fake/findmnt" "$fake/lsblk"
  esp=$(mktemp -d); mkdir -p "$esp/EFI/RoninOS"; echo new > "$esp/EFI/RoninOS/grubx64.efi"
  entries=$(mktemp)
  printf 'BootOrder: 0002,0000\nBoot0000* Windows Boot Manager\tHD(1,GPT,11111111-2222-3333-4444-555555555555,0x800,0x32000)/File(\\EFI\\Microsoft\\Boot\\bootmgfw.efi)\nBoot0002* RoninOS\tHD(1,GPT,0A0B0C0D-1111-2222-3333-444455556666,0x800,0x100000)/\\EFI\\RoninOS\\shimx64.efi\n      dp: 04 01 2a 00\n' > "$entries"
  # this install's EFI partition had no EFI/RoninOS before: nothing kept
  run undo "$esp" "0002,0000" "0000 0002" "" "$entries"
  echo "$output"; cat "$fake/calls"; [ "$status" -eq 0 ]
  [ ! -e "$esp/EFI/RoninOS" ]
  grep -q -- '-c -d /dev/sdb -p 1 -L RoninOS -l \\EFI\\RoninOS\\shimx64.efi' "$fake/calls"
  grep -qx 'efibootmgr -q -o 0005,0000' "$fake/calls"
}

@test "after a failed install, another RoninOS's entry comes back even when the new entry got its number" {
  # audit 2026-12-16: grub-install deletes the old RoninOS entry and efibootmgr gives the new one the
  # lowest free number, usually the same; the undo took it for the old one and left it pointing here
  cat > "$fake/efibootmgr" <<'EOF2'
#!/bin/sh
d=$(dirname "$0"); echo "efibootmgr $*" >> "$d/calls"
case "$*" in
  ""|"-v") printf 'BootOrder: 0002,0000\nBoot0000* Windows Boot Manager\tHD(1,GPT,11111111-2222-3333-4444-555555555555,0x800,0x32000)/\\EFI\\Microsoft\\Boot\\bootmgfw.efi\n'
      [ -e "$d/deleted" ] || printf 'Boot0002* RoninOS\tHD(1,GPT,11111111-2222-3333-4444-555555555555,0x800,0x32000)/\\EFI\\RoninOS\\shimx64.efi\n'
      [ ! -e "$d/created" ] || printf 'Boot0002* RoninOS\tHD(1,GPT,0a0b0c0d-1111-2222-3333-444455556666,0x800,0x100000)/\\EFI\\RoninOS\\shimx64.efi\n' ;;
  "-q -b 0002 -B") touch "$d/deleted" ;;
  *" -c "*) touch "$d/created" ;;
esac
EOF2
  printf '#!/bin/sh\necho /dev/nvme0n1p1\n' > "$fake/findmnt"
  cat > "$fake/lsblk" <<'EOF2'
#!/bin/sh
case "$*" in
  *PARTUUID*) printf '/dev/nvme0n1p1 11111111-2222-3333-4444-555555555555\n/dev/sdb1 0a0b0c0d-1111-2222-3333-444455556666\n' ;;
  *PKNAME*/dev/sdb1*) echo sdb ;;  *PARTN*/dev/sdb1*) echo 1 ;;
  *PKNAME*) echo nvme0n1 ;;  *PARTN*) echo 1 ;;
esac
EOF2
  chmod +x "$fake/efibootmgr" "$fake/findmnt" "$fake/lsblk"
  esp=$(mktemp -d); mkdir -p "$esp/EFI/RoninOS"; echo new > "$esp/EFI/RoninOS/grubx64.efi"
  entries=$(mktemp)
  printf 'BootOrder: 0002,0000\nBoot0000* Windows Boot Manager\tHD(1,GPT,11111111-2222-3333-4444-555555555555,0x800,0x32000)/\\EFI\\Microsoft\\Boot\\bootmgfw.efi\nBoot0002* RoninOS\tHD(1,GPT,0a0b0c0d-1111-2222-3333-444455556666,0x800,0x100000)/\\EFI\\RoninOS\\shimx64.efi\n' > "$entries"
  run undo "$esp" "0002,0000" "0000 0002" "" "$entries"
  echo "$output"; cat "$fake/calls"; [ "$status" -eq 0 ]
  grep -qx 'efibootmgr -q -b 0002 -B' "$fake/calls"
  grep -q -- '-c -d /dev/sdb -p 1 -L RoninOS -l \\EFI\\RoninOS\\shimx64.efi' "$fake/calls"
  grep -qx 'efibootmgr -q -o 0002,0000' "$fake/calls"
}

@test "the undo never deletes an entry from before when the saved list has no line for it" {
  # review of 16 Dec: an empty saved list (efibootmgr -v failed at install) made every RoninOS
  # entry from before look changed; it was deleted and nothing could bring it back
  cat > "$fake/efibootmgr" <<'EOF2'
#!/bin/sh
d=$(dirname "$0"); echo "efibootmgr $*" >> "$d/calls"
case "$*" in
  ""|"-v") printf 'BootOrder: 0002,0000\nBoot0000* Windows Boot Manager\tHD(1)\nBoot0002* RoninOS\tHD(1,GPT,0a0b0c0d-1111-2222-3333-444455556666,0x800,0x100000)/\\EFI\\RoninOS\\shimx64.efi\n' ;;
esac
EOF2
  chmod +x "$fake/efibootmgr"
  esp=$(mktemp -d); entries=$(mktemp)
  run undo "$esp" "0002,0000" "0000 0002" "" "$entries"
  echo "$output"; cat "$fake/calls"; [ "$status" -eq 0 ]
  ! grep -q -- '-B' "$fake/calls" || false
}

@test "with an empty saved list, another RoninOS's entry is still rebuilt from the kept EFI folder" {
  # audit 7 (16 Dec): the saved list always exists; empty (efibootmgr -v failed), the entry was skipped
  cat > "$fake/efibootmgr" <<'EOF2'
#!/bin/sh
d=$(dirname "$0"); echo "efibootmgr $*" >> "$d/calls"
case "$*" in
  ""|"-v") printf 'BootOrder: 0004,0000\nBoot0000* Windows Boot Manager\tHD(1)\n'
      [ -e "$d/deleted" ] || printf 'Boot0004* RoninOS\tHD(1)\n'
      [ ! -e "$d/created" ] || printf 'Boot0005* RoninOS\tHD(1)/File(\\EFI\\RoninOS\\shimx64.efi)\n' ;;
  "-q -b 0004 -B") touch "$d/deleted" ;;
  *" -c "*) touch "$d/created" ;;
esac
EOF2
  printf '#!/bin/sh\necho /dev/nvme0n1p1\n' > "$fake/findmnt"
  printf '#!/bin/sh\ncase "$*" in *PKNAME*) echo nvme0n1 ;; *PARTN*) echo 1 ;; esac\n' > "$fake/lsblk"
  chmod +x "$fake/efibootmgr" "$fake/findmnt" "$fake/lsblk"
  esp=$(mktemp -d); mkdir -p "$esp/EFI/RoninOS"; echo new > "$esp/EFI/RoninOS/grubx64.efi"
  keep=$(mktemp -d); mkdir -p "$keep/RoninOS"; echo old > "$keep/RoninOS/shimx64.efi"
  entries=$(mktemp)
  run undo "$esp" "0002,0000" "0000 0002" "$keep/RoninOS" "$entries"
  echo "$output"; cat "$fake/calls"; [ "$status" -eq 0 ]
  grep -qx 'efibootmgr -q -b 0004 -B' "$fake/calls"
  grep -q -- '-c -d /dev/nvme0n1 -p 1 -L RoninOS -l \\EFI\\RoninOS\\shimx64.efi' "$fake/calls"
}

@test "the install calls the undo when it fails after the boot loader went onto a shared EFI partition" {
  f="$BATS_TEST_DIRNAME/../packages/roninos-installer/backend/roninos-install"
  grep -q 'roninos-install-undo-boot' "$f"
  grep -q 'roninos-install-undo-boot' "$BATS_TEST_DIRNAME/../packages/roninos-installer/debian/rules"
}

# The install's own checks of the answers, before it touches any disk (audit 2026-12-15).
answers() {   # answers USERNAME PASSWORD
  BACKEND="$BATS_TEST_DIRNAME/../packages/roninos-installer/backend/roninos-install"
  W=$(mktemp -d); mkdir -p "$W/live"; export W
  printf 'DISK=/dev/nonexistent\nMODE=whole\nUSERNAME=%s\nPASSWORD=%s\nHOSTNAME=pc\nLOCALE=en_US.UTF-8\nKEYBOARD_LAYOUT=us\nKEYBOARD_VARIANT=\nTIMEZONE=UTC\n' "$1" "$2" > "$W/cfg"
  chmod 600 "$W/cfg"
}
# (Secure Boot off, whatever the machine running the tests has)
install_env() { env RONINOS_LIVE_MEDIUM="$W/live" RONINOS_INSTALL_LOG="$W/log" RONINOS_INSTALL_LOCK="$W/lock" \
  RONINOS_SECURE_BOOT_VAR="${SB_VAR:-/nonexistent}" "$@"; }
export -f install_env

@test "with Secure Boot on the install refuses before it touches anything, on any PC (owner 21 Dec)" {
  answers alex s3cret-pw
  SB_VAR=$W/SecureBoot; printf '\x06\x00\x00\x00\x01' > "$SB_VAR"; export SB_VAR
  run install_env bash "$BACKEND" --config "$W/cfg"
  [ "$status" -eq 1 ]
  [[ $output == "FAILED Secure Boot is on. RoninOS needs it turned off to install"* ]]
  [ ! -e "$W/cfg" ]                                                   # the answers (the password) are gone
  ! grep -q "keyboard" "$W/log" || false                              # stopped before any other step
  # Secure Boot off (the variable's last byte 0): past this check, on to the keyboard's
  answers alex s3cret-pw
  printf '\x06\x00\x00\x00\x00' > "$SB_VAR"
  run install_env bash "$BACKEND" --config "$W/cfg"
  [ "$status" -eq 1 ]; [[ $output == *"FAILED That keyboard can't be used."* ]]
  unset SB_VAR
}

@test "the install takes a short password (owner 18 Dec), and refuses a user name the system has as a group" {
  answers alex abc
  run install_env bash "$BACKEND" --config "$W/cfg"
  # it stops later, at the keyboard (no keyboard helper here): past the password and user name checks
  # (review 20 Dec: any other early failure passed too)
  [ "$status" -eq 1 ]
  [[ $output == *"FAILED That keyboard can't be used."* ]]
  [[ $output != *"password"* ]]
  answers audio s3cret-pw
  run install_env bash "$BACKEND" --config "$W/cfg"
  [ "$status" -eq 1 ]; [[ $output == *"FAILED That user name is already used by the system."* ]]
  grep -qx 'audio:.*' /etc/group     # (it is a group here, not a user)
}

@test "an install already running is not started twice" {
  answers alex s3cret-pw
  exec 8>"$W/lock"; flock 8
  run install_env bash "$BACKEND" --config "$W/cfg"
  exec 8>&-
  [ "$status" -eq 1 ]; [[ $output == *"FAILED An install is already running."* ]]
}

@test "closing the installer's window does not kill the install: it goes on and logs how it ends" {
  # the app reads the install's output; with the app gone, writing to it must not stop the install
  answers root s3cret-pw
  run bash -c '{ sleep 1; install_env bash "$0" --config "$1"; echo "rc=$?" > "$2/rc"; } | true' "$BACKEND" "$W/cfg" "$W"
  for i in $(seq 50); do [ -e "$W/rc" ] && break; sleep 0.1; done
  [ "$(cat "$W/rc")" = rc=1 ]
  grep -q "FAILED: That user name can't be used." "$W/log"
}

@test "next to Windows, the shrunk partition's end is counted in the disk's own sectors (4096-byte disks too)" {
  grep -q 'ss=$(blockdev --getss "$disk")' packages/roninos-installer/backend/roninos-install
  grep -q 'last=$(( first + want / ss - 1 ))' packages/roninos-installer/backend/roninos-install
}

@test "next to Windows, no free room right after it is said plainly (not a failure with a line number)" {
  # review 2026-12-15: Windows already at the chosen size with its recovery partition right after it
  img=$BATS_TEST_TMPDIR/disk.img; truncate -s 300M "$img"
  sgdisk -n1:2048:+100M -n2:0:+20M "$img" >/dev/null
  eval "$(sed -n '/^free_end() {/,/^}/p' packages/roninos-installer/backend/roninos-install)"
  disk=$img
  winlast=$(sgdisk -i 1 "$img" | sed -n 's/^Last sector: \([0-9]*\).*/\1/p')
  [ "$(free_end $((winlast + 1)))" -lt $((winlast + 1)) ]
  # with room after Windows, it ends where the next partition starts
  sgdisk -d 2 -n2:$((winlast + 1 + 40960)):+20M "$img" >/dev/null
  [ "$(free_end $((winlast + 1)))" -eq $((winlast + 40960)) ]
  grep -q 'There is no free room right after Windows' packages/roninos-installer/backend/roninos-install
}

# --- audit 9 (16 Dec): a failure while keeping the other RoninOS's boot loader deleted it
keep_boot() { "$BATS_TEST_DIRNAME/../packages/roninos-installer/backend/roninos-install-keep-boot" "$@"; }

@test "keeping another RoninOS's boot loader gives the undo its arguments only once all of it is kept" {
  fake_efibootmgr
  printf '#!/bin/sh\necho /dev/sdb1\n' > "$fake/findmnt"; printf '#!/bin/sh\necho BBBB-0001\n' > "$fake/lsblk"
  chmod +x "$fake/findmnt" "$fake/lsblk"
  esp=$(mktemp -d); mkdir -p "$esp/EFI/RoninOS"; echo old > "$esp/EFI/RoninOS/grubx64.efi"
  k=$(mktemp -d)/keep
  run keep_boot "$esp" "$k"
  echo "$output"; [ "$status" -eq 0 ]
  mapfile -t a <<<"$output"
  [ "${#a[@]}" = 4 ]
  [ "${a[0]}" = "0003,0000,0001" ]; [ "${a[1]}" = "0000 0001 0003 " ]
  [ "${a[2]}" = "$k/bbbb-0001/RoninOS" ]; [ "$(cat "${a[2]}/grubx64.efi")" = old ]
  [ "${a[3]}" = "$k/bbbb-0001/entries" ]; grep -qx 'efibootmgr -v' "$fake/calls"   # every entry with its full path
  # an EFI partition whose PARTUUID cannot be read: no shared folder, no arguments, no undo
  printf '#!/bin/sh\nexit 0\n' > "$fake/lsblk"
  run keep_boot "$esp" "$k"
  [ "$status" -ne 0 ]; [ -z "$output" ]
  printf '#!/bin/sh\necho BBBB-0001\n' > "$fake/lsblk"
  # the copy fails halfway (a full /run): nothing for the undo, so the install's cleanup leaves the EFI partition alone
  printf '#!/bin/sh\nmkdir -p "$3"; exit 1\n' > "$fake/cp"; chmod +x "$fake/cp"
  k=$(mktemp -d)/keep
  run keep_boot "$esp" "$k"
  [ "$status" -ne 0 ]; [ -z "$output" ]
  [ -z "$(find "$k" -name RoninOS)" ]
  [ "$(cat "$esp/EFI/RoninOS/grubx64.efi")" = old ]
}

@test "the install gets the undo's arguments from keep-boot, so a failure there leaves boot_undo empty" {
  f="$BATS_TEST_DIRNAME/../packages/roninos-installer/backend/roninos-install"
  grep -q 'undo_args=$("$(dirname "$0")/roninos-install-keep-boot" "$T/boot/efi" /run/roninos-install-efi)' "$f"
  grep -q 'mapfile -t boot_undo <<<"$undo_args"' "$f"
  ! grep -q 'cp -a "$T/boot/efi/EFI/RoninOS"' "$f" || false
  grep -q 'roninos-install-keep-boot' "$BATS_TEST_DIRNAME/../packages/roninos-installer/debian/rules"
}

@test "the undo never deletes another RoninOS's boot loader it does not have a copy of" {
  fake_efibootmgr
  esp=$(mktemp -d); mkdir -p "$esp/EFI/RoninOS"; echo theirs > "$esp/EFI/RoninOS/grubx64.efi"
  run undo "$esp" "0003,0000,0001" "0000 0001 0003" "/run/nowhere/RoninOS"
  [ "$status" -eq 0 ]
  [ "$(cat "$esp/EFI/RoninOS/grubx64.efi")" = theirs ]
}

@test "putting another RoninOS's boot loader back needs room for one copy only, and never leaves a half copy" {
  # audit 10 (16 Dec): the folder there now was set aside before the copy, so the EFI partition had
  # to hold both; on a small one the copy failed and the failed install's GRUB stayed (a dead grub>)
  fake_efibootmgr
  esp=$(mktemp -d); mkdir -p "$esp/EFI/RoninOS"; echo grub-now > "$esp/EFI/RoninOS/grubx64.efi"
  keep=$(mktemp -d); mkdir -p "$keep/RoninOS"; echo before > "$keep/RoninOS/grubx64.efi"
  cat > "$fake/cp" <<EOF2
#!/bin/sh
# an EFI partition with room for one copy: any other RoninOS folder on it and the copy fails halfway
for f in "$esp"/EFI/RoninOS*; do [ ! -e "\$f" ] || { mkdir -p "\$3"; echo half > "\$3/half"; exit 1; }; done
exec /bin/cp "\$@"
EOF2
  chmod +x "$fake/cp"
  run undo "$esp" "0003,0000,0001" "0000 0001 0003" "$keep/RoninOS"
  echo "$output"; [ "$status" -eq 0 ]
  [ "$(cat "$esp/EFI/RoninOS/grubx64.efi")" = before ]; [ ! -e "$esp/EFI/RoninOS/half" ]
  [ "$(ls "$esp/EFI")" = RoninOS ]
  # a copy that fails for good: no half copy, and not the failed install's GRUB either (it starts a
  # system that is gone); with no folder the firmware goes on to the next boot entry
  printf '#!/bin/sh\nmkdir -p "$3"; echo half > "$3/half"; exit 1\n' > "$fake/cp"
  echo grub-now > "$esp/EFI/RoninOS/grubx64.efi"
  run undo "$esp" "0003,0000,0001" "0000 0001 0003" "$keep/RoninOS"
  echo "$output"; [ "$status" -eq 0 ]
  [ -z "$(ls "$esp/EFI")" ]
  [[ $output == *"could not put back"* ]]
}

# --- a firmware that keeps its boot entries: efibootmgr adds, deletes and orders them for real.
# $fake/parts: "<disk> <partition number> <PARTUUID> <partition>"; $fake/state: "NNNN|label|path"
fake_firmware() {
  cat > "$fake/efibootmgr" <<'EOF2'
#!/bin/bash
d=$(dirname "$0"); s=$d/state; echo "efibootmgr $*" >> "$d/calls"
case "$1" in
  ""|-v) echo "BootOrder: $(cat "$d/order")"
         while IFS='|' read -r n l p; do printf 'Boot%s* %s\t%s\n' "$n" "$l" "$p"; done < "$s" ;;
  -q) shift
      case "$1" in
        -b) grep -q "^$2|" "$s" || exit 1
            grep -v "^$2|" "$s" > "$s.new"; mv "$s.new" "$s"
            o=",$(cat "$d/order"),"; o=${o//,$2,/,}; o=${o#,}; echo "${o%,}" > "$d/order" ;;
        -o) echo "$2" > "$d/order" ;;
        -c) uuid=$(awk -v k="$3" -v p="$5" '$1 == k && $2 == p {print $3}' "$d/parts")
            for i in $(seq 0 99); do n=$(printf %04X "$i"); grep -q "^$n|" "$s" || break; done
            echo "$n|$7|HD($5,GPT,$uuid,0x800,0x100000)/$9" >> "$s"
            o=$(cat "$d/order"); echo "$n${o:+,$o}" > "$d/order" ;;
      esac ;;
esac
EOF2
  cat > "$fake/lsblk" <<'EOF2'
#!/bin/bash
d=$(dirname "$0"); dev=${!#}
case "$*" in
  *PATH,PARTUUID*) awk '{print $4, $3}' "$d/parts" ;;
  "-rno PARTUUID") awk '{print $3}' "$d/parts" ;;
  *PKNAME*) awk -v x="$dev" '$4 == x {sub("/dev/", "", $1); print $1}' "$d/parts" ;;
  *PARTN*) awk -v x="$dev" '$4 == x {print $2}' "$d/parts" ;;
  *PARTUUID*) awk -v x="$dev" '$4 == x {print $3}' "$d/parts" ;;
esac
EOF2
  printf '#!/bin/sh\necho /dev/sdb1\n' > "$fake/findmnt"        # this install's EFI partition
  chmod +x "$fake/efibootmgr" "$fake/lsblk" "$fake/findmnt"
}

@test "after a failed install, another RoninOS's entry comes back while a third RoninOS has one on another disk" {
  # audit 10 (16 Dec): the undo rebuilt an entry only when no RoninOS entry was left (grub-install
  # used to delete them all); with --no-nvram another disk's stays, and the entry was lost for good
  fake_firmware
  printf '/dev/sdb 1 bbbb-0001 /dev/sdb1\n/dev/nvme0n1 1 aaaa-0001 /dev/nvme0n1p1\n' > "$fake/parts"
  printf '%s\n' '0000|Windows Boot Manager|HD(1,GPT,bbbb-0001,0x800,0x100000)/\EFI\Microsoft\Boot\bootmgfw.efi' \
    '0003|RoninOS|HD(1,GPT,bbbb-0001,0x800,0x100000)/\EFI\RoninOS\shimx64.efi' \
    '0004|RoninOS|HD(1,GPT,aaaa-0001,0x800,0x100000)/\EFI\RoninOS\shimx64.efi' > "$fake/state"
  echo 0003,0000,0004 > "$fake/order"
  esp=$(mktemp -d); mkdir -p "$esp/EFI/RoninOS"; echo old > "$esp/EFI/RoninOS/shimx64.efi"
  # the install, as roninos-install runs it: keep, grub-install, the entry; then it fails
  args=$(keep_boot "$esp" "$(mktemp -d)/keep"); mapfile -t a <<<"$args"
  echo new > "$esp/EFI/RoninOS/shimx64.efi"
  boot_entry "$esp"
  run undo "$esp" "${a[@]}"
  echo "$output"; cat "$fake/calls" "$fake/state" "$fake/order"; [ "$status" -eq 0 ]
  [ "$(grep -c '|RoninOS|HD(1,GPT,bbbb-0001,' "$fake/state")" = 1 ]
  grep -q '^0004|RoninOS|HD(1,GPT,aaaa-0001,' "$fake/state"
  n=$(sed -n 's/^\([0-9A-F]*\)|RoninOS|HD(1,GPT,bbbb-0001,.*/\1/p' "$fake/state")
  [ "$(cat "$fake/order")" = "$n,0000,0004" ]
  [ "$(cat "$esp/EFI/RoninOS/shimx64.efi")" = old ]
}

@test "the undo brings back no entry that is still there, even with RoninOS entries on two disks" {
  fake_firmware
  printf '/dev/sdb 1 bbbb-0001 /dev/sdb1\n/dev/nvme0n1 1 aaaa-0001 /dev/nvme0n1p1\n' > "$fake/parts"
  printf '%s\n' '0000|Windows Boot Manager|HD(1,GPT,bbbb-0001,0x800,0x100000)/\EFI\Microsoft\Boot\bootmgfw.efi' \
    '0004|RoninOS|HD(1,GPT,aaaa-0001,0x800,0x100000)/\EFI\RoninOS\shimx64.efi' > "$fake/state"
  echo 0000,0004 > "$fake/order"
  esp=$(mktemp -d)
  args=$(keep_boot "$esp" "$(mktemp -d)/keep"); mapfile -t a <<<"$args"
  mkdir -p "$esp/EFI/RoninOS"; echo new > "$esp/EFI/RoninOS/shimx64.efi"
  boot_entry "$esp"
  run undo "$esp" "${a[@]}"
  echo "$output"; cat "$fake/state"; [ "$status" -eq 0 ]
  [ "$(cat "$fake/state")" = "$(printf '%s\n' '0000|Windows Boot Manager|HD(1,GPT,bbbb-0001,0x800,0x100000)/\EFI\Microsoft\Boot\bootmgfw.efi' \
    '0004|RoninOS|HD(1,GPT,aaaa-0001,0x800,0x100000)/\EFI\RoninOS\shimx64.efi')" ]
  [ "$(cat "$fake/order")" = 0000,0004 ]
  [ ! -e "$esp/EFI/RoninOS" ]
}

@test "an entry gone from before is not made twice when its RoninOS still has one on that partition" {
  fake_firmware
  printf '/dev/sdb 1 bbbb-0001 /dev/sdb1\n/dev/nvme0n1 1 aaaa-0001 /dev/nvme0n1p1\n' > "$fake/parts"
  printf '%s\n' '0004|RoninOS|HD(1,GPT,AAAA-0001,0x800,0x100000)/\EFI\RoninOS\shimx64.efi' \
    '0006|RoninOS backup|HD(1,GPT,aaaa-0001,0x800,0x100000)/\EFI\Tools\backup.efi' > "$fake/state"
  echo 0004,0006 > "$fake/order"
  entries=$(mktemp)
  printf '%s\n' 'BootOrder: 0003,0004' 'Boot0003* RoninOS	HD(1,GPT,aaaa-0001,0x800,0x100000)/\EFI\RoninOS\shimx64.efi' \
    'Boot0004* RoninOS	HD(1,GPT,AAAA-0001,0x800,0x100000)/\EFI\RoninOS\shimx64.efi' \
    'Boot0006* RoninOS backup	HD(1,GPT,aaaa-0001,0x800,0x100000)/\EFI\Tools\backup.efi' > "$entries"
  run undo "$(mktemp -d)" "0003,0004,0006" "0003 0004 0006" "" "$entries"
  echo "$output"; cat "$fake/calls" "$fake/state"; [ "$status" -eq 0 ]
  ! grep -q -- ' -c ' "$fake/calls" || false
  [ "$(cat "$fake/order")" = 0004,0006 ]
  # only "RoninOS backup" left on that partition: it is not RoninOS's entry, so one comes back
  grep -v '^0004|' "$fake/state" > "$fake/s2"; mv "$fake/s2" "$fake/state"; echo 0006 > "$fake/order"; : > "$fake/calls"
  run undo "$(mktemp -d)" "0003,0004,0006" "0003 0004 0006" "" "$entries"
  echo "$output"; cat "$fake/calls" "$fake/state"; [ "$status" -eq 0 ]
  [ "$(grep -c -- ' -c ' "$fake/calls")" = 1 ]
  grep -q '^0006|RoninOS backup|' "$fake/state"
}

@test "a try that failed to put another RoninOS's boot loader back: the next try still has its copy" {
  # audit 11 (16 Dec): the next try's keep-boot began by deleting the folder with the only copy
  fake_firmware
  printf '/dev/sdb 1 bbbb-0001 /dev/sdb1\n/dev/sdc 1 cccc-0001 /dev/sdc1\n' > "$fake/parts"
  printf '%s\n' '0003|RoninOS|HD(1,GPT,bbbb-0001,0x800,0x100000)/\EFI\RoninOS\shimx64.efi' > "$fake/state"
  echo 0003 > "$fake/order"
  esp=$(mktemp -d); mkdir -p "$esp/EFI/RoninOS"; echo theirs > "$esp/EFI/RoninOS/shimx64.efi"
  k=$(mktemp -d)/keep
  mapfile -t a < <(keep_boot "$esp" "$k")
  # the first try fails; its undo cannot put the folder back (the copy fails)
  echo new > "$esp/EFI/RoninOS/shimx64.efi"
  printf '#!/bin/sh\nexit 1\n' > "$fake/cp"; chmod +x "$fake/cp"
  undo "$esp" "${a[@]}"; rm "$fake/cp"
  [ ! -e "$esp/EFI/RoninOS" ]
  # the next try keeps that copy, and reads the boot entries again
  printf '%s\n' '0003|RoninOS|HD(1,GPT,bbbb-0001,0x800,0x100000)/\EFI\RoninOS\shimx64.efi' \
    '0005|Windows Boot Manager|HD(1,GPT,bbbb-0001,0x800,0x100000)/\EFI\Microsoft\Boot\bootmgfw.efi' > "$fake/state"
  echo 0005,0003 > "$fake/order"
  run keep_boot "$esp" "$k"
  echo "$output"; [ "$status" -eq 0 ]
  mapfile -t b <<<"$output"
  [ "${b[0]}" = 0005,0003 ]; [ "${b[1]}" = "0003 0005 " ]
  [ "$(cat "${b[2]}/shimx64.efi")" = theirs ]
  # its undo puts it back this time, and the mark goes
  echo new > "$esp/EFI/RoninOS/shimx64.efi" 2>/dev/null || { mkdir -p "$esp/EFI/RoninOS"; echo new > "$esp/EFI/RoninOS/shimx64.efi"; }
  undo "$esp" "${b[@]}"
  [ "$(cat "$esp/EFI/RoninOS/shimx64.efi")" = theirs ]
  [ ! -e "$(dirname "${b[2]}")/restore-failed" ]
}

@test "the failed install's boot loader that cannot be deleted is never taken for the other RoninOS's" {
  # review of 16 Dec: a rm that failed left the folder, mv put the copy inside it and the undo said it worked
  fake_firmware
  printf '/dev/sdb 1 bbbb-0001 /dev/sdb1\n' > "$fake/parts"
  : > "$fake/state"; : > "$fake/order"
  esp=$(mktemp -d); mkdir -p "$esp/EFI/RoninOS"; echo theirs > "$esp/EFI/RoninOS/shimx64.efi"
  k=$(mktemp -d)/keep
  mapfile -t a < <(keep_boot "$esp" "$k")
  echo broken > "$esp/EFI/RoninOS/shimx64.efi"
  printf '#!/bin/sh\nexit 1\n' > "$fake/rm"; chmod +x "$fake/rm"      # an EFI partition gone read-only
  run undo "$esp" "${a[@]}"
  /bin/rm -f "$fake/rm"
  echo "$output"; [ "$status" -eq 0 ]
  [[ $output == *"could not put back"* ]]
  [ ! -e "$esp/EFI/RoninOS/RoninOS.part" ]; [ ! -e "$esp/EFI/RoninOS/RoninOS" ]
  [ -e "$(dirname "${a[2]}")/restore-failed" ]
  [ "$(cat "${a[2]}/shimx64.efi")" = theirs ]
}

@test "a try after one whose undo worked, or after a RoninOS was installed since, keeps what is there now" {
  # review of 16 Dec: reusing an earlier try's state took a RoninOS installed since for this try's
  fake_firmware
  printf '/dev/sdb 1 bbbb-0001 /dev/sdb1\n' > "$fake/parts"
  : > "$fake/state"; : > "$fake/order"
  esp=$(mktemp -d); k=$(mktemp -d)/keep
  mapfile -t a < <(keep_boot "$esp" "$k")
  [ -z "${a[2]}" ]                                                  # nothing to keep the first time
  # a RoninOS was installed here since (same live session): the next try keeps that one
  mkdir -p "$esp/EFI/RoninOS"; echo installed > "$esp/EFI/RoninOS/shimx64.efi"
  printf '%s\n' '0001|RoninOS|HD(1,GPT,bbbb-0001,0x800,0x100000)/\EFI\RoninOS\shimx64.efi' > "$fake/state"; echo 0001 > "$fake/order"
  mapfile -t b < <(keep_boot "$esp" "$k")
  [ "${b[1]}" = "0001 " ]; [ "$(cat "${b[2]}/shimx64.efi")" = installed ]
  # a mark from an older failed undo does not count while the EFI partition has a folder
  touch "$(dirname "${b[2]}")/restore-failed"; echo installed2 > "$esp/EFI/RoninOS/shimx64.efi"
  mapfile -t c < <(keep_boot "$esp" "$k")
  [ "$(cat "${c[2]}/shimx64.efi")" = installed2 ]
  [ ! -e "$(dirname "${c[2]}")/restore-failed" ]
}

@test "a partition on the list of wiped ones that is still on a disk is not wiped: its entry stays" {
  # audit 11 (16 Dec): the list is written before wipefs; a try that failed before wiping, then an
  # install on another disk, deleted the first disk's RoninOS entry
  fake_firmware
  printf '/dev/sdb 1 cccc-0001 /dev/sdb1\n/dev/sda 1 eeee-0001 /dev/sda1\n' > "$fake/parts"
  printf '%s\n' '0001|RoninOS|HD(1,GPT,dead-0001,0x800,0x100000)/\EFI\RoninOS\shimx64.efi' \
    '0002|RoninOS|HD(1,GPT,EEEE-0001,0x800,0x100000)/\EFI\RoninOS\shimx64.efi' > "$fake/state"
  echo 0001,0002 > "$fake/order"
  esp=$(mktemp -d); mkdir -p "$esp/EFI/RoninOS"; touch "$esp/EFI/RoninOS/shimx64.efi"
  run boot_entry "$esp" dead-0001 eeee-0001
  echo "$output"; cat "$fake/state"; [ "$status" -eq 0 ]
  ! grep -q '^0001|' "$fake/state" || false
  grep -q '^0002|RoninOS|HD(1,GPT,EEEE-0001,' "$fake/state"
}

@test "a whole-disk install replaces the RoninOS entries of the partitions it wiped, and only those" {
  # audit 10 (16 Dec): the new EFI partition has a new PARTUUID, so the last install's entry on the
  # same disk never matched it: every reinstall left one more dead "RoninOS" in the firmware's menu
  fake_firmware
  printf '/dev/sdb 1 cccc-0001 /dev/sdb1\n/dev/nvme0n1 1 aaaa-0001 /dev/nvme0n1p1\n' > "$fake/parts"
  printf '%s\n' '0001|RoninOS|HD(1,GPT,DEAD-0001,0x800,0x100000)/\EFI\RoninOS\shimx64.efi' \
    '0002|RoninOS|HD(1,GPT,aaaa-0001,0x800,0x100000)/\EFI\RoninOS\shimx64.efi' \
    '0005|Windows Boot Manager|HD(1,GPT,dead-0001,0x800,0x100000)/\EFI\Microsoft\Boot\bootmgfw.efi' > "$fake/state"
  echo 0001,0005,0002 > "$fake/order"
  esp=$(mktemp -d); mkdir -p "$esp/EFI/RoninOS"; touch "$esp/EFI/RoninOS/shimx64.efi"
  run boot_entry "$esp" dead-0001 dead-0002
  echo "$output"; cat "$fake/state"; [ "$status" -eq 0 ]
  ! grep -q '^0001|' "$fake/state" || false                          # the wiped disk's RoninOS: gone
  grep -q '^0002|RoninOS|HD(1,GPT,aaaa-0001,' "$fake/state"           # another disk's: stays
  grep -q '^0005|Windows Boot Manager|' "$fake/state"                 # not RoninOS's to delete
  [ "$(grep -c '|RoninOS|HD(1,GPT,cccc-0001,' "$fake/state")" = 1 ]
}

@test "the whole-disk install reads the disk's partitions before wiping it, and the boot entry gets them" {
  f="$BATS_TEST_DIRNAME/../packages/roninos-installer/backend/roninos-install"
  w=$(grep -n 'wipefs -a "$disk"' "$f" | head -n 1 | cut -d: -f1)
  # kept on the live system: a try that failed after wiping still has its list on the next try
  r=$(grep -n 'lsblk -lno PARTUUID "$disk" >> "$wiped_file"' "$f" | head -n 1 | cut -d: -f1)
  [ -n "$r" ]; [ -n "$w" ]; [ "$r" -lt "$w" ]
  grep -q '^wiped="" wiped_file=/run/roninos-install-wiped$' "$f"
  grep -q '"$(dirname "$0")/roninos-install-boot-entry" "$T/boot/efi" $wiped' "$f"
}

@test "GRUB and shim updates on the installed system never touch the firmware's boot entries" {
  # audit 10 (16 Dec): grub-efi-amd64's and shim-signed's scripts run grub-install on every update,
  # without --no-nvram unless grub2/update_nvram is false: each update deleted any entry named
  # RoninOS, another disk's too (the VM install test checks this on the installed system)
  f="$BATS_TEST_DIRNAME/../packages/roninos-installer/backend/roninos-install"
  grep -q "grub-efi-amd64 grub2/update_nvram boolean false" "$f"
  # shim's script then asks whether to turn Secure Boot's checks off (default yes); unanswered, it
  # fails, and a shim update left apt broken on every PC with Secure Boot and a driver built here
  grep -q "shim-signed-common shim/disable_secureboot boolean false" "$f"
  o=$(grep -n 'mark offline packages' "$f" | cut -d: -f1)
  s=$(grep -n 'grub2/update_nvram boolean false' "$f" | cut -d: -f1)
  [ "$s" -gt "$o" ]
}

# --- audit 9 (16 Dec): grub-install deletes every boot entry with "RoninOS" in its text, any disk
boot_entry() { "$BATS_TEST_DIRNAME/../packages/roninos-installer/backend/roninos-install-boot-entry" "$@"; }
fake_boot_tools() { # this install's EFI partition: /dev/nvme1n1p1, PARTUUID 1111...; another RoninOS on nvme0n1
  cat > "$fake/efibootmgr" <<'EOF2'
#!/bin/sh
d=$(dirname "$0"); echo "efibootmgr $*" >> "$d/calls"
case "$*" in
  -v) printf 'BootOrder: 0001,0002,0000\n'
      printf 'Boot0000* Windows Boot Manager\tHD(1,GPT,aaaa-0000,0x800,0x100000)/\\EFI\\Microsoft\\Boot\\bootmgfw.efi\n'
      printf 'Boot0001* RoninOS\tHD(1,GPT,2222-2222,0x800,0x100000)/\\EFI\\RoninOS\\shimx64.efi\n'
      printf 'Boot0002* RoninOS\tHD(1,GPT,1111-1111,0x800,0x100000)/\\EFI\\RoninOS\\shimx64.efi\n'
      printf 'Boot0003* My roninos backup tool\tHD(1,GPT,1111-1111,0x800,0x100000)/\\EFI\\Tools\\roninos.efi\n'
      printf 'Boot0006* RoninOS backup\tHD(1,GPT,1111-1111,0x800,0x100000)/\\EFI\\Tools\\backup.efi\n' ;;
esac
EOF2
  printf '#!/bin/sh\necho /dev/nvme1n1p1\n' > "$fake/findmnt"
  cat > "$fake/lsblk" <<'EOF2'
#!/bin/sh
case "$*" in
  *PKNAME*) echo nvme1n1 ;;
  *PARTN*) echo 1 ;;
  *PARTUUID*) echo 1111-1111 ;;
esac
EOF2
  chmod +x "$fake/efibootmgr" "$fake/findmnt" "$fake/lsblk"
}

@test "the boot entry is made by RoninOS: another disk's RoninOS and other entries naming it stay" {
  fake_boot_tools
  esp=$(mktemp -d); mkdir -p "$esp/EFI/RoninOS"; touch "$esp/EFI/RoninOS/shimx64.efi" "$esp/EFI/RoninOS/grubx64.efi"
  run boot_entry "$esp"
  echo "$output"; cat "$fake/calls"; [ "$status" -eq 0 ]
  grep -qx 'efibootmgr -q -b 0002 -B' "$fake/calls"               # the one on this EFI partition: replaced
  ! grep -q -- '-b 0001 -B' "$fake/calls" || false                 # another disk's RoninOS: stays
  ! grep -q -- '-b 0003 -B' "$fake/calls" || false                 # names roninos, is not RoninOS: stays
  ! grep -q -- '-b 0006 -B' "$fake/calls" || false                 # "RoninOS backup" is not RoninOS: stays
  grep -qF 'efibootmgr -q -c -d /dev/nvme1n1 -p 1 -L RoninOS -l \EFI\RoninOS\shimx64.efi' "$fake/calls"
}

@test "without shim the boot entry starts GRUB itself" {
  fake_boot_tools
  esp=$(mktemp -d); mkdir -p "$esp/EFI/RoninOS"; touch "$esp/EFI/RoninOS/grubx64.efi"
  run boot_entry "$esp"
  [ "$status" -eq 0 ]
  grep -qF -- '-L RoninOS -l \EFI\RoninOS\grubx64.efi' "$fake/calls"
}

@test "a boot entry that cannot be made fails the install, so its cleanup puts the other system's boot back" {
  fake_boot_tools
  printf '#!/bin/sh\ncase "$*" in *" -c "*) exit 5;; esac\nexit 0\n' > "$fake/efibootmgr"
  esp=$(mktemp -d); mkdir -p "$esp/EFI/RoninOS"; touch "$esp/EFI/RoninOS/shimx64.efi"
  run boot_entry "$esp"
  [ "$status" -ne 0 ]
}

@test "the install never lets grub-install touch the firmware's boot entries" {
  f="$BATS_TEST_DIRNAME/../packages/roninos-installer/backend/roninos-install"
  while read -r l; do [[ $l == *--no-nvram* ]] || { echo "without --no-nvram: $l"; false; }; done < <(grep 'grub-install --target' "$f")
  grep -q '"$(dirname "$0")/roninos-install-boot-entry" "$T/boot/efi"' "$f"
  grep -q 'roninos-install-boot-entry' "$BATS_TEST_DIRNAME/../packages/roninos-installer/debian/rules"
}

@test "firmware that refuses the boot entry does not fail the install: RoninOS starts from the default path (CachyOS issue 98)" {
  # run for each case (audit 18 Dec: this path was only checked with grep)
  h="$BATS_TEST_DIRNAME/../packages/roninos-installer/backend/roninos-install-boot-path"
  esp=$(mktemp -d)
  # a whole disk, or an EFI partition RoninOS made itself: its default path, entry or not
  [ "$("$h" whole "" 1 "$esp")" = removable ]
  [ "$("$h" whole "" "" "$esp")" = removable ]
  [ "$("$h" alongside 1 "" "$esp")" = removable ]
  # another system's EFI partition, the entry taken: nothing more
  [ "$("$h" alongside "" 1 "$esp")" = none ]
  # ...the entry refused: the default path, when nobody else uses it
  [ "$("$h" alongside "" "" "$esp")" = fallback ]
  [ "$("$h" free "" "" "$esp")" = fallback ]
  # ...and when another system uses it: no way to start RoninOS, the install stops
  mkdir -p "$esp/EFI/BOOT"
  [ "$("$h" alongside "" "" "$esp")" = refuse ]
  f="$BATS_TEST_DIRNAME/../packages/roninos-installer/backend/roninos-install"
  # the entry's failure is caught, never the ERR trap's; the install acts on the helper's answer
  grep -q '"$(dirname "$0")/roninos-install-boot-entry" "$T/boot/efi" $wiped || entry_ok=""' "$f"
  grep -q 'boot_path=$("$(dirname "$0")/roninos-install-boot-path" "$mode" "$new_esp" "$entry_ok" "$T/boot/efi")' "$f"
  # an answer it does not know (the helper missing): the install stops, never a PC that cannot start
  c=$(sed -n '/^case $boot_path in/,/^esac/p' "$f")
  grep -q '^  \*) fail ' <<<"$c"
  grep -q 'roninos-install-boot-path' "$BATS_TEST_DIRNAME/../packages/roninos-installer/debian/rules"
  # the default path taken on a shared EFI partition goes again if the install fails later
  c=$(sed -n '/^cleanup() {/,/^}/p' "$f")
  grep -q 'made_fallback' <<<"$c"
  # a default path that is RoninOS's (removable, or fallback once the firmware refused the entry) is
  # kept current by GRUB's and shim's updates; an old shim there could stop starting (review 20 Dec)
  grep -A1 '^case $boot_path in removable|fallback) echo "grub-efi-amd64 grub2/force_efi_extra_removable boolean true"' "$f" | grep -q 'inroot debconf-set-selections'
}

@test "the install refused by the firmware says truly what was changed: Windows stays smaller (audit 18 Dec)" {
  f="$BATS_TEST_DIRNAME/../packages/roninos-installer/backend/roninos-install"
  # "Nothing was changed." was said after Windows had been made smaller
  m=$(sed -n '/^refused_entry() {/,/^}/p' "$f")
  [ -n "$m" ]
  # the function itself, with fail() saying what it was given
  run bash -c "fail() { echo \"\$1\"; }; $m"$'\n'"shrunk=; refused_entry"
  [[ $output == *"Nothing was changed."* ]]
  [[ $output != *"stays smaller"* ]]
  run bash -c "fail() { echo \"\$1\"; }; $m"$'\n'"shrunk=1; refused_entry"
  [[ $output == *"Windows keeps all its files but stays smaller"* ]]
  [[ $output != *"Nothing was changed"* ]]
  # shrunk is marked right after Windows is made smaller, and nowhere else
  [ "$(grep -c '^ *shrunk=1$' "$f")" = 1 ]
  [ "$(grep -n '^ *shrunk=1$' "$f" | cut -d: -f1)" = "$(( $(grep -n 'ntfsresize --force --no-progress-bar -s "$want" "$win"' "$f" | cut -d: -f1) + 1 ))" ]
}

@test "the login screen gets RoninOS's Hyprland config, and the console its keymap, for the keyboard chosen (VM 17 Dec)" {
  b=packages/roninos-installer/backend/roninos-install
  grep -q 'command = "/usr/lib/roninos/greeter-start"' $b
  ! grep -q 'XKB_DEFAULT_LAYOUT=$kb' $b || false   # Hyprland never read it
  # the console's keymap, saved before the initramfs is ever made again (its next update takes it)
  grep -q 'inroot setupcon --force --save-only' $b
  [ "$(grep -n 'inroot setupcon' $b | cut -d: -f1)" -lt "$(grep -n 'update_initramfs=yes' $b | cut -d: -f1)" ]
}

# The disk(s) the live system runs from, however it was started (audit 18 Dec: booted as a file,
# from Ventoy or GRUB's loopback, the stick itself was offered and "whole disk" wiped it).
live_fakes() { # <medium source> [<partition holding the ISO file>] ; a loop0 backed by that file, a Ventoy map on sdc1
  L=$(mktemp -d); mkdir -p "$L/sys/block/loop0/loop"; echo /run/live/findiso/boot/roninos.iso > "$L/sys/block/loop0/loop/backing_file"
  cat > "$fake/findmnt" <<SH
#!/bin/sh
case "\$*" in
  "-no SOURCE /run/live/medium") echo "$1" ;;
  "-no SOURCE /run/live/findiso") [ "$1" = /dev/loop0 ] && echo ${2:-/dev/sdb1} ;;
  "-no SOURCE -T /run/live/findiso/boot/roninos.iso") echo ${2:-/dev/sdb1} ;;
  *) exit 1 ;;
esac
SH
  cat > "$fake/lsblk" <<'SH'
#!/bin/sh
case "$*" in
  *-J*) cat "$(dirname "$0")/lsblk.json" ;;
  "-s -lnpo NAME,TYPE /dev/sda1") printf '/dev/sda1 part\n/dev/sda disk\n' ;;
  "-s -lnpo NAME,TYPE /dev/sdb1") printf '/dev/sdb1 part\n/dev/sdb disk\n' ;;
  "-s -lnpo NAME,TYPE /dev/mapper/ventoy") printf '/dev/mapper/ventoy dm\n/dev/sdc1 part\n/dev/sdc disk\n' ;;
  "-s -lnpo NAME,TYPE /dev/loop0") printf '/dev/loop0 loop\n' ;;
  "-s -lnpo NAME,TYPE /dev/sr0") printf '/dev/sr0 rom\n' ;;
  *PKNAME*/dev/sda1*) echo sda ;;
  *) exit 1 ;;
esac
SH
  chmod +x "$fake/findmnt" "$fake/lsblk"
}

@test "the live system's own disk is found however it was started: a stick, an ISO file (Ventoy, GRUB loopback), a DVD (audit 18 Dec)" {
  h="$BATS_TEST_DIRNAME/../packages/roninos-installer/backend/roninos-live-disks"
  live_fakes /dev/sda1;          run env RONINOS_SYSFS="$L/sys" "$h"; [ "$output" = /dev/sda ]
  live_fakes /dev/loop0;         run env RONINOS_SYSFS="$L/sys" "$h"; [ "$output" = /dev/sdb ]
  live_fakes /dev/mapper/ventoy; run env RONINOS_SYSFS="$L/sys" "$h"; [ "$output" = /dev/sdc ]
  live_fakes /dev/sr0;           run env RONINOS_SYSFS="$L/sys" "$h"; [ "$status" -eq 0 ]; [ -z "$output" ]
}

@test "a stick the ISO was started from as a file is not offered to install on (Ventoy; audit 18 Dec)" {
  # sda holds the ISO file here (findiso), the medium is a loop device
  cat > "$fake/lsblk.json.ventoy" <<'EOF2'
{"blockdevices":[
 {"name":"sda","path":"/dev/sda","type":"disk","size":68719476736,"model":"Ventoy stick","rota":false,"rm":true,
  "children":[{"name":"sda1","path":"/dev/sda1","type":"part","size":68719476736,"fstype":"exfat","start":2048}]},
 {"name":"vdb","path":"/dev/vdb","type":"disk","size":107374182400,"model":null,"rota":true,"rm":false},
 {"name":"loop0","path":"/dev/loop0","type":"loop","size":3000000000}]}
EOF2
  mv "$fake/lsblk.json.ventoy" "$fake/lsblk.json"
  live_fakes /dev/loop0 /dev/sda1
  run env RONINOS_SYSFS="$L/sys" "$probe"
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$(jq -r '[.disks[].path] | join(" ")' <<<"$output")" = "/dev/vdb" ]
}

@test "the install itself refuses the live system's disks with the same helper (audit 18 Dec)" {
  # the install's own check runs (audit 18 Dec: this was a grep), with the helper beside it as in the
  # package; a whole install needs a real block device, which this container has none of
  b="$BATS_TEST_DIRNAME/../packages/roninos-installer/backend/roninos-install"
  check=$(sed -n '/^while read -r live_disk; do$/,/roninos-live-disks")$/p' "$b")
  [ "$(wc -l <<<"$check")" -eq 3 ]
  d=$(mktemp -d); cp "$b" "$BATS_TEST_DIRNAME/../packages/roninos-installer/backend/roninos-live-disks" "$d/"
  refuses() {  # DISK -> what the install's check says
    env RONINOS_SYSFS="$L/sys" disk="$1" LIVE_MEDIUM=/run/live/medium bash -c 'set -Eeuo pipefail
fail() { echo "FAILED $*"; exit 1; }; set -- x; cd /; exec 4<&0; '"$(sed 's|"$(dirname "$0")/|"'"$d"'/|' <<<"$check")"'
echo accepted'
  }
  live_fakes /dev/loop0          # the ISO file on sdb (Ventoy, GRUB loopback)
  [ "$(refuses /dev/sdb)" = "FAILED That is the USB stick RoninOS is running from." ]
  [ "$(refuses /dev/vdb)" = accepted ]
  live_fakes /dev/sda1           # a plain stick
  [ "$(refuses /dev/sda)" = "FAILED That is the USB stick RoninOS is running from." ]
  [ "$(refuses /dev/sdb)" = accepted ]
  ! grep -q 'PKNAME "$live_src"' "$b" || false
}

@test "a disk too small for RoninOS is listed as such, so the installer can say why it is not offered (audit 18 Dec)" {
  run "$probe"
  [ "$status" -eq 0 ]
  [ "$(jq -c '.tooSmall' <<<"$output")" = "[{\"path\":\"/dev/vdc\",\"model\":\"Small\",\"size\":$((20*G))}]" ]
}

@test "a USB stick is never the disk blamed for being too small: the PC's own disk may just be unseen (audit 18 Dec)" {
  # the internal NVMe hidden (Intel RST/VMD), an 8 GB stick and a small USB disk that says it is not
  # removable: "Your disk is too small" pointed at the stick
  cat > "$fake/lsblk.json" <<'EOF2'
{"blockdevices":[
 {"name":"sdb","path":"/dev/sdb","type":"disk","size":8000000000,"model":"Stick","rota":false,"rm":true,"tran":"usb"},
 {"name":"sdc","path":"/dev/sdc","type":"disk","size":16000000000,"model":"USB SSD","rota":false,"rm":false,"tran":"usb"},
 {"name":"mmcblk0","path":"/dev/mmcblk0","type":"disk","size":32000000000,"model":"eMMC","rota":false,"rm":false,"tran":null}]}
EOF2
  run "$probe"
  echo "$output"
  [ "$status" -eq 0 ]
  # the PC's own small disk is still said by name
  [ "$(jq -r '[.tooSmall[].path] | join(" ")' <<<"$output")" = "/dev/mmcblk0" ]
  # with no disk of its own but a stick: none blamed, and "No disk found" says what to check
  jq '.blockdevices |= map(select(.name != "mmcblk0"))' "$fake/lsblk.json" > "$fake/l2" && mv "$fake/l2" "$fake/lsblk.json"
  run "$probe"
  [ "$(jq -c '.tooSmall' <<<"$output")" = "[]" ]
  grep -q 'AHCI' "$BATS_TEST_DIRNAME/../packages/roninos-installer/tui/roninos_installer_tui/app.py"
}

@test "the install's own size check says the size the installer shows (40 GiB is 43 GB)" {
  b="$BATS_TEST_DIRNAME/../packages/roninos-installer/backend/roninos-install"
  ! grep -q 'it needs 40 GB' "$b" || false
  m=$(sed -n 's/^MIN_RONINOS=\$((\(.*\) \* GiB))$/\1/p' "$b")
  [ "$m" = 40 ]
  grep -q 'it needs at least $(( (MIN_RONINOS + 999999999) / 1000000000 )) GB' "$b"
  [ $(( (m * 1024 ** 3 + 999999999) / 1000000000 )) = 43 ]
}

@test "with Windows on this PC the clock is kept in local time, as Windows keeps it, its EFI partition on any disk (audit 18 Dec)" {
  b="$BATS_TEST_DIRNAME/../packages/roninos-installer/backend/roninos-install"
  c=$(sed -n '/^windows_on_pc() {/,/^fi$/p' "$b")
  [ -n "$c" ]
  bin=$(mktemp -d); T=$(mktemp -d); mkdir -p "$T/etc" "$T/boot/efi"
  # two disks: RoninOS's EFI partition (sda1) and Windows' own on the other disk (nvme0n1p1)
  printf '#!/bin/sh\nprintf "/dev/sda1 c12a7328-f81f-11d2-ba4b-00a0c93ec93b\\n/dev/sda2 0fc63daf-8483-4772-8e79-3d69d8477de4\\n/dev/nvme0n1p1 C12A7328-F81F-11D2-BA4B-00A0C93EC93B\\n"\n' > "$bin/lsblk"
  printf '#!/bin/sh\necho "$*" >> %s/mdir.calls\n[ "$3" = "${WIN:-}" ]\n' "$bin" > "$bin/mdir"
  chmod +x "$bin"/*
  run env PATH="$bin:$PATH" T="$T" WIN=/dev/nvme0n1p1 bash -c "$c"
  [ "$(cat "$T/etc/adjtime")" = "$(printf '0.0 0 0.0\n0\nLOCAL')" ]
  # no Windows anywhere: UTC (no adjtime written), and only EFI partitions were looked at
  rm -f "$T/etc/adjtime" "$bin/mdir.calls"
  run env PATH="$bin:$PATH" T="$T" WIN=none bash -c "$c"
  [ ! -e "$T/etc/adjtime" ]
  [ "$(wc -l < "$bin/mdir.calls")" -eq 2 ]
  ! grep -q sda2 "$bin/mdir.calls" || false
  # Windows on the EFI partition RoninOS uses, already mounted
  mkdir -p "$T/boot/efi/EFI/Microsoft/Boot"; touch "$T/boot/efi/EFI/Microsoft/Boot/bootmgfw.efi"
  run env PATH="$bin:$PATH" T="$T" WIN=none bash -c "$c"
  grep -qx LOCAL "$T/etc/adjtime"
  # after the EFI partition is mounted in the new system
  [ "$(grep -n 'mount "$esp" "$T/boot/efi"' "$b" | cut -d: -f1)" -lt "$(grep -n '^windows_on_pc() {' "$b" | cut -d: -f1)" ]
}

@test "with Windows on the PC, the PC's clock itself is put on local time at the end, the live session's sync stopped first (audit 18 Dec)" {
  h="$BATS_TEST_DIRNAME/../packages/roninos-installer/backend/roninos-install-rtc-local"
  b="$BATS_TEST_DIRNAME/../packages/roninos-installer/backend/roninos-install"
  bin=$(mktemp -d)
  printf '#!/bin/sh\necho "timedatectl $*" >> %s/calls\n' "$bin" > "$bin/timedatectl"
  printf '#!/bin/sh\necho "systemctl $*" >> %s/calls\n' "$bin" > "$bin/systemctl"
  printf '#!/bin/sh\necho "hwclock $* TZ=$TZ" >> %s/calls\n' "$bin" > "$bin/hwclock"
  chmod +x "$bin"/*
  run env PATH="$bin:$PATH" RONINOS_ADJTIMEX=skip "$h" Europe/Madrid
  echo "$output"; cat "$bin/calls"
  [ "$status" -eq 0 ]
  # the sync stopped without timedatectl, which makes the live system's systemd reload (CI 18 Dec:
  # the alongside install test caught it); stopping a unit reloads nothing
  [ "$(sed -n 1p "$bin/calls")" = "systemctl stop systemd-timesyncd.service" ]
  ! grep -q timedatectl "$bin/calls" || false
  [ "$(sed -n 2p "$bin/calls")" = "hwclock --systohc --localtime TZ=Europe/Madrid" ]
  [[ $output == *"kernel clock marked unsynchronised"*"the PC's clock is on local time"* ]]
  # hwclock failing (a VM without a clock): said, and the install is not failed by it
  printf '#!/bin/sh\nexit 1\n' > "$bin/hwclock"
  run env PATH="$bin:$PATH" RONINOS_ADJTIMEX=skip "$h" Europe/Madrid
  [ "$status" -eq 0 ]
  [[ $output == *"stays as it was"* ]]
  # a time zone that is not one: refused
  run env PATH="$bin:$PATH" RONINOS_ADJTIMEX=skip "$h" 'Nowhere/../../etc/passwd'
  [ "$status" -ne 0 ]
  # the install calls it only with Windows on the PC, after the boot loader, before it is done
  grep -q '^  local_rtc=1$' "$b"
  [ "$(grep -n 'inroot update-grub$' "$b" | tail -n 1 | cut -d: -f1)" -lt "$(grep -n 'roninos-install-rtc-local" "$tz"' "$b" | cut -d: -f1)" ]
  [ "$(grep -n 'roninos-install-rtc-local" "$tz"' "$b" | cut -d: -f1)" -lt "$(grep -n '^installed=1$' "$b" | cut -d: -f1)" ]
  grep -q 'install -Dm755 backend/roninos-install-rtc-local' "$BATS_TEST_DIRNAME/../packages/roninos-installer/debian/rules"
}

@test "the WiFi joined on the USB stick is kept on the installed system, for every user (audit 18 Dec)" {
  b="$BATS_TEST_DIRNAME/../packages/roninos-installer/backend/roninos-install"
  c=$(sed -n '/^nmc=/,/^done/p' "$b")
  # run that part alone, against a fake live connection made by the live user
  live=$(mktemp -d); T=$(mktemp -d)
  printf '[connection]\nid=Home\ntype=wifi\npermissions=user:ronin;\n\n[wifi-security]\npsk=secret\n' > "$live/Home.nmconnection"
  RONINOS_NM_CONNECTIONS="$live" T="$T" bash -c "$c"
  f="$T/etc/NetworkManager/system-connections/Home.nmconnection"
  [ "$(stat -c %a "$f")" = 600 ]
  ! grep -q '^permissions=' "$f" || false
  grep -q '^psk=secret$' "$f"
  # none on the stick: nothing made
  T2=$(mktemp -d); RONINOS_NM_CONNECTIONS="$(mktemp -d)" T="$T2" bash -c "$c"
  [ ! -e "$T2/etc/NetworkManager" ]
}

@test "the installer asks nobody on the internet where the PC is: the time zone comes from the language (audit 18 Dec)" {
  # it asked geoip.ubuntu.com, which sent the person's address to Canonical without saying so
  d="$BATS_TEST_DIRNAME/../packages/roninos-installer"
  ! grep -rqiE 'geoip|urllib|urlopen|timezone-guess' "$d/backend" "$d/tui/roninos_installer_tui" "$d/data" || false
}

# a sign-file as the kernel's (scripts/sign-file): PKCS#7 over the module, then the signature's
# description and the magic line
fake_sign_file() {
  cat > "$1" <<'EOS'
#!/bin/bash
set -e
key=$2; pub=$3; m=$4
openssl x509 -inform DER -in "$pub" -out "$m.pem"
openssl cms -sign -binary -noattr -nocerts -nosmimecap -md "$1" -signer "$m.pem" -inkey "$key" -in "$m" -outform DER -out "$m.p7s"
cat "$m.p7s" >> "$m"
printf '\0\0\2\0\0\0\0\0' >> "$m"; python3 -c "import struct,sys,os; sys.stdout.buffer.write(struct.pack('>I', os.path.getsize('$m.p7s')))" >> "$m"
printf '~Module signature appended~\n' >> "$m"; rm -f "$m.pem" "$m.p7s"
EOS
  chmod +x "$1"
}

@test "the ISO's DKMS modules are signed with this PC's own key without being built again (owner 18 Dec: 38 of 99 s)" {
  s="$BATS_TEST_DIRNAME/../packages/roninos-installer/backend/roninos-install-sign-modules"
  T=$(mktemp -d); d="$T/lib/modules/7.3.4+deb13-amd64/updates/dkms"; mkdir -p "$d" "$T/var/lib/dkms"
  fake_sign_file "$T/sign-file"
  # the ISO's: signed with the build's key, which did not ship
  openssl req -new -x509 -nodes -days 1 -subj "/CN=ISO build key/" -newkey rsa:2048 -keyout "$T/old.key" -outform DER -out "$T/old.pub" 2>/dev/null
  # two small ELF files (objcopy wraps bytes in one; no compiler in the CI image)
  printf 'module one' > "$T/a.bin"; objcopy -I binary -O elf64-x86-64 -B i386:x86-64 "$T/a.bin" "$d/one.ko"
  printf 'module two' > "$T/b.bin"; objcopy -I binary -O elf64-x86-64 -B i386:x86-64 "$T/b.bin" "$T/two.ko"
  "$T/sign-file" sha512 "$T/old.key" "$T/old.pub" "$d/one.ko"; "$T/sign-file" sha512 "$T/old.key" "$T/old.pub" "$T/two.ko"
  xz --check=crc32 -c "$T/two.ko" > "$d/two.ko.xz"; chmod 600 "$d/two.ko.xz"
  # DKMS's own copy, which a later `dkms install` puts back in place (review 20 Dec)
  t="$T/var/lib/dkms/one/1.0/7.3.4+deb13-amd64/x86_64/module"; mkdir -p "$t"; cp "$d/one.ko" "$t/one.ko"
  # this PC's
  openssl req -new -x509 -nodes -days 1 -subj "/CN=this PC/" -newkey rsa:2048 -keyout "$T/var/lib/dkms/mok.key" -outform DER -out "$T/var/lib/dkms/mok.pub" 2>/dev/null
  RONINOS_SIGN_FILE="$T/sign-file" run "$s" "$T"
  [ "$status" -eq 0 ]
  for m in "$d/one.ko" "$d/two.ko.xz" "$t/one.ko"; do
    run python3 "$BATS_TEST_DIRNAME/vm/modsig-verify.py" "$m" "$T/var/lib/dkms/mok.pub"
    [ "$status" -eq 0 ]
    ! python3 "$BATS_TEST_DIRNAME/vm/modsig-verify.py" "$m" "$T/old.pub" >/dev/null 2>&1 || false
  done
  # what the module is stays the same; its file keeps its mode
  [ "$(stat -c %a "$d/two.ko.xz")" = 600 ]
  xz -dc "$d/two.ko.xz" > "$T/two.out"; objcopy "$T/two.out" "$T/two.elf"; objcopy "$T/two.ko" "$T/two.ref"; cmp "$T/two.elf" "$T/two.ref"
  # a module it cannot handle (another compression) fails it, so the install builds them all again
  touch "$d/three.ko.zst"
  RONINOS_SIGN_FILE="$T/sign-file" run "$s" "$T"
  [ "$status" -ne 0 ]
  # no key, or no sign-file: fails too
  rm "$d/three.ko.zst" "$T/var/lib/dkms/mok.key"
  RONINOS_SIGN_FILE="$T/sign-file" run "$s" "$T"; [ "$status" -ne 0 ]
  rm -rf "$T"
}

@test "the install signs the modules without building them, and builds them again only when that fails" {
  f="$BATS_TEST_DIRNAME/../packages/roninos-installer/backend/roninos-install"
  grep -q 'roninos-install-sign-modules' "$BATS_TEST_DIRNAME/../packages/roninos-installer/debian/rules"
  # the install's own lines, from the Nvidia step to the signing, run with stand-ins (audit 20 Dec:
  # this test only looked for the lines)
  fake=$(mktemp -d); T=$(mktemp -d); mkdir -p "$T/usr/sbin" "$T/var/lib/dkms"; printf '#!/bin/sh\n' > "$T/usr/sbin/dkms"; chmod +x "$T/usr/sbin/dkms"
  export CALLS="$fake/calls" T
  { echo 'say() { :; }; mark() { :; }; progress() { :; }'
    echo 'inroot() { echo "inroot $*" >> "$CALLS"; case "$*" in "dkms generate_mok") touch "$T/var/lib/dkms/mok.key" ;; esac; }'
    sed -n '/^nvidia_in=""$/,/could not sign the kernel modules with a new key/p' "$f"; echo fi; } > "$fake/run.sh"
  grep -q 'roninos-install-nvidia" "$T"' "$fake/run.sh"
  printf '#!/bin/sh\necho "${FLAVOUR:-}"\n' > "$fake/roninos-install-probe"
  # Nvidia's driver from the internet: DKMS makes this PC's key as it builds
  printf '#!/bin/sh\necho nvidia >> "$CALLS"\n[ -z "${NV_MAKES_KEY:-}" ] || echo key > "$T/var/lib/dkms/mok.key"\n' > "$fake/roninos-install-nvidia"
  printf '#!/bin/sh\necho "sign $1" >> "$CALLS"\nexit ${SIGN_RC:-0}\n' > "$fake/roninos-install-sign-modules"
  chmod +x "$fake"/roninos-install-*
  # no Nvidia: the key is made, the modules signed, nothing built
  run env FLAVOUR= RONINOS_NVIDIA_FLAVOUR= bash "$fake/run.sh"; [ "$status" -eq 0 ]
  [ "$(cat "$CALLS")" = "$(printf 'inroot dkms generate_mok\nsign %s' "$T")" ]
  # the driver from the internet made the key: the ISO's modules are still signed with it, no new key
  rm -f "$CALLS" "$T/var/lib/dkms/mok.key"
  run env FLAVOUR=nvidia NV_MAKES_KEY=1 bash "$fake/run.sh"; [ "$status" -eq 0 ]
  [ "$(cat "$CALLS")" = "$(printf 'nvidia\nsign %s' "$T")" ]
  # signing fails: every module is built again
  rm -f "$CALLS" "$T/var/lib/dkms/mok.key"
  run env FLAVOUR= SIGN_RC=1 bash "$fake/run.sh"; [ "$status" -eq 0 ]
  grep -q '^inroot sh -c ' "$CALLS"; grep -q 'dkms build --force' "$CALLS"
  # a key there before the install (an image that had one): nothing signed or built
  rm -f "$CALLS"; touch "$T/var/lib/dkms/mok.key"
  run env FLAVOUR= bash "$fake/run.sh"; [ "$status" -eq 0 ]; [ ! -e "$CALLS" ]
  rm -rf "$fake" "$T"
}
