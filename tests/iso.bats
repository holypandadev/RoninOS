#!/usr/bin/env bats
# The built ISO. Needs ISO=<path>; xorriso, squashfs-tools and sbsigntool.

setup() {
  [ -n "${ISO:-}" ] || skip "set ISO to a built RoninOS ISO"
  W=$(mktemp -d)
}
teardown() { rm -rf "${W:-}"; }

# 4 GiB (4.29 GB), not GitHub's 2 GiB per release file: the ISO, with both Nvidia drivers built in it
# (about 4.1 GB; owner 21 Dec), is published on SourceForge,
# never as a GitHub release asset (tests/apt-repo.bats checks nothing uploads it there).
@test "the ISO fits on a FAT32 USB stick, which cannot hold a 4 GiB file" {
  [ "$(stat -c %s "$ISO")" -lt 4250000000 ]
}

@test "the ISO boots on UEFI through Debian's Microsoft-signed shim" {
  run xorriso -indev "$ISO" -report_el_torito plain
  [[ "$output" == *"UEFI"* ]]
  xorriso -osirrox on -indev "$ISO" -extract /EFI/boot/bootx64.efi "$W/bootx64.efi" >/dev/null 2>&1
  run sbverify --list "$W/bootx64.efi"
  [[ "$output" == *"Microsoft"* ]]
}

@test "every kernel on the ISO has its initrd, and the boot menu starts one of them" {
  # run 50914527108: the kernel was set up before initramfs-tools, no initrd was made and nothing noticed
  # until here ("Skip installing missing initrd")
  xorriso -indev "$ISO" -find /live -type f 2>/dev/null | tr -d "'" > "$W/live"
  grep -q '^/live/vmlinuz-.*-roninos$' "$W/live"
  while read -r k; do
    grep -qxF "/live/initrd.img-${k#/live/vmlinuz-}" "$W/live" || { echo "$k has no initrd"; false; }
  done < <(grep '^/live/vmlinuz-' "$W/live")
  xorriso -osirrox on -indev "$ISO" -extract /boot/grub/grub.cfg "$W/grub.cfg" >/dev/null 2>&1
  n=0
  for f in $(sed -nE 's/^[[:space:]]*(linux|initrd)[[:space:]]+(\/live\/[^ ]+).*/\2/p' "$W/grub.cfg"); do
    grep -qxF "$f" "$W/live" || { echo "the menu asks for $f, which is not on the ISO"; false; }
    n=$((n + 1))
  done
  [ "$n" -ge 2 ]
}

@test "the live system holds DMS, the RoninOS session and the RoninOS kernel, and no other" {
  xorriso -osirrox on -indev "$ISO" -extract /live/filesystem.squashfs "$W/fs.squashfs" >/dev/null 2>&1
  unsquashfs -l "$W/fs.squashfs" > "$W/list"
  grep -q '^squashfs-root/usr/share/quickshell/dms/shell.qml$' "$W/list"
  grep -q '^squashfs-root/usr/bin/roninos-session$' "$W/list"
  ! grep -q '^squashfs-root/usr/share/roninde' "$W/list" || false   # RoninDE is gone
  grep -qE '^squashfs-root/boot/vmlinuz-7\.[0-9.]+-roninos$' "$W/list"
  [ "$(grep -c '^squashfs-root/boot/vmlinuz-' "$W/list")" -eq 1 ]
  grep -q '^squashfs-root/usr/bin/firefox$' "$W/list"
  grep -q '^squashfs-root/usr/lib/firefox/distribution/extensions/langpack-es-ES@firefox.mozilla.org.xpi$' "$W/list"
  ! grep -q '^squashfs-root/usr/bin/helium$' "$W/list" || false
}

@test "the live system has the gaming, codec and everyday enablers" {
  xorriso -osirrox on -indev "$ISO" -extract /live/filesystem.squashfs "$W/fs.squashfs" >/dev/null 2>&1
  unsquashfs -l "$W/fs.squashfs" > "$W/list"
  for f in usr/lib/udev/rules.d/60-steam-input.rules usr/bin/mangohud usr/bin/vulkaninfo \
           usr/lib/x86_64-linux-gnu/gstreamer-1.0/libgstlibav.so usr/lib/x86_64-linux-gnu/gstreamer-1.0/libgstx264.so \
           usr/sbin/cupsd usr/sbin/ipp-usb usr/bin/ntfs-3g usr/sbin/mkfs.exfat usr/sbin/mkfs.fat usr/bin/7z \
           usr/bin/unrar-free usr/bin/fwupdmgr usr/share/fonts/truetype/liberation/LiberationSans-Regular.ttf \
           usr/share/fonts/truetype/crosextra/Carlito-Regular.ttf \
           usr/bin/wine usr/bin/winetricks usr/lib/udev/rules.d/71-8bitdo-gdu.rules usr/lib/udev/rules.d/71-sony-gdu.rules \
           etc/ssl/certs/ca-certificates.crt usr/libexec/xdg-desktop-portal usr/libexec/xdg-desktop-portal-gtk \
           usr/bin/xdg-open usr/bin/zenity usr/bin/hyprland-dialog usr/bin/zed; do
    grep -qx "squashfs-root/$f" "$W/list" || { echo "missing $f"; return 1; }
  done
}

