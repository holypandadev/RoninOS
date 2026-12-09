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

@test "the live system boots with its caches built: ldconfig and friends do not run at boot" {
  xorriso -osirrox on -indev "$ISO" -extract /live/filesystem.squashfs "$W/fs.squashfs" >/dev/null 2>&1
  unsquashfs -q -d "$W/u" "$W/fs.squashfs" etc/ld.so.cache etc/.updated var/.updated >/dev/null
  [ -s "$W/u/etc/ld.so.cache" ]
  # systemd skips ConditionNeedsUpdate= units when these stamps are present
  grep -q '^TIMESTAMP_NSEC=' "$W/u/etc/.updated"
  grep -q '^TIMESTAMP_NSEC=' "$W/u/var/.updated"
}

@test "nothing private is in the live system" {
  xorriso -osirrox on -indev "$ISO" -extract /live/filesystem.squashfs "$W/fs.squashfs" >/dev/null 2>&1
  unsquashfs -l "$W/fs.squashfs" > "$W/list"
  ! grep -qE '^squashfs-root/home/.|/\.gnupg/' "$W/list" || false   # no home directories, no keyrings
  unsquashfs -q -d "$W/root" "$W/fs.squashfs" etc usr/share/roninde usr/share/roninos >/dev/null 2>&1 || true
  # an armored key starts a line (file-type databases such as ImageMagick's mime.xml quote the marker)
  ! grep -rqaE -- '^-{5}BEGIN PGP PRIVATE KEY BLOCK-{5}\s*$' "$W/root" || false
}

@test "the boot menu says RoninOS and starts it on its own" {
  xorriso -osirrox on -indev "$ISO" -extract /boot/grub "$BATS_TEST_TMPDIR/grub" >/dev/null 2>&1
  grep -q '^menuentry "Start RoninOS"' "$BATS_TEST_TMPDIR/grub/grub.cfg"
  [ "$(grep -c 'Live system' "$BATS_TEST_TMPDIR/grub/grub.cfg")" -eq 0 ]
  grep -q '^set timeout=5$' "$BATS_TEST_TMPDIR/grub/config.cfg"
}

@test "the live system has a Hyprland new enough for RoninDE's configuration (0.57 or later)" {
  xorriso -osirrox on -indev "$ISO" -extract /live/filesystem.packages "$W/packages" >/dev/null 2>&1
  v=$(awk '$1 == "hyprland" {print $2}' "$W/packages")
  [ -n "$v" ]
  dpkg --compare-versions "$v" ge 0.57
}

@test "the live user is created at boot: user-setup, which live-config needs for it, is in the image" {
  xorriso -osirrox on -indev "$ISO" -extract /live/filesystem.packages "$W/packages" >/dev/null 2>&1
  grep -qE '^user-setup[[:space:]]' "$W/packages"
}

@test "the live system says RoninOS in /etc/os-release (live-build writes its own copy)" {
  xorriso -osirrox on -indev "$ISO" -extract /live/filesystem.squashfs "$W/fs.squashfs" >/dev/null 2>&1
  unsquashfs -q -d "$W/root" "$W/fs.squashfs" etc/os-release usr/lib/roninos/os-release >/dev/null
  f="$W/root/etc/os-release"; [ ! -L "$f" ] || f="$W/root/usr/lib/roninos/os-release"
  grep -qx 'ID=roninos' "$f"
  grep -qx 'NAME="RoninOS"' "$f"
  ! grep -qi debian.org "$f" || false
}

@test "the live system boots into the RoninOS splash: the theme is in the initrd and the menu asks for it" {
  xorriso -osirrox on -indev "$ISO" -extract /boot/grub/grub.cfg "$W/grub.cfg" >/dev/null 2>&1
  initrd=$(sed -n 's/^[[:space:]]*initrd[[:space:]]\+//p' "$W/grub.cfg" | head -n1)
  grep -qE '^[[:space:]]*linux[[:space:]].* quiet splash' "$W/grub.cfg"
  xorriso -osirrox on -indev "$ISO" -extract "$initrd" "$W/initrd.img" >/dev/null 2>&1
  lsinitramfs "$W/initrd.img" > "$W/ilist"
  grep -q 'usr/share/plymouth/themes/roninos/roninos.script$' "$W/ilist"
  grep -q 'etc/plymouth/plymouthd.conf$' "$W/ilist"
  mkdir "$W/i"; (cd "$W/i" && unmkinitramfs "$W/initrd.img" . >/dev/null 2>&1)
  grep -rqx 'Theme=roninos' "$W/i" --include=plymouthd.conf
}

@test "the splash draws on the EFI framebuffer: no GPU drivers or GPU firmware in the initrd" {
  xorriso -osirrox on -indev "$ISO" -extract /boot/grub/grub.cfg "$W/grub.cfg" >/dev/null 2>&1
  initrd=$(sed -n 's/^[[:space:]]*initrd[[:space:]]\+//p' "$W/grub.cfg" | head -n1)
  xorriso -osirrox on -indev "$ISO" -extract "$initrd" "$W/initrd.img" >/dev/null 2>&1
  lsinitramfs "$W/initrd.img" > "$W/ilist"
  grep -q 'usr/share/plymouth/themes/roninos/roninos.script$' "$W/ilist"
  # (a line that starts with ! does not fail a bats test, so these compare counts)
  [ "$(grep -cE 'lib/firmware/(amdgpu|radeon|i915|xe|nvidia/[a-z])' "$W/ilist")" -eq 0 ]
  [ "$(grep -cE 'kernel/drivers/gpu/drm/(amd|radeon|nouveau|i915|xe)/' "$W/ilist")" -eq 0 ]
  # plymouth draws on the EFI framebuffer until the real driver loads from the system
  grep -q 'plymouth/renderers/frame-buffer.so$' "$W/ilist"
  xorriso -osirrox on -indev "$ISO" -extract /live/filesystem.squashfs "$W/fs2.squashfs" >/dev/null 2>&1
  unsquashfs -q -d "$W/k" "$W/fs2.squashfs" 'boot/config-*' >/dev/null
  grep -qx 'CONFIG_FB_EFI=y' "$W"/k/boot/config-*
}
