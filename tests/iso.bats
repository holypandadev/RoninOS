#!/usr/bin/env bats
# The built ISO. Needs ISO=<path>; xorriso, squashfs-tools, sbsigntool and btrfs-progs; root and --privileged, to mount
# its two layers as live-boot does (live/installed-system.sh makes them).

setup_file() {
  [ -n "${ISO:-}" ] || return 0
  export D="$BATS_FILE_TMPDIR"
  export LIVE="$D/live" BASE="$D/base" LIST="$D/list"
  mkdir -p "$D"/{iso,base,layer,live}
  loop_mount "$ISO" "$D/iso"
  loop_mount "$D/iso/live/base.squashfs" "$BASE"
  loop_mount "$D/iso/live/filesystem.squashfs" "$D/layer"
  mount -t overlay overlay -o "ro,lowerdir=$D/layer:$BASE" "$LIVE"
  (cd "$LIVE" && find . -mindepth 1 -printf 'squashfs-root/%P\n') > "$LIST"
}
teardown_file() {
  [ -n "${D:-}" ] || return 0
  for m in live layer base iso; do umount "$D/$m" || umount -l "$D/$m" || true; done
}
loop_mount() {   # a container's /dev has only the loop devices there were when it started
  local free; free=$(losetup -f)
  [ -b "$free" ] || mknod "$free" b 7 "${free#/dev/loop}"
  mount -o loop,ro "$1" "$2"
}
# live_take <to> <path or pattern>...: those of the live system's files, as a folder that can be changed
live_take() {
  local to=$1; shift
  mkdir -p "$to"
  # shellcheck disable=SC2068 # the patterns are for the live system's folder
  (cd "$LIVE" && for p in $@; do if [ -e "$p" ] || [ -L "$p" ]; then cp -a --parents "$p" "$to/"; fi; done)
}
no_keyring() {   # <system>: no passwords' keyring anywhere in it, /etc/skel and our own files included
  local x; x=$(find "$1" -name '*.keyring' -o -path '*/.local/share/keyrings') && [ -z "$x" ] || { echo "$x"; return 1; }
}
setup() {
  [ -n "${ISO:-}" ] || skip "set ISO to a built RoninOS ISO"
  W=$(mktemp -d)
}
teardown() { rm -rf "${W:-}"; }

# Written to the stick, the ISO can be any size. Some tools unpack it onto a FAT32 one instead (Rufus's
# "ISO mode"), and FAT32 holds no file of 4 GiB or more. The ISO itself is published on SourceForge,
# never as a GitHub release asset (tests/apt-repo.bats checks nothing uploads it there).
@test "every file on the ISO fits on a FAT32 USB stick, and the whole on one of 8 GB" {
  [ "$(find "$D/iso" -type f -size +4294967295c | wc -l)" -eq 0 ]
  [ "$(stat -c %s "$ISO")" -lt 6000000000 ]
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
  cp "$LIST" "$W/list"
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
  cp "$LIST" "$W/list"
  for f in usr/lib/udev/rules.d/60-steam-input.rules usr/bin/mangohud usr/bin/vulkaninfo \
           usr/lib/x86_64-linux-gnu/gstreamer-1.0/libgstlibav.so usr/lib/x86_64-linux-gnu/gstreamer-1.0/libgstx264.so \
           usr/sbin/cupsd usr/sbin/ipp-usb usr/bin/ntfs-3g usr/sbin/mkfs.exfat usr/sbin/mkfs.fat usr/bin/7z \
           usr/bin/unrar-free usr/bin/fwupdmgr usr/share/fonts/truetype/liberation/LiberationSans-Regular.ttf \
           usr/share/fonts/truetype/crosextra/Carlito-Regular.ttf \
           usr/bin/wine usr/bin/winetricks usr/lib/udev/rules.d/71-8bitdo-gdu.rules usr/lib/udev/rules.d/71-sony-gdu.rules \
           etc/ssl/certs/ca-certificates.crt usr/libexec/xdg-desktop-portal usr/libexec/xdg-desktop-portal-gtk \
           usr/bin/grim usr/bin/slurp usr/bin/fcitx5 usr/lib/mozc/mozc_server usr/bin/xdg-open usr/bin/zenity usr/bin/hyprland-dialog usr/bin/roninos-dialog usr/bin/zed; do
    grep -qx "squashfs-root/$f" "$W/list" || { echo "missing $f"; return 1; }
  done
}