@test "32-bit Windows programs run: dpkg knows i386 and Wine's 32-bit part is installed, at the 64-bit graphics versions" {
  xorriso -osirrox on -indev "$ISO" -extract /live/filesystem.squashfs "$W/fs.squashfs" >/dev/null 2>&1
  unsquashfs -q -d "$W/root" "$W/fs.squashfs" var/lib/dpkg/arch var/lib/dpkg/status >/dev/null
  grep -qx i386 "$W/root/var/lib/dpkg/arch"
  st="$W/root/var/lib/dpkg/status"
  ver() { awk -v p="$1" -v a="$2" '/^Package:/{n=$2} /^Architecture:/{ar=$2} /^Version:/{if(n==p && ar==a) print $2}' "$st"; }
  [ -n "$(ver wine32 i386)" ]
  # multiarch libraries must match: the 32-bit Wayland client is the backports one, like the 64-bit
  [ "$(ver libwayland-client0 i386)" = "$(ver libwayland-client0 amd64)" ]
  # old 32-bit games under Wine draw through 32-bit OpenGL and Vulkan, at the 64-bit Mesa (2026-12-11:
  # --no-install-recommends had left them out), and play sound and video through 32-bit libraries
  for p in libgl1-mesa-dri mesa-vulkan-drivers libgl1 libvulkan1 libasound2-plugins libopenal1 libsdl2-2.0-0 \
           gstreamer1.0-plugins-base gstreamer1.0-plugins-good; do
    [ -n "$(ver $p i386)" ] || { echo "no $p:i386"; false; }
  done
  [ "$(ver libgl1-mesa-dri i386)" = "$(ver libgl1-mesa-dri amd64)" ]
  [ "$(ver mesa-vulkan-drivers i386)" = "$(ver mesa-vulkan-drivers amd64)" ]
  # winetricks installs old Windows runtimes (VC++, DirectX 9, .NET) from cabinet files
  [ -n "$(ver cabextract amd64)" ]
  [ -n "$(ver fonts-wine all)" ]
}

@test "the live user may administer the system and printers: sudo and lpadmin are default groups" {
  xorriso -osirrox on -indev "$ISO" -extract /live/filesystem.squashfs "$W/fs.squashfs" >/dev/null 2>&1
  unsquashfs -q -d "$W/root" "$W/fs.squashfs" etc/live/config.conf.d/roninos.conf >/dev/null
  run sh -c ". '$W/root/etc/live/config.conf.d/roninos.conf'; echo \"\$LIVE_USER_DEFAULT_GROUPS\""
  [[ " $output " == *" sudo "* ]]
  [[ " $output " == *" lpadmin "* ]]
  [[ " $output " == *" audio "* ]]
  [[ " $output " == *" video "* ]]
}

@test "Flathub is set up with its signing key, so RoninHub can load the catalogue" {
  # 2026-12-09: the key import failed inside live-build's chroot ("GnuPG: General error"),
  # the remote was left without a key and every catalogue refresh was refused.
  xorriso -osirrox on -indev "$ISO" -extract /live/filesystem.squashfs "$W/fs.squashfs" >/dev/null 2>&1
  unsquashfs -q -d "$W/root" "$W/fs.squashfs" var/lib/flatpak/repo/config var/lib/flatpak/repo/flathub.trustedkeys.gpg usr/share/roninos/flathub.flatpakrepo >/dev/null
  grep -q '^\[remote "flathub"\]' "$W/root/var/lib/flatpak/repo/config"
  [ -s "$W/root/var/lib/flatpak/repo/flathub.trustedkeys.gpg" ]
  sed -n 's/^GPGKey=//p' "$W/root/usr/share/roninos/flathub.flatpakrepo" | base64 -d | cmp - "$W/root/var/lib/flatpak/repo/flathub.trustedkeys.gpg"
}

@test "the live system boots with its caches built: ldconfig and friends do not run at boot" {
  xorriso -osirrox on -indev "$ISO" -extract /live/filesystem.squashfs "$W/fs.squashfs" >/dev/null 2>&1
  unsquashfs -q -d "$W/u" "$W/fs.squashfs" etc/ld.so.cache etc/.updated var/.updated >/dev/null
  [ -s "$W/u/etc/ld.so.cache" ]
  # systemd skips ConditionNeedsUpdate= units when these stamps are present
  grep -q '^TIMESTAMP_NSEC=' "$W/u/etc/.updated"
  grep -q '^TIMESTAMP_NSEC=' "$W/u/var/.updated"
}

