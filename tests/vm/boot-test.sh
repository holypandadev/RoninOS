#!/bin/bash
# Boot a RoninOS self-test ISO in QEMU and wait for its verdict on the serial console.
#
#   tests/vm/boot-test.sh <iso> [--secure-boot] [--break=shell|hyprland] [--late-driver] [--out DIR]
#
# Exit 0 only when the serial log has "RONINOS-SELFTEST: PASS" within $BOOT_TIMEOUT seconds
# (default 600). Writes DIR/serial.log, DIR/screenshot.png and DIR/idle.json (default out/vm).
# --secure-boot starts the stick with Secure Boot on (Microsoft's keys) instead: its boot menu must be
# only the notice that says to turn Secure Boot off, and each of its entries and keys must do what it
# says (tests/vm/secure_boot_menu.py, which writes DIR/secure-boot-menu.log and DIR/sb-*.png).
# --late-driver: the graphics driver arrives while the splash is on the firmware's screen, as on a real PC;
# the verdict is then "RONINOS-LATE-DRIVER: PASS" (tests/vm/selftest/late-driver.sh).
# Needs qemu-system-x86_64, ovmf, xorriso, python3; uses /dev/kvm when present.
set -euo pipefail

die() { echo "boot-test: $*" >&2; exit 2; }
[ $# -ge 1 ] || die "usage: $0 <iso> [--secure-boot] [--break=shell|hyprland] [--late-driver] [--out DIR]"
iso=$(realpath "$1"); shift
sb=0 brk= late= out=out/vm
while [ $# -gt 0 ]; do
  case $1 in
    --secure-boot) sb=1 ;;
    --late-driver) late=1 ;;
    --break=shell|--break=hyprland) brk=${1#--break=} ;;
    --out) out=$2; shift ;;
    *) die "unknown option $1" ;;
  esac
  shift
done
[ -f "$iso" ] || die "no ISO at $iso"
[ -z "$brk" ] || [ -z "$late" ] || die "--break and --late-driver do not go together"
mkdir -p "$out"; out=$(realpath "$out")
if [ "$sb" = 1 ]; then
  [ -z "$brk$late" ] || die "--secure-boot goes alone"
  exec python3 "$(dirname "$0")/secure_boot_menu.py" --cdrom "$iso" --out "$out"
fi
work=$(mktemp -d); trap 'kill "$qpid" 2>/dev/null || true; rm -rf "$work"' EXIT
rm -f "$out/serial.log" "$out/screenshot.png" "$out/idle.json"

# Boot the ISO's kernel directly so the self-test break flag reaches the kernel command line,
# while the firmware (and shim/GRUB) path is still exercised by a normal boot when no break is set.
code=/usr/share/OVMF/OVMF_CODE_4M.fd vars=/usr/share/OVMF/OVMF_VARS_4M.fd
[ -f "$code" ] || die "missing $code (install ovmf)"
cp "$vars" "$work/vars.fd"

boot=(-cdrom "$iso") gpu=virtio-vga says=RONINOS-SELFTEST extra="console=ttyS0 roninos.desktop roninos.selftest.break=$brk"
if [ -n "$late" ]; then
  # no console= : the splash would leave the screen for the serial line. drm.debug: who asks the card what
  # (0x10 has the "mode changed" the verdict reads)
  gpu=VGA says=RONINOS-LATE-DRIVER extra="roninos.selftest.late-driver modprobe.blacklist=bochs drm.debug=0x15 log_buf_len=16M"
fi
if [ -n "$brk$late" ]; then
  # Same kernel, initrd and command line as the ISO's first GRUB entry, plus the flags.
  # The file names carry the kernel version, so they are read from grub.cfg. findiso= holds a
  # GRUB variable that means nothing on a direct kernel boot, so it is dropped.
  xorriso -osirrox on -indev "$iso" -extract /boot/grub/grub.cfg "$work/grub.cfg" >/dev/null 2>&1 \
    || die "cannot read /boot/grub/grub.cfg from $iso"
  read -r kernel append < <(sed -n 's/^[[:space:]]*linux[[:space:]]\+//p' "$work/grub.cfg" | head -n1)
  initrd=$(sed -n 's/^[[:space:]]*initrd[[:space:]]\+//p' "$work/grub.cfg" | head -n1)
  [ -n "$kernel" ] && [ -n "$initrd" ] || die "no kernel or initrd in the ISO's grub.cfg"
  append=$(printf '%s\n' "$append" | sed 's/[[:space:]]*findiso=[^[:space:]]*//g')
  xorriso -osirrox on -indev "$iso" -extract "$kernel" "$work/vmlinuz" -extract "$initrd" "$work/initrd.img" >/dev/null 2>&1 \
    || die "cannot extract $kernel and $initrd from $iso"
  boot+=(-kernel "$work/vmlinuz" -initrd "$work/initrd.img" -append "$append $extra")