# The ISO is built without recommended packages: Dolphin's icons, ssh and iPhones were missing and nobody had chosen it
# (25 Dec). In the daily check a new one only warns: Debian adding a manual must not hold everyone's updates.
takes_recommended() { # <system>: by apt's own reading of all its settings, not by one file
  printf 'Dir::Etc::parts "%s/etc/apt/apt.conf.d";\nDir::Etc::main "%s/etc/apt/apt.conf";\n' "$1" "$1" > "$W/apt.conf"
  APT_CONFIG=$W/apt.conf apt-config dump APT::Install-Recommends > "$W/apt.now"; cat "$W/apt.now"
  grep -qxE 'APT::Install-Recommends "(1|true|yes)";' "$W/apt.now"
  [ -e "$1/etc/apt/apt.conf.d/81roninos-snapshots" ]   # it was that system's settings that were read
}
undecided() { # <dpkg status>
  live/missing-recommends "$1" > "$W/missing"
  [ "$(wc -l < "$W/missing")" -gt 20 ]
  grep -v '^#' live/recommends-left-out.txt | cut -f1 | LC_ALL=C sort > "$W/known"
  cut -f1 "$W/missing" | LC_ALL=C sort -u | LC_ALL=C comm -23 - "$W/known" > "$W/new"
  [ -s "$W/new" ] || return 0
  echo "neither in roninos-desktop's Depends nor in live/recommends-left-out.txt:"; awk -F '\t' 'NR == FNR { n[$1]; next } $1 in n' "$W/new" "$W/missing"
  case "${EVENT:-}" in schedule | workflow_dispatch) ;; *) return 1;; esac   # it goes on by itself with the second
  echo "::warning::recommended packages nobody decided on: $(tr '\n' ' ' < "$W/new")" >&3
}
@test "every recommended package the ISO leaves out was left out on purpose" {
  undecided "$LIVE/var/lib/dpkg/status"
}

# Owner, 25 Dec: apps come whole, as on Debian. The build itself takes none (live/auto/config), and that setting
# stayed in every installed system: KDE came without its settings.
@test "apt takes recommended packages, live and installed" {
  takes_recommended "$LIVE"
  takes_recommended "$BASE"
}

@test "32-bit Windows programs run: dpkg knows i386 and Wine's 32-bit part is installed, at the 64-bit graphics versions" {
  live_take "$W/root" var/lib/dpkg/arch var/lib/dpkg/status
  grep -qx i386 "$W/root/var/lib/dpkg/arch"
  st="$W/root/var/lib/dpkg/status"
  ver() { awk -v p="$1" -v a="$2" '/^Package:/{n=$2} /^Architecture:/{ar=$2} /^Version:/{if(n==p && ar==a) print $2}' "$st"; }
  [ -n "$(ver wine32 i386)" ]
  # multiarch libraries must match: the 32-bit Wayland client is the backports one, like the 64-bit
  [ "$(ver libwayland-client0 i386)" = "$(ver libwayland-client0 amd64)" ]
  # old 32-bit games under Wine draw through 32-bit OpenGL and Vulkan, at the 64-bit Mesa (2026-12-11:
  # --no-install-recommends had left them out), and play sound and video through 32-bit libraries
  for p in libgl1-mesa-dri mesa-vulkan-drivers libgl1 libvulkan1 libasound2-plugins libopenal1 libsdl2-2.0-0 \
           gstreamer1.0-plugins-base gstreamer1.0-plugins-good \
           libegl1 libxcomposite1 libxinerama1 libcups2t64 librsvg2-common libgamemode0 libgamemodeauto0 pipewire-alsa; do
    [ -n "$(ver $p i386)" ] || { echo "no $p:i386"; false; }
  done
  [ "$(ver libgl1-mesa-dri i386)" = "$(ver libgl1-mesa-dri amd64)" ]
  [ "$(ver mesa-vulkan-drivers i386)" = "$(ver mesa-vulkan-drivers amd64)" ]
  # winetricks installs old Windows runtimes (VC++, DirectX 9, .NET) from cabinet files
  [ -n "$(ver cabextract amd64)" ]
  [ -n "$(ver fonts-wine all)" ]
}

@test "the live user may administer the system and printers: sudo and lpadmin are default groups" {
  live_take "$W/root" etc/live/config.conf.d/roninos.conf
  run sh -c ". '$W/root/etc/live/config.conf.d/roninos.conf'; echo \"\$LIVE_USER_DEFAULT_GROUPS\""
  [[ " $output " == *" sudo "* ]]
  [[ " $output " == *" lpadmin "* ]]
  [[ " $output " == *" audio "* ]]
  [[ " $output " == *" video "* ]]
}

@test "Flathub is set up with its signing key, so RoninHub can load the catalogue" {
  # 2026-12-09: the key import failed inside live-build's chroot ("GnuPG: General error"),
  # the remote was left without a key and every catalogue refresh was refused.
  live_take "$W/root" var/lib/flatpak/repo/config var/lib/flatpak/repo/flathub.trustedkeys.gpg usr/share/roninos/flathub.flatpakrepo
  grep -q '^\[remote "flathub"\]' "$W/root/var/lib/flatpak/repo/config"
  [ -s "$W/root/var/lib/flatpak/repo/flathub.trustedkeys.gpg" ]
  sed -n 's/^GPGKey=//p' "$W/root/usr/share/roninos/flathub.flatpakrepo" | base64 -d | cmp - "$W/root/var/lib/flatpak/repo/flathub.trustedkeys.gpg"
}