@test "Python's bytecode and the icon caches are in the ISO: live-build's reproducible hooks drop them (owner 18 Dec: slow installer and apps)" {
  xorriso -osirrox on -indev "$ISO" -extract /live/filesystem.squashfs "$W/fs.squashfs" >/dev/null 2>&1
  unsquashfs -l "$W/fs.squashfs" > "$W/list"
  # the installer's own modules and what it imports, from the read-only stick: compiled at every start
  grep -qE '^squashfs-root/usr/lib/python3/dist-packages/textual/__pycache__/app\.cpython-[0-9]+\.pyc$' "$W/list"
  grep -qE '^squashfs-root/usr/lib/roninos-installer/tui/roninos_installer_tui/__pycache__/app\.cpython-[0-9]+\.pyc$' "$W/list"
  grep -qE '^squashfs-root/usr/lib/python3\.[0-9]+/__pycache__/os\.cpython-[0-9]+\.pyc$' "$W/list"
  for t in hicolor Adwaita; do grep -qx "squashfs-root/usr/share/icons/$t/icon-theme.cache" "$W/list"; done
}

@test "nothing private is in the live system" {
  xorriso -osirrox on -indev "$ISO" -extract /live/filesystem.squashfs "$W/fs.squashfs" >/dev/null 2>&1
  unsquashfs -l "$W/fs.squashfs" > "$W/list"
  ! grep -qE '^squashfs-root/home/.|/\.gnupg/' "$W/list" || false   # no home directories, no keyrings
  unsquashfs -q -d "$W/root" "$W/fs.squashfs" etc usr/share/roninos >/dev/null 2>&1 || true
  # an armored key starts a line (file-type databases such as ImageMagick's mime.xml quote the marker)
  ! grep -rqaE -- '^-{5}BEGIN PGP PRIVATE KEY BLOCK-{5}\s*$' "$W/root" || false
}

@test "the boot menu says RoninOS and starts it on its own" {
  xorriso -osirrox on -indev "$ISO" -extract /boot/grub "$BATS_TEST_TMPDIR/grub" >/dev/null 2>&1
  grep -q '^menuentry "Start RoninOS"' "$BATS_TEST_TMPDIR/grub/grub.cfg"
  [ "$(grep -c 'Live system' "$BATS_TEST_TMPDIR/grub/grub.cfg")" -eq 0 ]
  grep -q '^set timeout=2$' "$BATS_TEST_TMPDIR/grub/config.cfg"
  # safe graphics: the installer starts on the text console, graphics driver off, every core (audit 18 Dec)
  safe=$(sed -n '/^menuentry "Start RoninOS (safe graphics)"/,/}/p' "$BATS_TEST_TMPDIR/grub/grub.cfg" | grep -E '^[[:space:]]*linux[[:space:]]')
  grep -qw 'username=ronin' <<<"$safe"
  grep -qw 'nomodeset' <<<"$safe"
  grep -qw 'roninos.text' <<<"$safe"
  ! grep -qwE 'nosmp|noapic|quiet|splash' <<<"$safe" || false
  # no beep at every start, and the stick says it is RoninOS (audit 18 Dec)
  ! grep -qE '^[[:space:]]*(insmod play|play )' "$BATS_TEST_TMPDIR/grub/config.cfg" || false
  xorriso -osirrox on -indev "$ISO" -extract /.disk/info "$BATS_TEST_TMPDIR/info" >/dev/null 2>&1
  grep -q '^RoninOS ' "$BATS_TEST_TMPDIR/info"
  # with Secure Boot on, only the notice that says to turn it off (audit 21 Dec), on the stick and,
  # from roninos-branding, on the installed system
  grep -qx 'if \[ "$shim_lock" = y \]; then' "$BATS_TEST_TMPDIR/grub/grub.cfg"
  xorriso -osirrox on -indev "$ISO" -extract /boot/grub/loopback.cfg "$BATS_TEST_TMPDIR/grub/loopback.cfg" >/dev/null 2>&1
  # started from an ISO file (Ventoy, another GRUB): the same menu, with the same notice
  [ "$(grep -vE '^[[:space:]]*(#|$)' "$BATS_TEST_TMPDIR/grub/loopback.cfg")" = 'source /boot/grub/grub.cfg' ]
  grep -q '^menuentry "Secure Boot is on. Turn it off to start RoninOS." {$' "$BATS_TEST_TMPDIR/grub/secure-boot.cfg"
  xorriso -osirrox on -indev "$ISO" -extract /live/filesystem.squashfs "$W/fs.squashfs" >/dev/null 2>&1
  unsquashfs -q -d "$W/fs" "$W/fs.squashfs" etc/grub.d/01_roninos_secure_boot usr/share/roninos/grub/secure-boot.cfg >/dev/null
  [ -x "$W/fs/etc/grub.d/01_roninos_secure_boot" ]
  cmp "$W/fs/usr/share/roninos/grub/secure-boot.cfg" "$BATS_TEST_TMPDIR/grub/secure-boot.cfg"
}