fi

accel=(); [ -w /dev/kvm ] && accel=(-enable-kvm -cpu host)
# Two blank disks, one reporting as an SSD and one as a hard disk, for the I/O scheduler rule.
truncate -s 64M "$work/ssd.img" "$work/hdd.img"
disks=(-device virtio-scsi-pci,id=scsi0
  -drive if=none,id=ssd,format=raw,file="$work/ssd.img" -device scsi-hd,drive=ssd,rotation_rate=1
  -drive if=none,id=hdd,format=raw,file="$work/hdd.img" -device scsi-hd,drive=hdd,rotation_rate=7200)
qemu-system-x86_64 "${accel[@]}" -machine q35,smm=on -m 4096 -smp 2 \
  -global driver=cfi.pflash01,property=secure,value=on \
  -drive if=pflash,format=raw,unit=0,readonly=on,file="$code" \
  -drive if=pflash,format=raw,unit=1,file="$work/vars.fd" \
  "${boot[@]}" "${disks[@]}" -device "$gpu" -display none \
  -serial file:"$out/serial.log" -qmp unix:"$work/qmp.sock",server,nowait \
  -nic user,model=virtio-net-pci &
qpid=$!

qmp() { # qmp <json command>
  python3 - "$work/qmp.sock" "$1" <<'EOF'
import json, socket, sys
s = socket.socket(socket.AF_UNIX); s.connect(sys.argv[1]); f = s.makefile("rw")
f.readline(); f.write('{"execute":"qmp_capabilities"}\n'); f.flush(); f.readline()
f.write(sys.argv[2] + "\n"); f.flush(); print(f.readline().strip())
EOF
}

shot() { # shot <file.png>: dump the VM's screen to a PNG
  qmp "{\"execute\":\"screendump\",\"arguments\":{\"filename\":\"$work/screen.ppm\"}}" >/dev/null 2>&1 || return 0
  sleep 1
  python3 -c 'import sys; from PIL import Image; Image.open(sys.argv[1]).save(sys.argv[2])' "$work/screen.ppm" "$1" 2>/dev/null \
    || cp "$work/screen.ppm" "${1%.png}.ppm" 2>/dev/null || true
}
rm -f "$out"/shot-*.png "$out"/shot-*.ppm
# The guest prints "RONINOS-SHOT: <name>" and holds the screen still for a few seconds;
# each name is captured once, to DIR/shot-<name>.png.
deadline=$((SECONDS + ${BOOT_TIMEOUT:-600})) verdict= shots=" "
while [ $SECONDS -lt $deadline ] && kill -0 "$qpid" 2>/dev/null; do
  for name in $(grep -ao 'RONINOS-SHOT: [a-z0-9-]\+' "$out/serial.log" 2>/dev/null | sed 's/^RONINOS-SHOT: //'); do
    case $shots in *" $name "*) continue ;; esac
    shot "$out/shot-$name.png"; shots="$shots$name "
  done
  verdict=$(grep -ao "$says: [A-Z]\+.*" "$out/serial.log" 2>/dev/null | head -n1 || true)
  [ -n "$verdict" ] && break
  sleep 1
done
shot "$out/screenshot.png"
grep -ao 'RONINOS-IDLE: {.*}' "$out/serial.log" | head -n1 | sed 's/^RONINOS-IDLE: //' > "$out/idle.json" || true
[ -s "$out/idle.json" ] || rm -f "$out/idle.json"

echo "${verdict:-$says: TIMEOUT}"
[[ $verdict == "$says: PASS"* ]]