@test "the live system boots with its caches built: ldconfig and friends do not run at boot" {
  live_take "$W/u" etc/ld.so.cache etc/.updated var/.updated
  [ -s "$W/u/etc/ld.so.cache" ]
  # systemd skips ConditionNeedsUpdate= units when these stamps are present
  grep -q '^TIMESTAMP_NSEC=' "$W/u/etc/.updated"
  grep -q '^TIMESTAMP_NSEC=' "$W/u/var/.updated"
}

@test "Python's bytecode and the icon caches are in the ISO: live-build's reproducible hooks drop them (owner 18 Dec: slow installer and apps)" {
  cp "$LIST" "$W/list"
  # the installer's own modules and what it imports, from the read-only stick: compiled at every start
  grep -qE '^squashfs-root/usr/lib/python3/dist-packages/textual/__pycache__/app\.cpython-[0-9]+\.pyc$' "$W/list"
  grep -qE '^squashfs-root/usr/lib/roninos-installer/tui/roninos_installer_tui/__pycache__/app\.cpython-[0-9]+\.pyc$' "$W/list"
  grep -qE '^squashfs-root/usr/lib/python3\.[0-9]+/__pycache__/os\.cpython-[0-9]+\.pyc$' "$W/list"
  for t in hicolor Adwaita Hatter-kde Hatter-kde-dark Hatter-kde-light; do grep -qx "squashfs-root/usr/share/icons/$t/icon-theme.cache" "$W/list"; done
}

@test "nothing private is in the live system" {
  cp "$LIST" "$W/list"
  ! grep -vE '^squashfs-root/home/ronin(/|$)' "$W/list" | grep -qE '^squashfs-root/home/.|/\.gnupg/' || false   # no home directories but the live user's, no keyrings
  # that one is as a new account's
  has=$(cd "$LIVE/home/ronin" && find . -type f | sort | xargs)
  [ "$has" = "./.bash_logout ./.bashrc ./.face ./.kde/share/config/kdesurc ./.local/share/keyrings/Default_keyring.keyring ./.local/share/keyrings/default ./.profile ./.su-to-rootrc" ] || { echo "$has"; false; }
  cmp "$LIVE/home/ronin/.face" "$LIVE/usr/share/roninos/logos/roninos-face.png"   # RoninOS's logo, nobody's picture
  live_take "$W/root" etc usr/share/roninos
  # an armored key starts a line (file-type databases such as ImageMagick's mime.xml quote the marker)
  ! grep -rqaE -- '^-{5}BEGIN PGP PRIVATE KEY BLOCK-{5}\s*$' "$W/root" || false
}

@test "the boot menu says RoninOS and starts it on its own" {
  xorriso -osirrox on -indev "$ISO" -extract /boot/grub "$BATS_TEST_TMPDIR/grub" >/dev/null 2>&1
  grep -q '^menuentry "Start RoninOS"' "$BATS_TEST_TMPDIR/grub/grub.cfg"
  [ "$(grep -c 'Live system' "$BATS_TEST_TMPDIR/grub/grub.cfg")" -eq 0 ]
  grep -q '^set timeout=2$' "$BATS_TEST_TMPDIR/grub/config.cfg"
  # GRUB's small font: the whole one takes 0.7 s to read (24 Dec)
  [ -s "$BATS_TEST_TMPDIR/grub/euro.pf2" ]
  grep -q 'font=$prefix/euro.pf2$' "$BATS_TEST_TMPDIR/grub/config.cfg"
  ! grep -q 'font=.*unicode' "$BATS_TEST_TMPDIR/grub/config.cfg" || false
  # safe graphics: the installer starts on the text console, graphics driver off, every core (audit 18 Dec)
  safe=$(sed -n '/^menuentry "Start RoninOS (safe graphics)"/,/}/p' "$BATS_TEST_TMPDIR/grub/grub.cfg" | grep -E '^[[:space:]]*linux[[:space:]]')
  grep -qw 'username=ronin' <<<"$safe"
  grep -qw 'nomodeset' <<<"$safe"
  # only the parts of live-config RoninOS uses: it has 20 more, for other desktops, that each start tried (24 Dec)
  parts=$(grep -oE ' components=[^ ]+' "$BATS_TEST_TMPDIR/grub/grub.cfg" | sort -u)
  [ "$parts" = ' components=hostname,user-setup,sudo,locales,tzdata,keyboard-configuration,policykit,ssl-cert,util-linux,login,hooks' ]
  live_take "$W/lc" usr/lib/live/config
  for x in $(tr ',' ' ' <<<"${parts#*=}"); do ls "$W/lc/usr/lib/live/config/"????-"$x" >/dev/null; done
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
  live_take "$W/fs" etc/grub.d/01_roninos_secure_boot usr/share/roninos/grub/secure-boot.cfg
  [ -x "$W/fs/etc/grub.d/01_roninos_secure_boot" ]
  cmp "$W/fs/usr/share/roninos/grub/secure-boot.cfg" "$BATS_TEST_TMPDIR/grub/secure-boot.cfg"
}

@test "the live system has a Hyprland new enough for the Lua configuration (0.57 or later)" {
  xorriso -osirrox on -indev "$ISO" -extract /live/filesystem.packages "$W/packages" >/dev/null 2>&1
  v=$(awk '$1 == "hyprland" {print $2}' "$W/packages")
  [ -n "$v" ]
  dpkg --compare-versions "$v" ge 0.57
}