@test "the live system has a Hyprland new enough for the Lua configuration (0.57 or later)" {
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
  # quiet, splash and a quiet kernel (loglevel=3: no driver warnings over the splash), in any order
  line=$(grep -m1 -E '^[[:space:]]*linux[[:space:]]' "$W/grub.cfg")
  for w in quiet splash loglevel=3; do [[ " $line " == *" $w "* ]] || { echo "no $w in: $line"; false; }; done
  xorriso -osirrox on -indev "$ISO" -extract "$initrd" "$W/initrd.img" >/dev/null 2>&1
  lsinitramfs "$W/initrd.img" > "$W/ilist"
  grep -q 'usr/share/plymouth/themes/roninos/roninos.script$' "$W/ilist"
  grep -q 'etc/plymouth/plymouthd.conf$' "$W/ilist"
  mkdir "$W/i"; (cd "$W/i" && unmkinitramfs "$W/initrd.img" . >/dev/null 2>&1)
  grep -rqx 'Theme=roninos' "$W/i" --include=plymouthd.conf
}

@test "the splash is the one that lets the console set a new graphics card's mode, in the initrd and in the system (owner 23 Dec: no signal)" {
  # plymouthd starts in the initrd: Debian's there would take the card first even with ours in the system
  xorriso -osirrox on -indev "$ISO" -extract /boot/grub/grub.cfg "$W/grub.cfg" -extract /live/filesystem.packages "$W/plist" >/dev/null 2>&1
  for p in plymouth libplymouth5; do
    grep -qE "^$p(:amd64)?[[:space:]].*\+roninos13\+" "$W/plist" || { grep plymouth "$W/plist"; false; }
  done
  initrd=$(sed -n 's/^[[:space:]]*initrd[[:space:]]\+//p' "$W/grub.cfg" | head -n1)
  xorriso -osirrox on -indev "$ISO" -extract "$initrd" "$W/initrd.img" >/dev/null 2>&1
  mkdir "$W/pi"; (cd "$W/pi" && unmkinitramfs "$W/initrd.img" . >/dev/null 2>&1)
  lib=$(find "$W/pi" -name 'libply-splash-core.so.5*' -type f | head -n1)
  [ -n "$lib" ]
  grep -aq 'waiting for the console to set its mode' "$lib"
}

