#!/usr/bin/env bats
# The Nvidia persistence daemon's udev rule (roninos-nvidia, roninos-nvidia-legacy), run through udev's
# own `udevadm test` on a simulated sysfs: the nvidia driver coming up asks for the daemon; another
# driver, the driver going away, and a card found with no driver (620's own rule turned off) do not.
# Needs DEBS=<built .debs>, NVDEBS=<the mirrored Nvidia .debs> and a container that may mount
# (a private mount namespace over /sys and the rules folders):
#   docker run --rm --privileged -v "$PWD:/src" -v "$PWD/.git:/src/.git:ro" -v "$PWD/tools/hooks:/src/tools/hooks:ro" -w /src roninos-build env DEBS=out/debs NVDEBS=out/debs bats tests/nvidia-udev.bats
# Without those it fails, never skips: CI runs it on every change (audit 20 Dec).

setup() {
  [ -n "${DEBS:-}" ] && [ -n "${NVDEBS:-}" ] || { echo "set DEBS and NVDEBS"; false; }
  unshare -m true || { echo "this test needs a container that may mount: docker run --privileged (see the top of this file)"; false; }
  command -v udevadm >/dev/null || { apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends udev >/dev/null; }
  W=$(mktemp -d)
  dpkg-deb -x "$DEBS"/roninos-nvidia_*_all.deb "$W/pkg"
  dpkg-deb -x "$NVDEBS/nvidia-persistenced_$(awk '/\/nvidia-driver_/{print $3; exit}' packages/roninos-nvidia/mirror.list)_amd64.deb" "$W/nv620"
  [ -f "$W/nv620/usr/lib/udev/rules.d/60-nvidia-persistenced.rules" ]
}

# udevadm test <action> <syspath> in a mount namespace of its own: a simulated sysfs with the nvidia
# and nouveau PCI drivers and one Nvidia card (0000:01:00.0, VGA, no driver), and the rules folders as
# the installed system has them: 620's own rule in /usr/lib, RoninOS's rule and (unless MASK=0) the
# link to /dev/null that turns 620's off. Prints udev's properties for the event.
udev_test() { # action syspath
  MASK=${MASK:-1} W=$W unshare -m bash -c '
    set -e
    mount -t tmpfs none /sys/bus/pci && mkdir -p /sys/bus/pci/drivers/nvidia /sys/bus/pci/drivers/nouveau /sys/bus/pci/devices
    touch /sys/bus/pci/drivers/nvidia/uevent /sys/bus/pci/drivers/nouveau/uevent
    mount -t tmpfs none /sys/devices && c=/sys/devices/pci0000:00/0000:01:00.0 && mkdir -p $c
    echo 0x10de > $c/vendor; echo 0x030000 > $c/class; printf "PCI_ID=10DE:2484\nPCI_SLOT_NAME=0000:01:00.0\n" > $c/uevent
    ln -s ../../../bus/pci $c/subsystem; ln -s ../../../devices/pci0000:00/0000:01:00.0 /sys/bus/pci/devices/0000:01:00.0
    cp -a /usr/lib/udev/rules.d "$W/lib-rules"; mount -t tmpfs none /usr/lib/udev/rules.d; cp -a "$W/lib-rules/." /usr/lib/udev/rules.d/
    cp "$W/nv620/usr/lib/udev/rules.d/60-nvidia-persistenced.rules" "$W/pkg/usr/lib/udev/rules.d/61-roninos-nvidia-persistenced.rules" /usr/lib/udev/rules.d/
    mkdir -p /etc/udev/rules.d; mount -t tmpfs none /etc/udev/rules.d
    [ "$MASK" = 0 ] || cp -a "$W/pkg/etc/udev/rules.d/60-nvidia-persistenced.rules" /etc/udev/rules.d/
    SYSTEMD_DEVICE_VERIFY_SYSFS=0 udevadm test --action="$1" "$2" 2>&1' _ "$1" "$2"
}

@test "the nvidia driver coming up asks systemd for the persistence daemon" {
  run udev_test add /sys/bus/pci/drivers/nvidia; echo "$output"
  [ "$status" -eq 0 ]
  echo "$output" | grep -qx '  SUBSYSTEM=drivers'
  echo "$output" | grep -qx '  SYSTEMD_WANTS=nvidia-persistenced.service'
  echo "$output" | grep -q '^  TAGS=.*:systemd:'
}

@test "another driver, or the nvidia driver going away, asks for nothing" {
  run udev_test add /sys/bus/pci/drivers/nouveau; echo "$output"
  [ "$status" -eq 0 ]; echo "$output" | grep -qx '  SUBSYSTEM=drivers'
  ! echo "$output" | grep -q 'SYSTEMD_WANTS' || false
  run udev_test remove /sys/bus/pci/drivers/nvidia; echo "$output"
  [ "$status" -eq 0 ]; echo "$output" | grep -qx '  ACTION=remove'
  ! echo "$output" | grep -q 'SYSTEMD_WANTS' || false
}

@test "an Nvidia card found with no driver (a refused module) asks for nothing: 620's own card rule is off" {
  run udev_test add /sys/devices/pci0000:00/0000:01:00.0; echo "$output"
  [ "$status" -eq 0 ]; echo "$output" | grep -qx '  SUBSYSTEM=pci'
  ! echo "$output" | grep -q 'SYSTEMD_WANTS' || false
  # and the simulation sees it when the link is missing: 620's rule then asks for the daemon on the card
  MASK=0 run udev_test add /sys/devices/pci0000:00/0000:01:00.0; echo "$output"
  [ "$status" -eq 0 ]; echo "$output" | grep -qx '  SYSTEMD_WANTS=nvidia-persistenced.service'
}