@test "the live user, its language and time zone are there before the first start: live-config does not make them again (24 Dec: 2.2 s)" {
  for x in user-setup sudo locales tzdata; do [ -e "$LIVE/var/lib/live/config/$x" ]; done
  grep -q '^ronin:x:1000:1000:' "$LIVE/etc/passwd"
  [ "$(stat -c %u:%g "$LIVE/home/ronin")" = 1000:1000 ]
  g=$(awk -F: '$4 ~ /(^|,)ronin(,|$)/ {print $1}' "$LIVE/etc/group" | xargs)
  for x in audio video sudo lpadmin; do [[ " $g " == *" $x "* ]]; done
  grep -qx 'LANG=en_US.UTF-8' "$LIVE/etc/default/locale"
  localedef --list-archive "$LIVE/usr/lib/locale/locale-archive" | grep -qx 'en_US.utf8'
  # each PC's own is still made at its start
  [ ! -e "$LIVE/var/lib/live/config/ssl-cert" ]
  # none of it in the installed system
  ! grep -q ronin: "$BASE/etc/passwd" || false
  ! grep -q ronin: "$BASE/etc/shadow" || false
  [ ! -e "$BASE/home/ronin" ]
  [ ! -e "$BASE/etc/sudoers.d/live" ]
  [ ! -e "$BASE/var/lib/live" ]
}

@test "the live user has an open keyring, so no app asks for a password to make one; the installed system has none (27 Dec)" {
  k=$LIVE/home/ronin/.local/share/keyrings
  [ "$(cat "$k/default")" = Default_keyring ]
  [ "$(head -n 1 "$k/Default_keyring.keyring")" = '[keyring]' ]
  # empty: nothing is kept in it
  [ "$(grep -c '^\[' "$k/Default_keyring.keyring")" -eq 1 ]
  [ "$(stat -c '%a %u:%g' "$k" "$k/default" "$k/Default_keyring.keyring" | xargs)" = "700 1000:1000 600 1000:1000 600 1000:1000" ]
  # an account made from one of these would keep its passwords unlocked
  run no_keyring "$BASE"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  # and this check can fail
  mkdir -p "$BATS_TEST_TMPDIR/b/etc/skel/.local/share/keyrings"
  ! no_keyring "$BATS_TEST_TMPDIR/b" || false
}

@test "the desktop's and the login screen's code is compiled in the image: the first start does not wait for it (24 Dec)" {
  # one that did not compile stops no ISO (it may carry a security update): skipped, and whoever builds one to hand out counts that as a failure
  n=$(find "$BASE/usr/share/roninos/session/shell-cache" "$BASE/var/cache/dms-greeter" -name qmlcache.pack 2>/dev/null | wc -l)
  [ "$n" -eq 2 ] || skip "only $n of the 2 were compiled: the first start is slower"
  # each in the folder named after the path of the one that opens it, or it is never used
  p="$(printf %s /usr/share/quickshell/dms/shell.qml | md5sum | cut -d' ' -f1)"
  [ "$(stat -c %s "$BASE/usr/share/roninos/session/shell-cache/$p/qmlcache.pack")" -gt 5000000 ]
  c=/var/cache/dms-greeter/.cache
  ui=$(cd "$BASE$c/dms-greeter-shell" && ls -d */); ui=${ui%/}
  [ -f "$BASE$c/dms-greeter-shell/$ui/shell.qml" ]
  p="$(printf %s "$c/dms-greeter-shell/$ui/shell.qml" | md5sum | cut -d' ' -f1)"
  [ "$(stat -c %s "$BASE$c/quickshell/by-shell/$p/qmlcache.pack")" -gt 1000000 ]
  # the login screen's account can use and replace it
  [ "$(stat -c %u "$BASE$c/quickshell/by-shell/$p")" = "$(awk -F: '$1 == "greeter" {print $3}' "$BASE/etc/passwd")" ]
  # nothing else of the starts that made it
  [ "$(ls -A "$BASE/var/cache/dms-greeter")" = .cache ]
  [ -z "$(ls -A "$BASE/tmp")" ]
}

@test "the live system says RoninOS in /etc/os-release (live-build writes its own copy)" {
  live_take "$W/root" etc/os-release usr/lib/roninos/os-release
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
  # it looks for the stick every tenth of a second, not every whole one (24 Dec)
  f=$(find "$W/i" -name 9990-main.sh)
  # and for 90 s by the clock, however long a look takes
  grep -qx '[[:space:]]*while \[ "$i" -lt 90 \]' "$f"
  grep -qF 'i=$((${up%%.*} - since))' "$f"
  grep -qx '[[:space:]]*sleep 0.1' "$f"
}