@test "nouveau loads with the splash closed, and nothing cancels that rule (owner 23 Dec: no signal)" {
  xorriso -osirrox on -indev "$ISO" -extract /live/filesystem.squashfs "$W/fs3.squashfs" >/dev/null 2>&1
  unsquashfs -q -d "$W/g" "$W/fs3.squashfs" usr/lib/modprobe.d etc/modprobe.d usr/lib/roninos/load-graphics usr/lib/systemd/system/plymouth-start.service.d 'usr/lib/modules/*/modules.softdep' >/dev/null
  grep -qx 'install nouveau /usr/lib/roninos/load-graphics nouveau $CMDLINE_OPTS' "$W/g/usr/lib/modprobe.d/roninos-graphics.conf"
  [ -x "$W/g/usr/lib/roninos/load-graphics" ]
  grep -q '^ConditionPathExists=!/run/roninos/graphics-loading$' "$W/g/usr/lib/systemd/system/plymouth-start.service.d/roninos.conf"
  # a softdep of nouveau's would take precedence over its install line (modprobe.d(5))
  [ "$(cat "$W"/g/usr/lib/modprobe.d/* "$W"/g/etc/modprobe.d/* "$W"/g/usr/lib/modules/*/modules.softdep 2>/dev/null | grep -cE '^softdep nouveau ')" -eq 0 ]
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

@test "Zed is the editor: no Vim in the live system" {
  xorriso -osirrox on -indev "$ISO" -extract /live/filesystem.squashfs "$W/fs.squashfs" >/dev/null 2>&1
  unsquashfs -l "$W/fs.squashfs" > "$W/list"
  ! grep -qE '^squashfs-root/usr/(bin/vim|share/applications/vim.desktop)' "$W/list" || false
}

@test "the Snap Assistant is in the live system and starts with the session" {
  xorriso -osirrox on -indev "$ISO" -extract /live/filesystem.squashfs "$W/fs.squashfs" >/dev/null 2>&1
  unsquashfs -l "$W/fs.squashfs" > "$W/list"
  grep -qx 'squashfs-root/usr/lib/x86_64-linux-gnu/hyprland/plugins/libroninos-snap.so' "$W/list"
  grep -qx 'squashfs-root/usr/share/roninos/snap/shell.qml' "$W/list"
  grep -qx 'squashfs-root/usr/lib/systemd/user/graphical-session.target.wants/roninos-snap.service' "$W/list"
  grep -qx 'squashfs-root/usr/share/roninos/session/home/.config/hypr/roninos/snap.lua' "$W/list"
}

@test "the boot menu fills wide screens on black: no 4:3 video mode, the logo keeps its shape" {
  xorriso -osirrox on -indev "$ISO" -extract /boot/grub "$BATS_TEST_TMPDIR/grub" >/dev/null 2>&1
  ! grep -q 'gfxmode=800x600' "$BATS_TEST_TMPDIR/grub/config.cfg" || false
  # owner 2026-12-11: still square and grey with gfxmode=auto (the firmware's own mode was 4:3)
  grep -q 'set gfxmode=2560x1440,1920x1200,1920x1080,.*,auto$' "$BATS_TEST_TMPDIR/grub/config.cfg"
  t="$BATS_TEST_TMPDIR/grub/live-theme/theme.txt"
  grep -qx 'desktop-color: "#000000"' "$t"
  grep -qx 'desktop-image-scale-method: "padding"' "$t"
}

@test "X11 apps run: Xwayland is in the live system (Steam needs DISPLAY)" {
  xorriso -osirrox on -indev "$ISO" -extract /live/filesystem.squashfs "$W/fs.squashfs" >/dev/null 2>&1
  unsquashfs -l "$W/fs.squashfs" > "$W/list"
  grep -qx 'squashfs-root/usr/bin/Xwayland' "$W/list"
}

@test "Broadcom's wl WiFi driver is built for the ISO's kernel and never loads by itself" {
  xorriso -osirrox on -indev "$ISO" -extract /live/filesystem.squashfs "$W/fs.squashfs" >/dev/null 2>&1
  unsquashfs -q -l "$W/fs.squashfs" | grep -q '/lib/modules/[^/]*/updates/dkms/wl\.ko'
  unsquashfs -q -d "$W/bcm" "$W/fs.squashfs" etc/modprobe.d/broadcom-sta-dkms.conf usr/share/broadcom-sta/broadcom-sta.ids \
    etc/systemd/system/sysinit.target.wants/roninos-broadcom-wifi.service >/dev/null
  [ "$(grep -v '^#' "$W/bcm/etc/modprobe.d/broadcom-sta-dkms.conf")" = "blacklist wl" ]
  [ -s "$W/bcm/usr/share/broadcom-sta/broadcom-sta.ids" ]
  # an absolute link into /usr/lib: outside the image it dangles, so check the link itself
  [ "$(readlink "$W/bcm/etc/systemd/system/sysinit.target.wants/roninos-broadcom-wifi.service")" = /usr/lib/systemd/system/roninos-broadcom-wifi.service ]
  unsquashfs -q -l "$W/fs.squashfs" | grep -qx 'squashfs-root/usr/lib/systemd/system/roninos-broadcom-wifi.service'
}

@test "logging in unlocks the keyring: greetd's PAM file asks for pam_gnome_keyring, and it is installed" {
  # audit 2026-12-15: gnome-keyring's PAM module only came as a recommends, which the ISO leaves out,
  # so apps asked for the keyring's password after every login
  xorriso -osirrox on -indev "$ISO" -extract /live/filesystem.squashfs "$W/fs.squashfs" >/dev/null 2>&1
  unsquashfs -q -d "$W/pam" "$W/fs.squashfs" etc/pam.d/greetd >/dev/null
  grep -qE '^-?auth[[:space:]]+optional[[:space:]]+pam_gnome_keyring\.so' "$W/pam/etc/pam.d/greetd"
  grep -qE '^-?session[[:space:]]+optional[[:space:]]+pam_gnome_keyring\.so[[:space:]]+auto_start' "$W/pam/etc/pam.d/greetd"
  unsquashfs -q -l "$W/fs.squashfs" | grep -q '/security/pam_gnome_keyring\.so$'
}

@test "OBS's virtual camera is built for the ISO's kernel" {
  # 2026-12-11: trixie's v4l2loopback 0.15.0 did not build against kernel 7.3 and broke the ISO
  xorriso -osirrox on -indev "$ISO" -extract /live/filesystem.squashfs "$W/fs.squashfs" >/dev/null 2>&1
  unsquashfs -q -l "$W/fs.squashfs" | grep -q '/lib/modules/[^/]*/updates/dkms/v4l2loopback\.ko'
}

@test "the ISO carries no key that signs kernel modules: each PC makes its own when installed" {
  # 2026-12-12 audit: DKMS made /var/lib/dkms/mok.key while the ISO was built, so every RoninOS PC
  # shared one private key, published with the ISO; a PC that enrolled it would trust any module signed with it
  xorriso -osirrox on -indev "$ISO" -extract /live/filesystem.squashfs "$W/fs.squashfs" >/dev/null 2>&1
  ! unsquashfs -q -l "$W/fs.squashfs" | grep -E '/var/lib/dkms/mok\.(key|pub)$|/var/lib/shim-signed/mok/' || false
}

@test "the installer is on the live system with everything it puts on the disk, offline" {
  xorriso -osirrox on -indev "$ISO" -extract /live/filesystem.squashfs "$W/fs.squashfs" >/dev/null 2>&1
  unsquashfs -l "$W/fs.squashfs" > "$W/list"
  for f in usr/bin/roninos-installer usr/lib/roninos-installer/roninos-install usr/lib/roninos-installer/roninos-install-probe \
           usr/lib/roninos-installer/roninos-install-common usr/lib/roninos-installer/roninos-install-check usr/lib/systemd/system/roninos-install-check.service usr/bin/os-prober \
           usr/share/applications/roninos-installer.desktop usr/bin/dms-greeter usr/sbin/sgdisk usr/bin/mdir \
           usr/sbin/mkfs.btrfs usr/bin/unsquashfs usr/sbin/ntfsresize usr/lib/shim/shimx64.efi.signed \
           usr/lib/grub/x86_64-efi-signed/grubx64.efi.signed \
           usr/lib/roninos-installer/roninos-installer-session usr/lib/roninos-installer/tui/roninos_installer_tui/app.py \
           usr/share/roninos-installer/foot.ini usr/share/roninos-installer/roninos-logo.png usr/bin/foot usr/bin/cage \
           usr/lib/python3/dist-packages/textual_image/widget/sixel.py; do
    grep -q "^squashfs-root/$f\$" "$W/list" || { echo "missing $f"; return 1; }
  done
  grep -q '^squashfs-root/usr/share/roninos-installer/debs/grub-efi-amd64_.*\.deb$' "$W/list"
  # GRUB's EFI package is kept for the new system, not installed in the live one
  ! grep -q '^squashfs-root/usr/share/doc/grub-efi-amd64/' "$W/list" || false
}

@test "the installed system is on the stick ready-made, with each Nvidia driver and without, outside /live (owner 19, 21 and 23 Dec)" {
  xorriso -osirrox on -indev "$ISO" -extract /live/filesystem.squashfs "$W/fs.squashfs" -extract /roninos "$W/r" -extract /sha256sum.txt "$W/sums" >/dev/null 2>&1
  # live-boot mounts every squashfs in /live as part of the live system
  [ "$(xorriso -indev "$ISO" -find /live -name '*.squashfs' 2>/dev/null | wc -l)" -eq 1 ]
  unsquashfs -l "$W/fs.squashfs" | sed 's|^squashfs-root/||' > "$W/list"
  k=$(grep -oE '^usr/lib/modules/[^/]+$' "$W/list" | sed 's|.*/||')
  [ "$(wc -w <<<"$k")" -eq 1 ]
  # only the installer puts the drivers in: the live system runs on the basic one, and does not carry
  # their packages, nor a second copy of the initramfs in /live
  ! grep -qE '^usr/share/roninos-installer/(nvidia|initramfs)|^boot/initrd|^usr/bin/nvidia-smi$|^usr/src/nvidia-' "$W/list" || false
  for f in open nvidia nvidia-legacy; do
    echo "== $f"
    # what roninos-install-check goes by
    grep -q "  \./roninos/$f\.sfs$" "$W/sums"
    grep -q "  \./roninos/$f\.exclude$" "$W/sums"
    grep -q "  \./roninos/$f\.initrd$" "$W/sums"
    grep -q "  \./roninos/initrd\.img-$k$" "$W/sums"
    d="$W/$f"; unsquashfs -q -n -d "$d" "$W/r/$f.sfs" >/dev/null
    st="$d/var/lib/dpkg/status"
    [ "$(grep -cE '^Package: (live-boot|live-config|roninos-installer|cage|foot)$' "$st")" -eq 0 ]
    grep -qx 'Package: grub-efi-amd64' "$st"
    grep -qx usr/bin/roninos-installer "$W/r/$f.exclude"
    grep -qx usr/bin/live-boot "$W/r/$f.exclude"
    # as the installer puts it together: the driver's settings in front of the shared one
    cat "$W/r/$f.initrd" "$W/r/initrd.img-$k" > "$W/initrd"
    lsinitramfs "$W/initrd" > "$W/initrd.list"
    [ "$(grep -cx 'etc/modprobe.d/roninos-nvidia.conf' "$W/initrd.list")" -eq "$([ "$f" = open ] && echo 0 || echo 1)" ]
    ! grep -q 'scripts/live$' "$W/initrd.list" || false
    grep -q 'scripts/local-bottom/roninos-snapshot$' "$W/initrd.list"
    grep -q '/overlay.ko' "$W/initrd.list"
    grep -qx 'update_initramfs=yes' "$d/etc/initramfs-tools/update-initramfs.conf"
    # nothing of the machine that built it, the same on every PC
    [ ! -s "$d/etc/machine-id" ]
    [ -z "$(find "$d" -name 'mok.*' -o -name 'ssh_host_*' -o -name random-seed)" ]
    [ ! -e "$d/etc/resolv.conf" ]
    [ -z "$(find "$d/var/log" -type f 2>/dev/null)" ]
    [ "$f" = open ] || [ -d "$d/var/log/nvidia-mps" ]
    [ ! -e "$d/home" ]
    # nothing in it is also unpacked from the live system
    unsquashfs -l "$W/r/$f.sfs" | sed 's|^squashfs-root/||' | sort > "$W/new"
    unsquashfs -l -no-wildcards -exclude-file "$W/r/$f.exclude" "$W/fs.squashfs" | sed 's|^squashfs-root/||' | sort > "$W/kept"
    comm -12 "$W/new" "$W/kept" | while read -r x; do [ -d "$d/$x" ] || echo "$x"; done > "$W/twice"
    [ ! -s "$W/twice" ] || { cat "$W/twice"; false; }
    case $f in
      open) [ "$(grep -c '^Package: roninos-nvidia' "$st")" -eq 0 ] ;;
      nvidia) v=620 other='roninos-nvidia-legacy' ;;
      nvidia-legacy) v=580 other='nvidia-kernel-open-dkms' ;;
    esac
    [ "$f" != open ] || continue
    grep -A9 -x "Package: roninos-$f" "$st" | grep -q "^Version: $v\."
    grep -A9 -x "Package: roninos-$f" "$st" | grep -qx 'Status: install ok installed'
    grep -qx "Package: roninos-$f-modules-$k" "$st"
    ! grep -qx "Package: $other" "$st" || false
    [ "$f" != nvidia ] || grep -A9 -x 'Package: nvidia-kernel-open-dkms' "$st" | grep -q '^Version: 620.*+roninos'
    [ "$f" != nvidia-legacy ] || grep -qx 'Package: roninos-nvidia-legacy-pin' "$st"
    [ -e "$d/usr/bin/nvidia-smi" ] || [ -L "$d/usr/bin/nvidia-smi" ]
    # built already, for the ISO's kernel: DKMS built none
    for m in nvidia nvidia-modeset nvidia-drm nvidia-uvm; do [ -s "$d/usr/lib/modules/$k/updates/dkms/$m.ko.xz" ]; done
    [ -z "$(find "$d/var/lib/dkms" -mindepth 3 -maxdepth 3 -name "$k*" 2>/dev/null)" ]
  done
}

