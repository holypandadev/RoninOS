#!/usr/bin/env bats
# The built ISO. Needs ISO=<path>; xorriso, squashfs-tools and sbsigntool.

setup() {
  [ -n "${ISO:-}" ] || skip "set ISO to a built RoninOS ISO"
  W=$(mktemp -d)
}
teardown() { rm -rf "${W:-}"; }

@test "the ISO is smaller than 2 GB" {
  [ "$(stat -c %s "$ISO")" -lt 2000000000 ]
}

@test "the ISO boots on UEFI through Debian's Microsoft-signed shim" {
  run xorriso -indev "$ISO" -report_el_torito plain
  [[ "$output" == *"UEFI"* ]]
  xorriso -osirrox on -indev "$ISO" -extract /EFI/boot/bootx64.efi "$W/bootx64.efi" >/dev/null 2>&1
  run sbverify --list "$W/bootx64.efi"
  [[ "$output" == *"Microsoft"* ]]
}

@test "the live system holds RoninDE and the backports kernel" {
  xorriso -osirrox on -indev "$ISO" -extract /live/filesystem.squashfs "$W/fs.squashfs" >/dev/null 2>&1
  unsquashfs -l "$W/fs.squashfs" > "$W/list"
  grep -q '^squashfs-root/usr/share/roninde/home/.config/quickshell/ii/shell.qml$' "$W/list"
  grep -q '^squashfs-root/boot/vmlinuz-7\.3' "$W/list"
  grep -q '^squashfs-root/usr/bin/helium$' "$W/list"
}

@test "nothing private is in the live system" {
  xorriso -osirrox on -indev "$ISO" -extract /live/filesystem.squashfs "$W/fs.squashfs" >/dev/null 2>&1
  unsquashfs -l "$W/fs.squashfs" > "$W/list"
  ! grep -qE '^squashfs-root/home/.|/\.gnupg/' "$W/list"   # no home directories, no keyrings
  unsquashfs -q -d "$W/root" "$W/fs.squashfs" etc usr/share/roninde usr/share/roninos >/dev/null 2>&1 || true
  # an armored key starts a line (file-type databases such as ImageMagick's mime.xml quote the marker)
  ! grep -rqaE -- '^-{5}BEGIN PGP PRIVATE KEY BLOCK-{5}\s*$' "$W/root"
}

@test "the boot menu says RoninOS and starts it on its own" {
  xorriso -osirrox on -indev "$ISO" -extract /boot/grub "$BATS_TEST_TMPDIR/grub" >/dev/null 2>&1
  grep -q '^menuentry "Start RoninOS"' "$BATS_TEST_TMPDIR/grub/grub.cfg"
  ! grep -q 'Live system' "$BATS_TEST_TMPDIR/grub/grub.cfg"
  grep -q '^set timeout=5$' "$BATS_TEST_TMPDIR/grub/config.cfg"
}

@test "the live system has a Hyprland new enough for RoninDE's configuration (0.57 or later)" {
  xorriso -osirrox on -indev "$ISO" -extract /live/filesystem.packages "$W/packages" >/dev/null 2>&1
  v=$(awk '$1 == "hyprland" {print $2}' "$W/packages")
  [ -n "$v" ]
  dpkg --compare-versions "$v" ge 0.57
}

@test "the live system says RoninOS in /etc/os-release (live-build writes its own copy)" {
  xorriso -osirrox on -indev "$ISO" -extract /live/filesystem.squashfs "$W/fs.squashfs" >/dev/null 2>&1
  unsquashfs -q -d "$W/root" "$W/fs.squashfs" etc/os-release usr/lib/roninos/os-release >/dev/null
  f="$W/root/etc/os-release"; [ ! -L "$f" ] || f="$W/root/usr/lib/roninos/os-release"
  grep -qx 'ID=roninos' "$f"
  grep -qx 'NAME="RoninOS"' "$f"
  ! grep -qi debian.org "$f"
}