@test "a PC that does not find the stick says so, and what to do: not a bare (initramfs)" {
  # live-boot wrote why under the splash, which wiped it as it left (24 Dec)
  xorriso -osirrox on -indev "$ISO" -extract /boot/grub/grub.cfg "$W/grub.cfg" >/dev/null 2>&1
  initrd=$(sed -n 's/^[[:space:]]*initrd[[:space:]]\+//p' "$W/grub.cfg" | head -n1)
  xorriso -osirrox on -indev "$ISO" -extract "$initrd" "$W/initrd.img" >/dev/null 2>&1
  mkdir "$W/why"; (cd "$W/why" && unmkinitramfs "$W/initrd.img" . >/dev/null 2>&1)
  f=$(find "$W/why" -name 9990-initramfs-tools.sh)
  # the function itself, up to where it hands over to initramfs-tools' own
  sed -n '/^panic()/,/^}/p' "$f" | sed 's#\. /scripts/functions#panic() { echo "$*"; }#; s#/usr/bin/plymouth#"$SPLASH"#g' > "$W/panic.sh"
  printf '#!/bin/sh\necho "splash $1"\n' > "$W/splash"; chmod +x "$W/splash"
  say() { SPLASH="$W/splash" sh -c '. "$1"; tailpid=$2; exec 6>&1 7>&2; panic "$3"' - "$W/panic.sh" 99999999 "$1" 2>/dev/null; }
  none=$(say 'Unable to find a medium containing a live file system'); echo "$none"
  other=$(say 'No supported filesystem images found at /live.'); echo "$other"
  # the splash goes before anything is written
  [ "$(head -n1 <<<"$none")" = 'splash quit' ]
  grep -q 'The PC no longer sees the stick' <<<"$none"
  grep -q 'Ctrl+Alt+Del' <<<"$none"
  # any other fault does not blame the port, and gives its own reason
  ! grep -q 'no longer sees' <<<"$other" || false
  grep -q 'Details: No supported filesystem images found at /live.' <<<"$other"
  ! grep -qi 'debian' <<<"$none$other" || false
  [ "$(sed 's/\x1b\[[0-9;]*[A-Za-z]//g' <<<"$none$other" | awk '{ if (length > n) n = length } END { print n }')" -le 80 ]
}

@test "the passwords' keyring is the one that works in a new user's first session (26 Dec)" {
  xorriso -osirrox on -indev "$ISO" -extract /live/filesystem.packages "$W/klist" >/dev/null 2>&1
  for p in gnome-keyring libpam-gnome-keyring; do
    grep -qE "^$p(:amd64)?[[:space:]].*\+roninos13\+" "$W/klist" || { grep gnome-keyring "$W/klist"; false; }
  done
}

@test "the icons are drawn by the Qt SVG that does not paint a clipPath (26 Dec: black squares)" {
  xorriso -osirrox on -indev "$ISO" -extract /live/filesystem.packages "$W/qlist" >/dev/null 2>&1
  grep -qE "^libqt6svg6(:amd64)?[[:space:]].*\+roninos13\+" "$W/qlist" || { grep qt6svg "$W/qlist"; false; }
}

@test "the screen sharing service is the one that does not crash as the session ends (28 Dec)" {
  xorriso -osirrox on -indev "$ISO" -extract /live/filesystem.packages "$W/slist" >/dev/null 2>&1
  grep -qE "^xdg-desktop-portal-hyprland[[:space:]].*\+roninos13\+" "$W/slist" || { grep portal-hyprland "$W/slist"; false; }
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
  live_take "$W/g" usr/lib/modprobe.d etc/modprobe.d usr/lib/roninos/load-graphics usr/lib/systemd/system/plymouth-start.service.d 'usr/lib/modules/*/modules.softdep'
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
  live_take "$W/k" 'boot/config-*'
  grep -qx 'CONFIG_FB_EFI=y' "$W"/k/boot/config-*
}

@test "Zed is the editor: no Vim in the live system" {
  cp "$LIST" "$W/list"
  ! grep -qE '^squashfs-root/usr/(bin/vim|share/applications/vim.desktop)' "$W/list" || false
}

@test "the Snap Assistant is in the live system and starts with the session" {
  cp "$LIST" "$W/list"
  grep -qx 'squashfs-root/usr/lib/x86_64-linux-gnu/hyprland/plugins/libroninos-snap.so' "$W/list"
  grep -qx 'squashfs-root/usr/share/roninos/snap/shell.qml' "$W/list"
  grep -qx 'squashfs-root/usr/lib/systemd/user/hyprland-session.target.wants/roninos-snap.service' "$W/list"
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
  cp "$LIST" "$W/list"
  grep -qx 'squashfs-root/usr/bin/Xwayland' "$W/list"
}

@test "Broadcom's wl WiFi driver is built for the ISO's kernel and never loads by itself" {
  grep -q '/lib/modules/[^/]*/updates/dkms/wl\.ko' "$LIST"
  live_take "$W/bcm" etc/modprobe.d/broadcom-sta-dkms.conf usr/share/broadcom-sta/broadcom-sta.ids \
    etc/systemd/system/sysinit.target.wants/roninos-broadcom-wifi.service
  [ "$(grep -v '^#' "$W/bcm/etc/modprobe.d/broadcom-sta-dkms.conf")" = "blacklist wl" ]
  [ -s "$W/bcm/usr/share/broadcom-sta/broadcom-sta.ids" ]
  # an absolute link into /usr/lib: outside the image it dangles, so check the link itself
  [ "$(readlink "$W/bcm/etc/systemd/system/sysinit.target.wants/roninos-broadcom-wifi.service")" = /usr/lib/systemd/system/roninos-broadcom-wifi.service ]
  grep -qx 'squashfs-root/usr/lib/systemd/system/roninos-broadcom-wifi.service' "$LIST"
}