@test "the drivers outside the kernel come built with it: the image built none itself (owner 21 Dec)" {
  xorriso -osirrox on -indev "$ISO" -extract /live/filesystem.squashfs "$W/fs.squashfs" >/dev/null 2>&1
  unsquashfs -l "$W/fs.squashfs" > "$W/list"
  k=$(grep -oE '^squashfs-root/usr/lib/modules/[^/]+$' "$W/list" | sed 's|.*/||')
  for f in wl v4l2loopback xone-dongle hid-xpadneo; do
    [ "$(grep -cE "^squashfs-root/usr/lib/modules/$k/updates/dkms/${f//-/[-_]}\.ko" "$W/list")" -eq 1 ] || { echo "no $f"; false; }
  done
  ! grep -E "^squashfs-root/var/lib/dkms/[^/]+/[^/]+/$k(/|$)" "$W/list" || false
}

@test "the kernel the ISO comes with goes one day, as any other: apt knows nobody asked for it by name (22 Dec)" {
  xorriso -osirrox on -indev "$ISO" -extract /live/filesystem.squashfs "$W/fs.squashfs" >/dev/null 2>&1
  unsquashfs -q -d "$W/m" "$W/fs.squashfs" var/lib/apt/extended_states var/lib/dpkg/status >/dev/null
  auto() { awk -v p="$1" '$0 == "Package: " p {s=1} s && $0 == "Auto-Installed: 1" {f=1} !NF {s=0} END {exit !f}' "$W/m/var/lib/apt/extended_states"; }
  k=$(grep -oE '^Package: linux-image-[0-9][^ ]*-roninos$' "$W/m/var/lib/dpkg/status" | cut -d' ' -f2)
  [ "$(wc -w <<<"$k")" = 1 ]
  auto "$k"
  auto "linux-headers-${k#linux-image-}"
  ! auto linux-image-roninos || false
  ! auto linux-headers-roninos || false
  # nothing to develop or debug RoninOS's own programs with
  ! grep -E '^Package: (hyprland-dev|.*-dbgsym)$' "$W/m/var/lib/dpkg/status" || false
}

@test "GTK windows draw their SVG icons, and Files makes previews of pictures (they came only by chance until 22 Dec)" {
  xorriso -osirrox on -indev "$ISO" -extract /live/filesystem.squashfs "$W/fs.squashfs" >/dev/null 2>&1
  unsquashfs -q -d "$W/g" "$W/fs.squashfs" usr/lib/x86_64-linux-gnu/gdk-pixbuf-2.0 usr/share/thumbnailers usr/bin/gdk-pixbuf-thumbnailer usr/bin/ffmpegthumbnailer >/dev/null
  ls "$W"/g/usr/lib/x86_64-linux-gnu/gdk-pixbuf-2.0/2.10.0/loaders/*svg.so
  grep -q '"image/svg+xml"' "$W/g/usr/lib/x86_64-linux-gnu/gdk-pixbuf-2.0/2.10.0/loaders.cache"
  [ -x "$W/g/usr/bin/gdk-pixbuf-thumbnailer" ]
  [ -s "$W/g/usr/share/thumbnailers/gdk-pixbuf-thumbnailer.thumbnailer" ]
  # and of videos (owner 23 Dec: Files showed them with no picture)
  [ -x "$W/g/usr/bin/ffmpegthumbnailer" ]
  grep -q '^MimeType=.*video/mp4;' "$W/g/usr/share/thumbnailers/ffmpegthumbnailer.thumbnailer"
}

@test "the USB stick opens the installer first; the desktop comes after it" {
  xorriso -osirrox on -indev "$ISO" -extract /live/filesystem.squashfs "$W/fs.squashfs" >/dev/null 2>&1
  unsquashfs -q -d "$W/fs" "$W/fs.squashfs" etc/greetd/config.toml usr/lib/roninos-installer/roninos-installer-session >/dev/null
  grep -A2 '^\[initial_session\]' "$W/fs/etc/greetd/config.toml" | grep -q 'command = "/usr/lib/roninos-installer/roninos-installer-session"'
  grep -A2 '^\[default_session\]' "$W/fs/etc/greetd/config.toml" | grep -q 'command = "/usr/bin/roninos-session"'
  grep -q 'RONINOS_INSTALLER_FIRST=1' "$W/fs/usr/lib/roninos-installer/roninos-installer-session"
  grep -q 'session=${RONINOS_SESSION:-/usr/bin/roninos-session}' "$W/fs/usr/lib/roninos-installer/roninos-installer-session"
  tail -n1 "$W/fs/usr/lib/roninos-installer/roninos-installer-session" | grep -qx 'exec "$session"'
}

@test "the installed system can go back to before an update: snapper, and the boot menu parts" {
  xorriso -osirrox on -indev "$ISO" -extract /live/filesystem.squashfs "$W/fs.squashfs" >/dev/null 2>&1
  unsquashfs -q -d "$W/fs" "$W/fs.squashfs" usr/bin/snapper etc/grub.d/15_roninos_snapshots etc/grub.d/05_roninos_bootcheck \
    usr/sbin/roninos-restore >/dev/null
  for f in usr/bin/snapper etc/grub.d/15_roninos_snapshots etc/grub.d/05_roninos_bootcheck usr/sbin/roninos-restore; do
    [ -x "$W/fs/$f" ] || { echo "missing $f"; false; }
  done
  # its initramfs: the ready-made systems' test above
}

@test "the live system can join a WiFi network, set its clock, play sound on Intel laptops and type on the chosen keyboard in a console" {
  # 17 Dec: built without Recommends, the ISO had network-manager but not its WiFi supplicant, no
  # time sync, no ALSA UCM profiles (SOF laptops: no speakers or microphone) and no console keymaps
  xorriso -osirrox on -indev "$ISO" -extract /live/filesystem.packages "$W/packages" >/dev/null 2>&1
  for p in network-manager wpasupplicant wireless-regdb systemd-timesyncd alsa-ucm-conf alsa-topology-conf console-setup kbd avahi-daemon dnsmasq-base; do
    grep -qE "^$p(:[a-z0-9]+)?[[:space:]]" "$W/packages" || { echo "missing $p"; false; }
  done
}

@test "the system gets Debian's security fixes: trixie-security, trixie-updates and RoninOS's repository are in its sources (audit 18 Dec)" {
  # automatic updates take only Debian's security fixes (tests/meta.bats): without the source they
  # would run and find nothing, with every other test green
  xorriso -osirrox on -indev "$ISO" -extract /live/filesystem.squashfs "$W/fs.squashfs" >/dev/null 2>&1
  unsquashfs -q -d "$W/root" "$W/fs.squashfs" etc/apt/sources.list etc/apt/sources.list.d >/dev/null
  s=$(cat "$W/root/etc/apt/sources.list" "$W/root"/etc/apt/sources.list.d/* 2>/dev/null)
  grep -qE '^deb https?://security\.debian\.org/(debian-security/?)? trixie-security main' <<<"$s"
  grep -qE '^deb https?://deb\.debian\.org/debian/? trixie-updates main' <<<"$s"
  grep -qx 'URIs: https://github.com/holypandadev/RoninOS/releases/latest/download/' <<<"$s"
}