@test "logging in unlocks the keyring: greetd's PAM file asks for pam_gnome_keyring, and it is installed" {
  # audit 2026-12-15: gnome-keyring's PAM module only came as a recommends, which the ISO leaves out,
  # so apps asked for the keyring's password after every login
  live_take "$W/pam" etc/pam.d/greetd
  grep -qE '^-?auth[[:space:]]+optional[[:space:]]+pam_gnome_keyring\.so' "$W/pam/etc/pam.d/greetd"
  grep -qE '^-?session[[:space:]]+optional[[:space:]]+pam_gnome_keyring\.so[[:space:]]+auto_start' "$W/pam/etc/pam.d/greetd"
  grep -q '/security/pam_gnome_keyring\.so$' "$LIST"
}

@test "OBS's virtual camera is built for the ISO's kernel" {
  # 2026-12-11: trixie's v4l2loopback 0.15.0 did not build against kernel 7.3 and broke the ISO
  grep -q '/lib/modules/[^/]*/updates/dkms/v4l2loopback\.ko' "$LIST"
}

@test "the ISO carries no key that signs kernel modules: each PC makes its own when installed" {
  # 2026-12-12 audit: DKMS made /var/lib/dkms/mok.key while the ISO was built, so every RoninOS PC
  # shared one private key, published with the ISO; a PC that enrolled it would trust any module signed with it
  ! grep -E '/var/lib/dkms/mok\.(key|pub)$|/var/lib/shim-signed/mok/' "$LIST" || false
}

@test "the installer is on the live system with everything it puts on the disk, offline" {
  cp "$LIST" "$W/list"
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

@test "the installed system is on the stick ready-made: a filesystem, and what each Nvidia driver changes, outside /live (owner 19, 21 and 23 Dec)" {
  xorriso -osirrox on -indev "$ISO" -extract /roninos "$W/r" -extract /b3sum.txt "$W/sums" >/dev/null 2>&1
  # live-boot mounts every squashfs in /live as part of the live system: the installed one first
  [ "$(cd "$D/iso/live"; ls ./*.squashfs | tr '\n' ' ')" = "./base.squashfs ./filesystem.squashfs " ]
  [ "$(stat -f -c %T "$BASE")" = btrfs ]
  grep -q '^squashfs-root/' "$LIST"
  k=$(ls "$LIVE/usr/lib/modules")
  [ "$(wc -w <<<"$k")" -eq 1 ]
  # only the installer puts the drivers in: the live system runs on the basic one, and does not carry
  # their packages, nor a second copy of the initramfs in /live
  ! grep -qE '^squashfs-root/(usr/share/roninos-installer/(nvidia|initramfs)|boot/initrd|usr/bin/nvidia-smi$|usr/src/nvidia-)' "$LIST" || false
  # what roninos-install-check goes by: every file it may read, and the sums are theirs
  [ "$(cut -c67- "$W/sums" | LC_ALL=C sort | xargs)" = "$(cd "$D/iso"; ls ./live/base.squashfs ./roninos/* | LC_ALL=C sort | xargs)" ]
  (cd "$D/iso"; b3sum --check --quiet "$W/sums")
  # the installer's files are the live system's alone
  [ ! -e "$BASE/usr/bin/roninos-installer" ]
  [ ! -e "$BASE/usr/bin/live-boot" ]
  [ -e "$LIVE/usr/bin/roninos-installer" ]
  [ -e "$LIVE/usr/bin/live-boot" ]
  # the subvolumes an install has, @ being the one live-boot gets; only root goes into @snapshots
  dev=$(findmnt -no SOURCE "$BASE" | sed 's/\[.*//')
  mkdir "$W/top"; mount -o ro,subvolid=5 "$dev" "$W/top"
  ls "$W/top" | tr '\n' ' ' > "$W/subvolumes"
  stat -c %a "$W/top/@snapshots" > "$W/mode"
  find "$W/top/@home" "$W/top/@swap" "$W/top/@snapshots" -mindepth 1 > "$W/filled"
  find "$W/top/@log" -type f -size +0 >> "$W/filled"
  ls "$W/top/@flatpak/repo/config" > "$W/flatpak" || true
  no_keyring "$W/top" > "$W/keyrings" || true   # every subvolume: $BASE is only @
  btrfs filesystem df "$W/top" > "$W/df"
  umount "$W/top"
  # its end is the file's, and what says where everything is is there twice, so a bad spot can be mended
  [ "$(btrfs inspect-internal dump-super "$D/iso/live/base.squashfs" | awk '$1 == "total_bytes" || $1 == "num_devices" { print $2 }' | tr '\n' ' ')" = "$(stat -c %s "$D/iso/live/base.squashfs") 1 " ]
  grep -q '^Metadata, DUP:' "$W/df"
  [ "$(cat "$W/subvolumes")" = "@ @flatpak @home @log @snapshots @swap " ]
  [ "$(cat "$W/mode")" = 750 ]
  [ ! -s "$W/filled" ]
  [ ! -s "$W/keyrings" ] || { cat "$W/keyrings"; false; }
  [ -s "$W/flatpak" ]
  for f in open nvidia nvidia-legacy; do
    echo "== $f"
    d="$W/$f"
    if [ "$f" = open ]; then
      d=$BASE
      cp "$BASE/boot/initrd.img-$k" "$W/initrd"
    else
      for x in sfs gone initrd; do grep -q "  \./roninos/$f\.$x$" "$W/sums"; done
      unsquashfs -q -n -d "$d" "$W/r/$f.sfs" >/dev/null
      # as the installer puts it together: the driver's settings in front of the shared one
      cat "$W/r/$f.initrd" "$BASE/boot/initrd.img-$k" > "$W/initrd"
      # what it takes away is in the system it is put on, and nowhere outside it
      while IFS= read -r p; do [ -e "$BASE/$p" ] || [ -L "$BASE/$p" ] || { echo "not there: $p"; false; }; done < "$W/r/$f.gone"
      ! grep -qE '^/|(^|/)\.\.(/|$)|^$' "$W/r/$f.gone" || false
      [ -d "$d/var/log/nvidia-mps" ]
      [ ! -e "$d/home" ]
      [ ! -e "$d/etc/resolv.conf" ]
    fi
    st="$d/var/lib/dpkg/status"
    [ "$(grep -cE '^Package: (live-boot|live-config|roninos-installer|cage|foot)$' "$st")" -eq 0 ]
    # the installer's own packages went with it, and nothing else of the live system did (26 Dec)
    if [ "$f" = open ]; then
      installed() { awk '/^Package: /{p=$2} /^Status: install ok installed$/{print p}' "$1" | sort -u; }
      gone=$(comm -23 <(installed "$LIVE/var/lib/dpkg/status") <(installed "$st") | xargs)
      want=$(printf '%s\n' b3sum cage foot fonts-jetbrains-mono gdisk libfcft4t64 libliftoff0 libraqm0 libutf8proc3 libwlroots-0.18 \
        live-boot live-boot-initramfs-tools live-config live-config-systemd ncurses-term \
        python3-linkify-it python3-markdown-it python3-mdurl python3-pil python3-platformdirs python3-pygments python3-rich \
        python3-textual python3-textual-image python3-typing-extensions python3-uc-micro roninos-installer user-setup wlr-randr | sort | xargs)
      [ "$gone" = "$want" ] || { diff <(tr ' ' '\n' <<< "$want") <(tr ' ' '\n' <<< "$gone"); false; }
    fi
    grep -qx 'Package: grub-efi-amd64' "$st"
    undecided "$st"
    if [ "$f" = open ]; then
      takes_recommended "$d"
    else   # only what the driver changes is here: apt's settings stay the shared system's
      [ ! -e "$d/etc/apt/apt.conf" ]
      [ ! -e "$d/etc/apt/apt.conf.d" ]
      ! grep -qE '^(\./)?etc/apt(/apt\.conf.*)?$' "$W/r/$f.gone" || false
    fi
    lsinitramfs "$W/initrd" > "$W/initrd.list"
    [ "$(grep -cx 'etc/modprobe.d/roninos-nvidia.conf' "$W/initrd.list")" -eq "$([ "$f" = open ] && echo 0 || echo 1)" ]
    ! grep -q 'scripts/live$' "$W/initrd.list" || false
    grep -q 'scripts/local-bottom/roninos-snapshot$' "$W/initrd.list"
    grep -q '/overlay.ko' "$W/initrd.list"
    [ ! -e "$d/etc/initramfs-tools/update-initramfs.conf" ] || grep -qx 'update_initramfs=yes' "$d/etc/initramfs-tools/update-initramfs.conf"
    # nothing of the machine that built it, the same on every PC
    [ ! -s "$d/etc/machine-id" ]
    [ -z "$(find "$d" -name 'mok.*' -o -name 'ssh_host_*' -o -name random-seed)" ]
    [ -z "$(find "$d/var/log" -type f 2>/dev/null)" ]
    case $f in
      open) [ "$(grep -c '^Package: roninos-nvidia' "$st")" -eq 0 ] ;;
      nvidia) v=$(awk '/\/nvidia-driver_/{sub(/\..*/, "", $3); print $3; exit}' packages/roninos-nvidia/mirror.list) other='roninos-nvidia-legacy' ;;
      nvidia-legacy) v=580 other='nvidia-kernel-open-dkms' ;;
    esac
    [ "$f" != open ] || continue
    grep -A9 -x "Package: roninos-$f" "$st" | grep -q "^Version: $v\."
    grep -A9 -x "Package: roninos-$f" "$st" | grep -qx 'Status: install ok installed'
    grep -qx "Package: roninos-$f-modules-$k" "$st"
    ! grep -qx "Package: $other" "$st" || false
    [ "$f" != nvidia ] || grep -A9 -x 'Package: nvidia-kernel-open-dkms' "$st" | grep -q "^Version: $v\..*+roninos"
    [ "$f" != nvidia-legacy ] || grep -qx 'Package: roninos-nvidia-legacy-pin' "$st"
    [ -e "$d/usr/bin/nvidia-smi" ] || [ -L "$d/usr/bin/nvidia-smi" ]
    # built already, for the ISO's kernel: DKMS built none
    for m in nvidia nvidia-modeset nvidia-drm nvidia-uvm; do [ -s "$d/usr/lib/modules/$k/updates/dkms/$m.ko.xz" ]; done
    [ -z "$(find "$d/var/lib/dkms" -mindepth 3 -maxdepth 3 -name "$k*" 2>/dev/null)" ]
  done
}

@test "the drivers outside the kernel come built with it: the image built none itself (owner 21 Dec)" {
  cp "$LIST" "$W/list"
  k=$(grep -oE '^squashfs-root/usr/lib/modules/[^/]+$' "$W/list" | sed 's|.*/||')
  for f in wl v4l2loopback xone-dongle hid-xpadneo; do
    [ "$(grep -cE "^squashfs-root/usr/lib/modules/$k/updates/dkms/${f//-/[-_]}\.ko" "$W/list")" -eq 1 ] || { echo "no $f"; false; }
  done
  ! grep -E "^squashfs-root/var/lib/dkms/[^/]+/[^/]+/$k(/|$)" "$W/list" || false
}

@test "the kernel the ISO comes with goes one day, as any other: apt knows nobody asked for it by name (22 Dec)" {
  live_take "$W/m" var/lib/apt/extended_states var/lib/dpkg/status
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
  live_take "$W/g" usr/lib/x86_64-linux-gnu/gdk-pixbuf-2.0 usr/share/thumbnailers usr/bin/gdk-pixbuf-thumbnailer usr/bin/ffmpegthumbnailer
  ls "$W"/g/usr/lib/x86_64-linux-gnu/gdk-pixbuf-2.0/2.10.0/loaders/*svg.so
  grep -q '"image/svg+xml"' "$W/g/usr/lib/x86_64-linux-gnu/gdk-pixbuf-2.0/2.10.0/loaders.cache"
  [ -x "$W/g/usr/bin/gdk-pixbuf-thumbnailer" ]
  [ -s "$W/g/usr/share/thumbnailers/gdk-pixbuf-thumbnailer.thumbnailer" ]
  # and of videos (owner 23 Dec: Files showed them with no picture)
  [ -x "$W/g/usr/bin/ffmpegthumbnailer" ]
  grep -q '^MimeType=.*video/mp4;' "$W/g/usr/share/thumbnailers/ffmpegthumbnailer.thumbnailer"
}

@test "the USB stick opens the installer first; the desktop comes after it" {
  live_take "$W/fs" etc/greetd/config.toml usr/lib/roninos-installer/roninos-installer-session
  grep -A2 '^\[initial_session\]' "$W/fs/etc/greetd/config.toml" | grep -q 'command = "/usr/lib/roninos-installer/roninos-installer-session"'
  grep -A2 '^\[default_session\]' "$W/fs/etc/greetd/config.toml" | grep -q 'command = "/usr/bin/roninos-session"'
  grep -q 'RONINOS_INSTALLER_FIRST=1' "$W/fs/usr/lib/roninos-installer/roninos-installer-session"
  grep -q 'session=${RONINOS_SESSION:-/usr/bin/roninos-session}' "$W/fs/usr/lib/roninos-installer/roninos-installer-session"
  tail -n1 "$W/fs/usr/lib/roninos-installer/roninos-installer-session" | grep -qx 'exec "$session"'
}

@test "the installed system can go back to before an update: snapper, and the boot menu parts" {
  live_take "$W/fs" usr/bin/snapper etc/grub.d/15_roninos_snapshots etc/grub.d/05_roninos_bootcheck \
    usr/sbin/roninos-restore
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
  live_take "$W/root" etc/apt/sources.list etc/apt/sources.list.d
  s=$(cat "$W/root/etc/apt/sources.list" "$W/root"/etc/apt/sources.list.d/* 2>/dev/null)
  grep -qE '^deb https?://security\.debian\.org/(debian-security/?)? trixie-security main' <<<"$s"
  grep -qE '^deb https?://deb\.debian\.org/debian/? trixie-updates main' <<<"$s"
  grep -qx 'URIs: https://github.com/holypandadev/RoninOS/releases/latest/download/' <<<"$s"
}

@test "nothing of the system can be written by someone other than its owner, but what is meant to be" {
  (cd "$LIVE" && find etc usr opt boot -xdev ! -type l \( -perm -0002 -o -perm -0020 -group 0 \) ! -perm -1000 -printf '%m %u:%g %p\n') > "$W/loose"
  [ ! -s "$W/loose" ] || { head -n 20 "$W/loose"; false; }
}
