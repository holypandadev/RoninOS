#!/usr/bin/env bats
# roninos-snapshots: a snapshot before every update, earlier versions in the boot menu, the menu
# after a failed start, "Keep this version". Needs DEBS=<dir with built .debs> (installs them).
# The whole path (update, broken start, earlier version, restore) runs in tests/vm/install-test.py.

bats_require_minimum_version 1.5.0
setup_file() { [ -z "${DEBS:-}" ] || { apt-get update -qq; apt-get install -y -qq "$(readlink -f "$DEBS"/roninos-snapshots_*_all.deb)" >/dev/null; }; }
setup() {
  [ -n "${DEBS:-}" ] || skip "set DEBS to a directory of built packages"
  W=$(mktemp -d)
}
teardown() { rm -rf "${W:-/nonexistent}"; }

snapshot() {  # snapshot N TYPE DESCRIPTION UTC-DATE [KERNEL]
  mkdir -p "$W/s/$1/snapshot/boot"
  cat > "$W/s/$1/info.xml" <<XML
<?xml version="1.0"?>
<snapshot>
  <type>$2</type>
  <num>$1</num>
  <date>$4</date>
  <description>$3</description>
  <cleanup>number</cleanup>
</snapshot>
XML
  if [ -n "${5:-}" ]; then touch "$W/s/$1/snapshot/boot/vmlinuz-$5" "$W/s/$1/snapshot/boot/initrd.img-$5"; fi
}
menu() {
  touch "$W/root.conf"
  env RONINOS_SNAPSHOTS_DIR="$W/s" RONINOS_SNAPPER_CONFIG="$W/root.conf" RONINOS_ROOT_DEVICE=/dev/null \
      RONINOS_ROOT_UUID=1111-aaaa GRUB_CMDLINE_LINUX_DEFAULT="quiet splash" pkgdatadir=/usr/share/grub \
      TZ=Europe/Madrid "$@" /etc/grub.d/15_roninos_snapshots 2>/dev/null
}

@test "the package holds the menu scripts, start-up overlay, restore tool and services" {
  for f in /etc/grub.d/05_roninos_bootcheck /etc/grub.d/15_roninos_snapshots /usr/sbin/roninos-restore \
           /usr/share/initramfs-tools/scripts/local-bottom/roninos-snapshot /usr/share/initramfs-tools/hooks/roninos-snapshot \
           /usr/lib/roninos-snapshots/setup /usr/lib/roninos-snapshots/refresh-boot-menu /usr/lib/roninos-snapshots/boot-ok \
           /usr/lib/roninos-snapshots/carry-subvolumes /usr/lib/roninos-snapshots/make-room; do
    [ -x "$f" ] || { echo "missing $f"; false; }
  done
  [ -f /usr/lib/systemd/system/roninos-boot-ok.service ]
  [ -f /usr/lib/systemd/system/roninos-after-restore.service ]
  [ -L /usr/lib/systemd/user/graphical-session.target.wants/roninos-snapshot-notice.service ]
  [ -f /etc/apt/apt.conf.d/80snapper ]                 # snapper's own hook takes the snapshots
  # the order apt really runs them in (audit 2026-12-15: comparing the two names proved nothing):
  # room is made before snapper's snapshot, and the snapshot is labelled after snapper's post one
  pre=$(apt-config dump DPkg::Pre-Invoke | grep -n 'make-room\|snapper create' | cut -d: -f1 | tr '\n' ' ')
  post=$(apt-config dump DPkg::Post-Invoke | grep -n 'snapper create\|label-snapshot' | cut -d: -f1 | tr '\n' ' ')
  read -r room snap <<<"$pre"; [ -n "$snap" ]
  [ "$(apt-config dump DPkg::Pre-Invoke | sed -n "${room}p" | grep -c make-room)" -eq 1 ]
  read -r snap2 label <<<"$post"; [ -n "$label" ]
  [ "$(apt-config dump DPkg::Post-Invoke | sed -n "${label}p" | grep -c label-snapshot)" -eq 1 ]
  systemctl is-enabled roninos-boot-ok.service
  # graphical.target waits for what it pulls in to finish starting: a oneshot that watches the
  # login screen for 10 s put graphical.target 9-10 s late, and systemd-analyze with it (19 Dec)
  [ "$(sed -n "s/^Type=//p" /usr/lib/systemd/system/roninos-boot-ok.service)" = exec ]
  # the values as snapper reads them (a shell-style file), not the text of one line
  ( . /usr/share/roninos-snapshots/snapper-root.conf
    [ "$TIMELINE_CREATE" = no ]
    [ "$NUMBER_LIMIT" = 10 ]
    [ "$NUMBER_LIMIT_IMPORTANT" = 4 ]
    [ -z "$QGROUP" ] )
}

@test "the boot menu lists the last five updates, newest first, each with its own kernel and a readable date" {
  for i in 1 2 3 4 5 6 7; do snapshot $((i * 2)) pre apt "2026-12-0$i 14:40:00" 6.17.0-1-amd64; snapshot $((i * 2 + 1)) post apt "2026-12-0$i 14:41:00" 6.17.0-1-amd64; done
  run menu
  [ "$status" -eq 0 ]; echo "$output"
  grep -q "^submenu 'Earlier versions of RoninOS'" <<<"$output"
  [ "$(grep -c "menuentry 'Before the update of" <<<"$output")" -eq 5 ]
  # newest first; snapper's UTC shown in local time (Madrid is UTC+1 in December)
  grep "menuentry" <<<"$output" | head -n 1 | grep -q "Before the update of 7 Dec 2026, 3:40 PM"
  ! grep -q "of 2 Dec 2026" <<<"$output" || false
  grep -q "linux /@snapshots/14/snapshot/boot/vmlinuz-6.17.0-1-amd64 root=UUID=1111-aaaa ro rootflags=subvol=@snapshots/14/snapshot .*quiet splash roninos.snapshot=14 roninos.when=2026-12-07T14:40Z" <<<"$output"
  grep -q "initrd /@snapshots/14/snapshot/boot/initrd.img-6.17.0-1-amd64" <<<"$output"
  ! grep -q "snapshots/15/" <<<"$output" || false    # "post" snapshots are not listed
}

@test "each earlier version says what came after it: an update, installing software or removing software" {
  snapshot 2 pre apt "2026-12-07 14:40:00" 6.17.0-1-amd64
  snapshot 4 pre apt:update "2026-12-08 14:40:00" 6.17.0-1-amd64
  snapshot 6 pre apt:install "2026-12-09 14:40:00" 6.17.0-1-amd64
  snapshot 8 pre apt:remove "2026-12-10 14:40:00" 6.17.0-1-amd64
  run menu
  echo "$output"
  grep -q "menuentry 'Before the update of 7 Dec 2026, 3:40 PM'" <<<"$output"
  grep -q "menuentry 'Before the update of 8 Dec 2026, 3:40 PM'" <<<"$output"
  grep -q "menuentry 'Before installing software (9 Dec 2026, 3:40 PM)'" <<<"$output"
  grep -q "menuentry 'Before removing software (10 Dec 2026, 3:40 PM)'" <<<"$output"
}

@test "what apt is about to do is told apart, and written on the snapshot taken before it" {
  run=$W/run; mkdir -p "$run"
  feed() { printf 'VERSION 3\nAPT::Architecture=amd64\n\n%b' "$1" | RONINOS_SNAPSHOTS_RUN=$run /usr/lib/roninos-snapshots/what-changes; cat "$run/change"; }
  [ "$(feed 'chrome - - none < 1.0 amd64 same /var/cache/apt/archives/chrome_1.0_amd64.deb\nlibx - - none < 2 amd64 same /x.deb\n')" = install ]
  [ "$(feed 'chrome 1.0 amd64 same < 1.1 amd64 same /x.deb\nnew - - none < 2 amd64 same /y.deb\n')" = update ]
  [ "$(feed 'chrome 1.0 amd64 same > - - none **REMOVE**\n')" = remove ]
  # after apt: the newest "apt" snapshot gets the label (snapper is told; here a stand-in records it)
  snapshot 3 pre apt "2026-12-10 09:00:00"; snapshot 4 post apt "2026-12-10 09:01:00"
  snapshot 5 pre apt "2026-12-11 09:00:00"; snapshot 6 post apt "2026-12-11 09:01:00"
  mkdir -p "$W/bin"; printf '#!/bin/sh\necho "$*" >> %s/snapper.log\n' "$W" > "$W/bin/snapper"; chmod 755 "$W/bin/snapper"
  echo install > "$run/change"
  PATH=$W/bin:$PATH RONINOS_SNAPSHOTS_RUN=$run RONINOS_SNAPSHOTS_DIR=$W/s /usr/lib/roninos-snapshots/label-snapshot
  [ "$(cat "$W/snapper.log")" = "-c root modify -d apt:install 5" ]
  [ ! -e "$run/change" ]
  # an update's pair is marked important: installing or removing five things never pushes the
  # version before the last updates out (snapper keeps NUMBER_LIMIT_IMPORTANT of them apart)
  rm "$W/snapper.log"; rm -r "$W/s"
  snapshot 7 pre apt "2026-12-12 09:00:00"; snapshot 8 post apt "2026-12-12 09:01:00"
  sed -i 's|<num>8</num>|<num>8</num>\n  <pre_num>7</pre_num>|' "$W/s/8/info.xml"
  echo update > "$run/change"
  PATH=$W/bin:$PATH RONINOS_SNAPSHOTS_RUN=$run RONINOS_SNAPSHOTS_DIR=$W/s /usr/lib/roninos-snapshots/label-snapshot
  [ "$(cat "$W/snapper.log")" = "$(printf -- '-c root modify -d apt:update -u important=yes 7\n-c root modify -u important=yes 8')" ]
  grep -q 'Pre-Install-Pkgs { "/usr/lib/roninos-snapshots/what-changes 2>/dev/null || cat >/dev/null"; }' /etc/apt/apt.conf.d/81roninos-snapshots
  # whatever happens to it, it never stops apt
  printf 'garbage' | RONINOS_SNAPSHOTS_RUN=/proc/nope /usr/lib/roninos-snapshots/what-changes
  grep -q 'what-changes::Version "3"' /etc/apt/apt.conf.d/81roninos-snapshots
}

@test "the menu finds the disk the way grub-mkconfig does, also inside the installer's chroot" {
  # owner's VM round 2026-12-12: in the installer's chroot findmnt does not see /.snapshots, and
  # the script stopped update-grub. grub-mkconfig exports the root file system (the same btrfs).
  snapshot 2 pre apt "2026-12-10 09:00:00" 6.17.0-2-amd64
  touch "$W/root.conf"
  run env RONINOS_SNAPSHOTS_DIR="$W/s" RONINOS_SNAPPER_CONFIG="$W/root.conf" GRUB_DEVICE=/dev/null \
      GRUB_DEVICE_UUID=2222-bbbb pkgdatadir=/usr/share/grub /etc/grub.d/15_roninos_snapshots
  [ "$status" -eq 0 ]
  grep -q "root=UUID=2222-bbbb" <<<"$output"
  # nothing known about the disk: no entries, and update-grub goes on
  run env RONINOS_SNAPSHOTS_DIR="$W/s" RONINOS_SNAPPER_CONFIG="$W/root.conf" pkgdatadir=/usr/share/grub \
      /etc/grub.d/15_roninos_snapshots
  [ "$status" -eq 0 ]; [ -z "$output" ]
}

@test "the start check finds the EFI partition inside the installer's chroot too" {
  # findmnt does not see /boot/efi there; grub-probe (what grub-mkconfig uses) does
  mkdir -p /boot/efi/EFI/RoninOS; echo "# GRUB Environment Block" > /boot/efi/EFI/RoninOS/roninos.env
  mkdir -p "$W/bin"; printf '#!/bin/sh\n[ "$*" = "--target=fs_uuid /boot/efi" ] && echo ABCD-1234\n' > "$W/bin/grub-probe"; chmod 755 "$W/bin/grub-probe"
  run env PATH="$W/bin:$PATH" /etc/grub.d/05_roninos_bootcheck
  rm -rf /boot/efi/EFI/RoninOS
  [ "$status" -eq 0 ]
  grep -q -- "--set=roninos_esp ABCD-1234" <<<"$output"
}

@test "the start check finds the EFI partition through its automount: findmnt lists autofs first (audit 18 Dec)" {
  # /boot/efi is an automount now: findmnt prints the autofs line (no UUID) above the vfat one
  mkdir -p /boot/efi/EFI/RoninOS; echo "# GRUB Environment Block" > /boot/efi/EFI/RoninOS/roninos.env
  mkdir -p "$W/bin"; printf '#!/bin/sh\nprintf "\\nABCD-1234\\n"\n' > "$W/bin/findmnt"; chmod 755 "$W/bin/findmnt"
  run env PATH="$W/bin:$PATH" /etc/grub.d/05_roninos_bootcheck
  rm -rf /boot/efi/EFI/RoninOS
  [ "$status" -eq 0 ]
  grep -qx 'if search --no-floppy --fs-uuid --set=roninos_esp ABCD-1234; then' <<<"$output"
}

@test "the boot menu takes the newest kernel of a snapshot and skips snapshots it cannot start" {
  snapshot 3 pre apt "2026-12-10 09:00:00" 6.12.0-1-amd64
  touch "$W/s/3/snapshot/boot/vmlinuz-6.17.0-2-amd64" "$W/s/3/snapshot/boot/initrd.img-6.17.0-2-amd64"
  snapshot 5 pre apt "2026-12-11 09:00:00"                  # no kernel in it
  snapshot 7 pre "boot" "2026-12-11 10:00:00" 6.17.0-2-amd64   # not an update
  run menu
  echo "$output"
  [ "$(grep -c menuentry <<<"$output")" -eq 1 ]
  grep -q "vmlinuz-6.17.0-2-amd64 " <<<"$output"
}

@test "no snapshots, no snapper config or started from an earlier version: no submenu" {
  run menu; [ -z "$output" ]
  snapshot 2 pre apt "2026-12-10 09:00:00" 6.17.0-2-amd64
  run env RONINOS_SNAPPER_CONFIG=/nonexistent RONINOS_SNAPSHOTS_DIR="$W/s" /etc/grub.d/15_roninos_snapshots
  [ -z "$output" ]  # the package was removed (this script stays until purge): the snapshots could not start any more
  run menu; [ -n "$output" ]
  mv /usr/share/initramfs-tools/scripts/local-bottom/roninos-snapshot "$W/overlay"
  run menu
  mv "$W/overlay" /usr/share/initramfs-tools/scripts/local-bottom/roninos-snapshot
  [ -z "$output" ]
}

@test "the start check shows the menu for 15 seconds when the last start did not reach the login screen" {
  # The GRUB code it writes, made for a PC whose EFI partition is 1234-ABCD: valid GRUB script that
  # loads the mark, shows the menu when it says "started", then marks this start.
  [ -f /boot/efi/EFI/RoninOS/roninos.env ] || { mkdir -p /boot/efi/EFI/RoninOS; grub-editenv /boot/efi/EFI/RoninOS/roninos.env create; made=1; }
  mkdir -p "$W/bin"; printf '#!/bin/sh\necho 1234-ABCD\n' > "$W/bin/findmnt"; chmod 755 "$W/bin/findmnt"
  PATH=$W/bin:$PATH /etc/grub.d/05_roninos_bootcheck > "$W/out"
  [ -z "${made:-}" ] || rm -r /boot/efi/EFI/RoninOS
  cat "$W/out"
  grub-script-check "$W/out"
  code=$(tr -s ' \n' ' ' < "$W/out")
  [[ $code == *"search --no-floppy --fs-uuid --set=roninos_esp 1234-ABCD; then load_env -f (\$roninos_esp)/EFI/RoninOS/roninos.env roninos_boot if [ \"\${roninos_boot}\" = \"started\" ]; then set timeout_style=menu set timeout=15 fi set roninos_boot=started save_env -f (\$roninos_esp)/EFI/RoninOS/roninos.env roninos_boot fi"* ]]
  # 05 comes after 00_header, which sets the hidden menu: GRUB uses the last value.
  [ "05_roninos_bootcheck" \> "00_header" ]
}

@test "an earlier version starts on a RAM overlay whose fstab no longer mounts / as @" {
  printf '%s\n' '# RoninOS' \
    'UUID=1111-aaaa /         btrfs subvol=@,compress=zstd:1,noatime     0 0' \
    'UUID=1111-aaaa /home     btrfs subvol=@home,compress=zstd:1,noatime 0 0' \
    'UUID=1111-aaaa /.snapshots btrfs subvol=@snapshots,compress=zstd:1,noatime 0 0' \
    'UUID=22-33  /boot/efi vfat  umask=0077         0 1' > "$W/fstab"
  sed -E "$(sed -n "s/^sed -i -E '\(.*\)' \"\$rootmnt\/etc\/fstab\"$/\1/p" /usr/share/initramfs-tools/scripts/local-bottom/roninos-snapshot)" "$W/fstab" > "$W/out"
  cat "$W/out"
  grep -q '^# roninos-snapshot: UUID=1111-aaaa /  ' "$W/out"
  grep -q '^UUID=1111-aaaa /home ' "$W/out"
  grep -q '^UUID=1111-aaaa /.snapshots ' "$W/out"
  grep -q '^UUID=22-33  /boot/efi ' "$W/out"
  # the initramfs gets the overlay module and sed
  grep -q 'manual_add_modules overlay' /usr/share/initramfs-tools/hooks/roninos-snapshot
  grep -q 'copy_exec /usr/bin/sed' /usr/share/initramfs-tools/hooks/roninos-snapshot
}

@test "Keep this version refuses unless RoninOS was started from that earlier version" {
  echo "BOOT_IMAGE=/@/boot/vmlinuz root=UUID=x ro quiet" > "$W/cmdline"
  run env RONINOS_CMDLINE="$W/cmdline" /usr/sbin/roninos-restore 4 --no-reboot
  [ "$status" -eq 1 ]; [[ "$output" == *"not started from earlier version 4"* ]]
  echo "root=UUID=x ro roninos.snapshot=6 roninos.when=2026-12-07T13:40Z" > "$W/cmdline"
  run env RONINOS_CMDLINE="$W/cmdline" /usr/sbin/roninos-restore 4 --no-reboot
  [ "$status" -eq 1 ]
  run /usr/sbin/roninos-restore abc
  [ "$status" -eq 2 ]
}

@test "Keep this version carries the subvolumes inside the system (machines, containers) over: snapshots hold none" {
  # audit 2026-12-13: they were deleted with the replaced system
  c=packages/roninos-snapshots/files/carry-subvolumes
  t=$W/top; mkdir -p "$t/@previous/var/lib/machines/m1" "$t/@previous/var/lib/docker/btrfs" "$t/@previous/srv/data" \
                    "$t/@/var/lib/machines" "$t/@/srv/data"
  echo mine > "$t/@previous/var/lib/machines/m1/f"; echo kept > "$t/@/srv/data/f"; echo old > "$t/@previous/srv/data/f"
  # snapshots show a subvolume as an empty folder; one the kept system has filled is left where it is
  b=$W/bin; mkdir -p "$b"
  printf '#!/bin/sh\n[ "$1 $2 $3" = "subvolume list -o" ] || exit 1\nprintf "ID 260 gen 9 top level 256 path @previous/var/lib/machines\\nID 261 gen 9 top level 256 path @previous/var/lib/docker\\nID 262 gen 9 top level 256 path @previous/srv/data\\n"\n' > "$b/btrfs"
  chmod +x "$b/btrfs"
  run env PATH="$b:$PATH" "$c" "$t" @previous @
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$(cat "$t/@/var/lib/machines/m1/f")" = mine ]
  [ -d "$t/@/var/lib/docker/btrfs" ]
  # one the kept system has filled: the earlier one goes beside it, never left in @previous, which
  # the next start deletes (audit 2026-12-15)
  [ "$(cat "$t/@/srv/data/f")" = kept ]; [ "$(cat "$t/@/srv/data.earlier/f")" = old ]; [ ! -e "$t/@previous/srv/data" ]
  [[ "$output" == *"/srv/data.earlier"* ]]
  grep -q '/usr/lib/roninos-snapshots/carry-subvolumes "$top" @previous @' packages/roninos-snapshots/files/roninos-restore
  grep -q 'files/carry-subvolumes' packages/roninos-snapshots/debian/rules
}

@test "after Keep this version, the replaced system goes only when nothing of the person's is left in it" {
  d=packages/roninos-snapshots/files/drop-previous
  t=$W/top; mkdir -p "$t/@previous/usr" "$t/@/usr"
  b=$W/bin; mkdir -p "$b"
  cat > "$b/btrfs" <<SH
#!/bin/sh
case "\$*" in
  "subvolume list -o $t/@previous") cat "$W/inside" ;;
  "subvolume delete -R $t/@previous") echo "\$*" >> "$W/deleted" ;;
  *) exit 1 ;;
esac
SH
  chmod 755 "$b/btrfs"
  : > "$W/inside"
  run env PATH="$b:$PATH" "$d" "$t"
  [ "$status" -eq 0 ]; [ "$(cat "$W/deleted")" = "subvolume delete -R $t/@previous" ]
  rm "$W/deleted"
  echo "ID 262 gen 9 top level 256 path @previous/srv/data" > "$W/inside"
  run env PATH="$b:$PATH" "$d" "$t"
  echo "$output"
  [ "$status" -eq 0 ]; [ ! -e "$W/deleted" ]; [[ "$output" == *"/srv/data"* ]]
  grep -q 'drop-previous "$top"' packages/roninos-snapshots/files/after-restore
  ! grep -q 'subvolume delete' packages/roninos-snapshots/files/after-restore || false
}

@test "Keep this version drops the update that was waiting in that earlier version: Restart now would put it back" {
  # audit 2026-12-13: the snapshot is taken during the update, while RoninHub's batch is still staged
  r=packages/roninos-snapshots/files/roninos-restore
  grep -q 'rm -rf "$top/@restored/var/lib/roninhub/staged" "$top/@restored/var/lib/roninhub/staged-size"' $r
  grep -q '"$top/@restored/var/lib/roninhub/staged-lists" "$top/@restored/var/lib/roninhub/staged-options"' $r
  [ "$(grep -n 'var/lib/roninhub/staged' $r | head -n1 | cut -d: -f1)" -lt "$(grep -n 'mv "$top/@restored" "$top/@"' $r | cut -d: -f1)" ]
}

@test "before an update, the oldest earlier versions go while less than a fifth of the disk is free" {
  # audit 2026-12-13: snapper's SPACE_LIMIT and FREE_LIMIT do nothing without btrfs quotas (QGROUP="")
  m=packages/roninos-snapshots/files/make-room
  b=$W/bin; mkdir -p "$b"
  # 100 GB disk; each deletion frees $W/step GB from 15 GB free
  printf '#!/bin/sh\nfree=$((15 + $(cat %s/step) * $(wc -l < %s/deleted)))\necho "Filesystem 1024-blocks Used Available Capacity Mounted"\necho "/dev/x 100 $((100 - free)) $free x /"\n' "$W" "$W" > "$b/df"
  # snapshot 1 was made by hand (no clean-up); 3/4 and 5/6 are two updates
  cat > "$b/snapper" <<SH
#!/bin/sh
case "\$*" in
  *" list "*"--columns number,pre-number,cleanup"*) echo number,pre-number,cleanup; cat "$W/list" ;;
  *" delete "*) echo "\$*" >> "$W/deleted"; shift 4; for n; do grep -v "^\$n," "$W/list" > "$W/l2"; mv "$W/l2" "$W/list"; done ;;
  *) exit 1 ;;
esac
SH
  printf '#!/bin/sh\necho "${FAKE_ROOT_FS:-btrfs}"\n' > "$b/findmnt"
  chmod +x "$b"/*
  fresh() { printf '0,,\n1,,\n3,,number\n4,3,number\n5,,number\n6,5,number\n' > "$W/list"; : > "$W/deleted"; echo "$1" > "$W/step"; }
  touch "$W/root"
  fresh 10
  run env PATH="$b:$PATH" RONINOS_SNAPPER_CONFIG="$W/root" "$m"
  [ "$status" -eq 0 ]
  [ "$(cat "$W/deleted")" = "-c root delete --sync 3 4" ]      # one update's pair: 25 GB free, enough
  # the disk stays full (personal files): the newest earlier version and the one made by hand stay
  # (audit 2026-12-15: every earlier version went, on every apt run)
  fresh 0
  run env PATH="$b:$PATH" RONINOS_SNAPPER_CONFIG="$W/root" "$m"
  [ "$status" -eq 0 ]
  [ "$(cat "$W/deleted")" = "-c root delete --sync 3 4" ]
  # started from an earlier version: / is a RAM overlay, says nothing of the disk, and a snapshot is in use
  fresh 10
  run env PATH="$b:$PATH" RONINOS_SNAPPER_CONFIG="$W/root" FAKE_ROOT_FS=overlay "$m"
  [ "$status" -eq 0 ]; [ ! -s "$W/deleted" ]
  # no snapper config (snapshots off): nothing happens
  fresh 10
  run env PATH="$b:$PATH" RONINOS_SNAPPER_CONFIG="$W/none" "$m"
  [ "$status" -eq 0 ]; [ ! -s "$W/deleted" ]
  grep -q 'DPkg::Pre-Invoke { "if \[ -x /usr/lib/roninos-snapshots/make-room \]; then /usr/lib/roninos-snapshots/make-room || true; fi"; };' \
    packages/roninos-snapshots/files/79roninos-snapshots-room
  ! grep -qE '^(SPACE|FREE)_LIMIT=' packages/roninos-snapshots/files/snapper-root.conf || false
}

@test "the notice says what Keep this version keeps: the home folder, not the system's later changes" {
  grep -q 'Your home folder is as you left it; changes made to the system since then are undone.' packages/roninos-snapshots/files/notice
  ! grep -q 'Your files are as you left them' packages/roninos-snapshots/files/notice || false
  grep -q '^nice=$(LC_ALL=C date ' packages/roninos-snapshots/files/notice   # its text is English, and so is its date
}

@test "on a slow PC the question waits until the desktop can show it (29 Dec: it was asked too soon and lost)" {
  t=$W; echo "roninos.snapshot=7 roninos.when=2026-12-29T01:00" > "$t/cmdline"
  sed "s|/proc/cmdline|$t/cmdline|; s|exec pkexec /usr/sbin/roninos-restore|echo keeps|" packages/roninos-snapshots/files/notice > "$t/notice"
  # the shell takes the name at the third look; with nobody there notify-send shows nothing
  printf '#!/bin/sh\necho x >> "%s/looks"; [ "$(wc -l < "%s/looks")" -ge 3 ]\n' "$t" "$t" > "$t/busctl"
  printf '#!/bin/sh\n[ "$(cat "%s/looks" 2>/dev/null | wc -l)" -ge 3 ] || exit 1\necho keep\n' "$t" > "$t/notify-send"
  printf '#!/bin/sh\n:\n' > "$t/sleep"; chmod +x "$t"/{busctl,notify-send,sleep}
  PATH="$t:$PATH" run sh "$t/notice"
  echo "$output"; [ "$output" = "keeps 7" ]
}

@test "the notice only runs after starting an earlier version, and keeping asks for the password" {
  grep -qx 'ConditionKernelCommandLine=roninos.snapshot' /usr/lib/systemd/user/roninos-snapshot-notice.service
  grep -q 'exec pkexec /usr/sbin/roninos-restore' /usr/lib/roninos-snapshots/notice
  grep -q '<allow_active>auth_admin</allow_active>' /usr/share/polkit-1/actions/org.roninos.snapshots.policy
  grep -q 'exec.path">/usr/sbin/roninos-restore<' /usr/share/polkit-1/actions/org.roninos.snapshots.policy
}

@test "only updates make snapshots: none at every start, so ten starts never push out the earlier versions" {
  # snapper turns on snapper-boot.timer; its snapshots count against NUMBER_LIMIT (2026-12-12, VM round)
  run systemctl is-enabled snapper-boot.timer
  [ "$output" = disabled ]
  dpkg-reconfigure -fnoninteractive snapper >/dev/null 2>&1 || true   # an upgrade of snapper keeps it off
  run systemctl is-enabled snapper-boot.timer
  [ "$output" = disabled ]
}

@test "the installer turns snapshots on: @snapshots at /.snapshots, snapper config, start mark" {
  b=packages/roninos-installer/backend/roninos-install
  grep -q '^  for x in .*@snapshots .*; do' $b
  grep -qE '^mkdir -p "\$W"/top/@\{([a-z]+,)*snapshots[,}]' live/installed-system.sh
  grep -qF 'for x in "$W"/top/@*; do btrfs subvolume create "$W/base/${x##*/}"' live/installed-system.sh
  grep -q '/.snapshots btrfs subvol=@snapshots,' $b
  grep -q 'inroot /usr/lib/roninos-snapshots/setup' $b
  grep -q 'roninos-snapshots' packages/roninos-desktop/debian/control
}

@test "earlier versions' setuid programs can't be run by users: /.snapshots is root's only, nosuid and nodev" {
  # audit 2026-12-13: @snapshots' own top was 755 without nosuid; setup's 750 went to the mount point under it
  b=packages/roninos-installer/backend/roninos-install
  grep -q '^chmod 750 "$W/top/@snapshots"' live/installed-system.sh   # the image an install writes (iso.bats looks at it)
  grep -q '/.snapshots btrfs subvol=@snapshots,$opts,nosuid,nodev ' $b
}

@test "apps from Flathub and the logs stay out of the snapshots: their own subvolumes, with what the system ships there" {
  b=packages/roninos-installer/backend/roninos-install
  for v in flatpak:/var/lib/flatpak log:/var/log; do
    sv=${v%%:*}; at=${v#*:}
    # in the image, and in the system copied file by file from it
    grep -q "^for x in .*${at#/}:@$sv" live/installed-system.sh
    grep -q "^  for x in .*@$sv .*; do" $b
    grep -q "UUID=\$(uuid \"\$root\") $at .*btrfs subvol=@$sv," $b
  done
  ! grep -q '/var/cache .*subvol' $b || false     # debconf's database lives in /var/cache: it goes back with the system
}

@test "an update fixes /.snapshots on PCs installed before: root's only, nosuid and nodev" {
  # audit 2026-12-15: only the installer did it
  h=packages/roninos-snapshots/files/harden
  mkdir -p "$W/snaps" "$W/bin"; chmod 755 "$W/snaps"; touch "$W/root.conf"
  printf '%s\n' '# RoninOS' 'UUID=1 /         btrfs subvol=@,compress=zstd:1,noatime     0 0' \
    'UUID=1 /.snapshots btrfs subvol=@snapshots,compress=zstd:1,noatime 0 0' 'UUID=2 /boot/efi vfat umask=0077 0 1' > "$W/fstab"
  printf '#!/bin/sh\necho "$*" >> %s/calls\n' "$W" > "$W/bin/mount"; cp "$W/bin/mount" "$W/bin/mountpoint"; chmod 755 "$W/bin"/*
  e() { env PATH="$W/bin:$PATH" RONINOS_SNAPPER_CONFIG="$W/root.conf" RONINOS_FSTAB="$W/fstab" RONINOS_SNAPSHOTS_AT="$W/snaps" "$h"; }
  run e
  [ "$status" -eq 0 ]
  [ "$(stat -c %a "$W/snaps")" = 750 ]
  grep -qx 'UUID=1 /.snapshots btrfs subvol=@snapshots,compress=zstd:1,noatime,nosuid,nodev 0 0' "$W/fstab"
  grep -qx 'UUID=1 /         btrfs subvol=@,compress=zstd:1,noatime     0 0' "$W/fstab"
  grep -qx -- "-o remount,nosuid,nodev $W/snaps" "$W/calls"
  # twice changes nothing more
  cp "$W/fstab" "$W/fstab.1"; run e; [ "$status" -eq 0 ]; cmp "$W/fstab" "$W/fstab.1"
  # snapshots off (no snapper config): nothing is touched
  sed -i 's/,nosuid,nodev//' "$W/fstab"; cp "$W/fstab" "$W/fstab.2"
  run env PATH="$W/bin:$PATH" RONINOS_SNAPPER_CONFIG="$W/none" RONINOS_FSTAB="$W/fstab" RONINOS_SNAPSHOTS_AT="$W/snaps" "$h"
  [ "$status" -eq 0 ]; cmp "$W/fstab" "$W/fstab.2"
  grep -q '/usr/lib/roninos-snapshots/harden' packages/roninos-snapshots/debian/postinst
  [ -x /usr/lib/roninos-snapshots/harden ]
}

@test "the start that installs an update counts as good: no failure menu after every update" {
  # audit 2026-12-15: RoninHub installs updates in a start of their own (system-update.target), which
  # never reaches the login screen, so the next start showed the menu as if this one had failed
  mkdir -p "$W/bin"; printf '#!/bin/sh\necho "$*" >> %s/calls\n' "$W" > "$W/bin/grub-editenv"; chmod 755 "$W/bin/grub-editenv"
  ln -s /var/lib/roninhub/staged "$W/system-update"
  run timeout 20 env PATH="$W/bin:$PATH" RONINOS_SYSTEM_UPDATE="$W/system-update" RONINOS_BOOT_ENV="$W/env" /usr/lib/roninos-snapshots/boot-ok
  [ "$status" -eq 0 ]
  [ "$(cat "$W/calls")" = "$W/env set roninos_boot=ok" ]
  [ -L /etc/systemd/system/system-update.target.wants/roninos-boot-ok.service ]
}

@test "after Keep this version, the tidy-up waits until this start is proved good (review 20 Dec)" {
  # boot-ok is exec: an After= on it waits only for it to start, not for its 10 s check, and the
  # tidy-up deletes the system that was replaced. boot-ok starts it, once the start is good.
  u=/usr/lib/systemd/system/roninos-after-restore.service
  ! grep -q '^WantedBy=' "$u" || false
  ! grep -q '^After=roninos-boot-ok' "$u" || false
  [ ! -e /etc/systemd/system/graphical.target.wants/roninos-after-restore.service ]
  # nor does installing or updating the package start it (second review 20 Dec: debhelper's
  # postinst started it, so an update through RoninHub could run it before the start was proved)
  dpkg-deb -e "$(ls "$DEBS"/roninos-snapshots_*_all.deb)" "$W/ctl"
  ! grep -q 'roninos-after-restore' "$W/ctl/postinst" || false
  mkdir -p "$W/bin"
  printf '#!/bin/sh\necho "editenv $*" >> %s/calls\n' "$W" > "$W/bin/grub-editenv"
  printf '#!/bin/sh\necho "systemctl $*" >> %s/calls\n' "$W" > "$W/bin/systemctl"
  printf '#!/bin/sh\nexit 0\n' > "$W/bin/pgrep"
  chmod 755 "$W/bin/grub-editenv" "$W/bin/systemctl" "$W/bin/pgrep"
  touch "$W/restored"
  run timeout 30 env PATH="$W/bin:$PATH" RONINOS_SYSTEM_UPDATE="$W/no-such-link" RONINOS_GENERATOR_DEFAULT="$W/no-gen" \
    RONINOS_BOOT_ENV="$W/env" RONINOS_RESTORED="$W/restored" /usr/lib/roninos-snapshots/boot-ok
  [ "$status" -eq 0 ]
  [ "$(sed -n 1p "$W/calls")" = "editenv $W/env set roninos_boot=ok" ]
  [ "$(sed -n 2p "$W/calls")" = "systemctl start --no-block roninos-after-restore.service" ]
  # no Keep this version: nothing to tidy
  rm -f "$W/restored" "$W/calls"
  run timeout 30 env PATH="$W/bin:$PATH" RONINOS_SYSTEM_UPDATE="$W/no-such-link" RONINOS_GENERATOR_DEFAULT="$W/no-gen" \
    RONINOS_BOOT_ENV="$W/env" RONINOS_RESTORED="$W/restored" /usr/lib/roninos-snapshots/boot-ok
  [ "$status" -eq 0 ]
  [ "$(cat "$W/calls")" = "editenv $W/env set roninos_boot=ok" ]
}

@test "an update's start counts as good even after RoninHub took /system-update away" {
  # review 2026-12-15: roninhub-offline-update removes /system-update first thing; boot-ok may start
  # after that. systemd's generator pointed this start at system-update.target, and that stays.
  mkdir -p "$W/bin" "$W/gen"; printf '#!/bin/sh\necho "$*" >> %s/calls\n' "$W" > "$W/bin/grub-editenv"; chmod 755 "$W/bin/grub-editenv"
  ln -s /usr/lib/systemd/system/system-update.target "$W/gen/default.target"
  run timeout 20 env PATH="$W/bin:$PATH" RONINOS_SYSTEM_UPDATE="$W/no-such-link" RONINOS_GENERATOR_DEFAULT="$W/gen/default.target" \
    RONINOS_BOOT_ENV="$W/env" /usr/lib/roninos-snapshots/boot-ok
  [ "$status" -eq 0 ]
  [ "$(cat "$W/calls")" = "$W/env set roninos_boot=ok" ]
}

@test "back from hibernation, the start counts as good: no failure menu at the next start" {
  # GRUB marks every start as begun, the one that wakes the PC from hibernation too; boot-ok ran
  # before the PC hibernated, so systemd's sleep hook marks it instead. Other sleeps leave the mark.
  h=/usr/lib/systemd/system-sleep/roninos-snapshots
  [ -x "$h" ]
  mkdir -p "$W/bin"; printf '#!/bin/sh\necho "$*" >> %s/calls\n' "$W" > "$W/bin/grub-editenv"; chmod 755 "$W/bin/grub-editenv"
  : > "$W/env"
  for a in "pre hibernate" "post suspend" "pre suspend-then-hibernate"; do
    env PATH="$W/bin:$PATH" RONINOS_BOOT_ENV="$W/env" "$h" $a
  done
  [ ! -e "$W/calls" ]
  for a in "post hibernate" "post suspend-then-hibernate" "post hybrid-sleep"; do
    env PATH="$W/bin:$PATH" RONINOS_BOOT_ENV="$W/env" "$h" $a
  done
  [ "$(sort -u "$W/calls")" = "$W/env set roninos_boot=ok" ]
  [ "$(wc -l < "$W/calls")" -eq 3 ]
  # a PC without the mark (not installed by RoninOS) is left alone
  rm "$W/calls"; env PATH="$W/bin:$PATH" RONINOS_BOOT_ENV="$W/none" "$h" post hibernate
  [ ! -e "$W/calls" ]
}

@test "the EFI partition is let go before hibernating: Windows may change it while RoninOS sleeps (audit 18 Dec)" {
  # the partition is shared with Windows; kept mounted through hibernation, the waking kernel wrote
  # to it from its old copy of the FAT (grub-editenv below) and could corrupt Windows' boot files
  h=/usr/lib/systemd/system-sleep/roninos-snapshots
  mkdir -p "$W/bin" "$W/esp"
  for c in sync umount; do printf '#!/bin/sh\necho "%s $*" >> %s/calls\n' "$c" "$W" > "$W/bin/$c"; chmod 755 "$W/bin/$c"; done
  printf '#!/bin/sh\necho "grub-editenv $*" >> %s/calls\n' "$W" > "$W/bin/grub-editenv"; chmod 755 "$W/bin/grub-editenv"
  printf '#!/bin/sh\nexit 0\n' > "$W/bin/mountpoint"; chmod 755 "$W/bin/mountpoint"
  # the automount below, the partition on top (what findmnt shows for an automounted ESP in use)
  printf '#!/bin/sh\nprintf "autofs\\nvfat\\n"\n' > "$W/bin/findmnt"; chmod 755 "$W/bin/findmnt"
  for k in hibernate suspend-then-hibernate hybrid-sleep; do
    rm -f "$W/calls"
    env PATH="$W/bin:$PATH" RONINOS_ESP="$W/esp" RONINOS_BOOT_ENV="$W/none" "$h" pre $k
    [ "$(cat "$W/calls")" = "$(printf 'sync -f %s\numount %s' "$W/esp" "$W/esp")" ] || { echo "$k: $(cat "$W/calls")"; false; }
  done
  # suspend to RAM keeps everything: no other system can start meanwhile
  rm -f "$W/calls"; env PATH="$W/bin:$PATH" RONINOS_ESP="$W/esp" "$h" pre suspend
  [ ! -e "$W/calls" ]
  # mounted with no automount below (fstab changed by hand): nothing would mount it again, so it stays
  printf '#!/bin/sh\necho vfat\n' > "$W/bin/findmnt"
  env PATH="$W/bin:$PATH" RONINOS_ESP="$W/esp" "$h" pre hibernate
  [ ! -e "$W/calls" ]
  # in use: it stays mounted, and the journal says why (review 18 Dec)
  printf '#!/bin/sh\nprintf "autofs\\nvfat\\n"\n' > "$W/bin/findmnt"
  printf '#!/bin/sh\necho "umount $*" >> %s/umounts\necho "umount: target is busy." >&2\nexit 32\n' "$W" > "$W/bin/umount"
  printf '#!/bin/sh\nexit 0\n' > "$W/bin/sleep"; chmod 755 "$W/bin/sleep"
  run env PATH="$W/bin:$PATH" RONINOS_ESP="$W/esp" RONINOS_RUN="$W/run" "$h" pre hibernate
  [ "$status" -eq 0 ]
  [[ $output == *"is in use and stays mounted"* ]]
  # it waits a little for whatever uses it first (audit 18 Dec: one try only)
  [ "$(wc -l < "$W/umounts")" -eq 5 ]
  # and on waking, it is not written from the old copy: let go first, or the boot mark waits
  rm -f "$W/calls"; touch "$W/env"
  run env PATH="$W/bin:$PATH" RONINOS_ESP="$W/esp" RONINOS_RUN="$W/run" RONINOS_BOOT_ENV="$W/env" "$h" post hibernate
  [ "$status" -eq 0 ]
  ! grep -q grub-editenv "$W/calls" 2>/dev/null || false
  [[ $output == *"not written"* ]]
  # still busy on the next wake: the same. Free on waking: let go, read afresh, then written
  printf '#!/bin/sh\nexit 1\n' > "$W/bin/umount"; chmod 755 "$W/bin/umount"
  run env PATH="$W/bin:$PATH" RONINOS_ESP="$W/esp" RONINOS_RUN="$W/run" "$h" pre hibernate
  printf '#!/bin/sh\necho "umount $*" >> %s/calls\n' "$W" > "$W/bin/umount"
  rm -f "$W/calls"
  env PATH="$W/bin:$PATH" RONINOS_ESP="$W/esp" RONINOS_RUN="$W/run" RONINOS_BOOT_ENV="$W/env" "$h" post hibernate
  [ "$(cat "$W/calls")" = "$(printf 'umount %s\ngrub-editenv %s set roninos_boot=ok' "$W/esp" "$W/env")" ]
  [ ! -e "$W/run/roninos-esp-kept" ]
  # not mounted (the automount already let it go): nothing to do
  rm -f "$W/calls"
  printf '#!/bin/sh\nexit 1\n' > "$W/bin/mountpoint"
  env PATH="$W/bin:$PATH" RONINOS_ESP="$W/esp" "$h" pre hibernate
  [ ! -e "$W/calls" ]
}

@test "the installed system mounts the EFI partition only while it is used (automount), not through hibernation (audit 18 Dec)" {
  b="$BATS_TEST_DIRNAME/../packages/roninos-installer/backend/roninos-install"
  grep -qE '^UUID=\$\(uuid "\$esp"\)  /boot/efi vfat  umask=0077,noauto,x-systemd\.automount,x-systemd\.idle-timeout=1min 0 2$' "$b"
}

@test "Keep this version never deletes a system kept from last time while something of the person's is still in it" {
  # audit 2026-12-15: an earlier @previous was deleted whole (btrfs subvolume delete -R), with any
  # subvolume carry-subvolumes could not move out of it. Fifth audit: it stopped and asked the
  # person to move them by hand, without saying how; now it moves them itself.
  r=packages/roninos-snapshots/files/roninos-restore
  t=$W/top; mkdir -p "$t/@snapshots/4/snapshot/usr" "$t/@/usr" "$t/@previous/srv/data"
  echo mine > "$t/@previous/srv/data/f"; touch "$t/@/usr/now"
  b=$W/bin; mkdir -p "$b"
  cat > "$b/btrfs" <<SH
#!/bin/sh
case "\$1 \$2" in
  "subvolume list") [ "\$4" = "$t/@previous" ] && [ -e "$t/@previous/srv/data" ] && echo "ID 262 gen 9 top level 256 path @previous/srv/data"; exit 0 ;;
  "subvolume snapshot") cp -a "\$3" "\$4" ;;
  "subvolume delete") for a; do :; done; rm -rf "\$a" ;;
  *) exit 1 ;;
esac
SH
  chmod 755 "$b/btrfs"
  echo "root=UUID=x ro roninos.snapshot=4" > "$W/cmdline"
  run env PATH="$b:$PATH" RONINOS_CMDLINE="$W/cmdline" RONINOS_RESTORE_TOP="$t" bash "$r" 4 --no-reboot
  echo "$output"
  [ "$status" -eq 0 ]
  # the person's subvolume came along into the version kept now; the system replaced now is @previous
  [ "$(cat "$t/@/srv/data/f")" = mine ]
  [ -e "$t/@previous/usr/now" ]; [ ! -e "$t/@/usr/now" ]; [ ! -e "$t/@restored" ]
}

@test "Keep this version: what cannot be moved out of the system kept from last time stops it, deletes nothing, and says how to move it" {
  r=packages/roninos-snapshots/files/roninos-restore
  t=$W/top; mkdir -p "$t/@snapshots/4/snapshot/usr" "$t/@/usr" "$t/@previous/srv"
  touch "$t/@/usr/now"
  b=$W/bin; mkdir -p "$b"
  # a subvolume that is listed but cannot be moved
  cat > "$b/btrfs" <<SH
#!/bin/sh
case "\$1 \$2" in
  "subvolume list") [ "\$4" = "$t/@previous" ] && echo "ID 262 gen 9 top level 256 path @previous/srv/stuck"; exit 0 ;;
  "subvolume snapshot") cp -a "\$3" "\$4" ;;
  "subvolume delete") for a; do :; done; rm -rf "\$a" ;;
  *) exit 1 ;;
esac
SH
  chmod 755 "$b/btrfs"
  echo "root=UUID=x ro roninos.snapshot=4" > "$W/cmdline"
  run env PATH="$b:$PATH" RONINOS_CMDLINE="$W/cmdline" RONINOS_RESTORE_TOP="$t" bash "$r" 4 --no-reboot
  echo "$output"
  [ "$status" -eq 1 ]
  [[ $output == *"/srv/stuck"* ]]
  [[ $output == *"sudo mount -o subvolid=5 "* ]]
  [[ $output == *"sudo mv '/mnt/roninos/@previous/srv/stuck' '/mnt/roninos/@home/kept-srv-stuck'"* ]]
  [ -d "$t/@previous/srv" ]; [ -e "$t/@/usr/now" ]; [ ! -e "$t/@restored" ]
}

@test "Keep this version: when only some subvolumes could be moved, it says which moved instead of \"nothing was changed\"" {
  # audit 2026-12-16: one subvolume was moved into the running system and the message still said
  # nothing had been changed
  r=packages/roninos-snapshots/files/roninos-restore
  t=$W/top; mkdir -p "$t/@snapshots/4/snapshot/usr" "$t/@/usr" "$t/@previous/srv/data"
  echo mine > "$t/@previous/srv/data/f"; touch "$t/@/usr/now"
  b=$W/bin; mkdir -p "$b"
  cat > "$b/btrfs" <<SH
#!/bin/sh
case "\$1 \$2" in
  "subvolume list") [ "\$4" = "$t/@previous" ] || exit 0
     [ ! -e "$t/@previous/srv/data" ] || echo "ID 262 gen 9 top level 256 path @previous/srv/data"
     echo "ID 263 gen 9 top level 256 path @previous/srv/stuck"; exit 0 ;;
  "subvolume snapshot") cp -a "\$3" "\$4" ;;
  "subvolume delete") for a; do :; done; rm -rf "\$a" ;;
  *) exit 1 ;;
esac
SH
  chmod 755 "$b/btrfs"
  echo "root=UUID=x ro roninos.snapshot=4" > "$W/cmdline"
  run env PATH="$b:$PATH" RONINOS_CMDLINE="$W/cmdline" RONINOS_RESTORE_TOP="$t" bash "$r" 4 --no-reboot
  echo "$output"
  [ "$status" -eq 1 ]
  [ "$(cat "$t/@/srv/data/f")" = mine ]
  [[ $output != *"nothing was changed"* ]]
  [[ $output == *"moved into the system RoninOS starts by default: /srv/data"* ]]
  [[ $output == *"the earlier version was not kept"* ]]
  [[ $output == *"/srv/stuck"* ]]
  [ ! -e "$t/@restored" ]
}

@test "Keep this version: a replaced system that could not be deleted, with nothing left in it, is said as such" {
  # audit 7 (16 Dec): it said "could not be moved out of it:" followed by an empty list
  r=packages/roninos-snapshots/files/roninos-restore
  t=$W/top; mkdir -p "$t/@snapshots/4/snapshot/usr" "$t/@/usr" "$t/@previous/usr"
  b=$W/bin; mkdir -p "$b"
  cat > "$b/btrfs" <<SH
#!/bin/sh
case "\$1 \$2" in
  "subvolume list") exit 0 ;;
  "subvolume delete") exit 0 ;;
  *) exit 1 ;;
esac
SH
  chmod 755 "$b/btrfs"
  echo "root=UUID=x ro roninos.snapshot=4" > "$W/cmdline"
  run env PATH="$b:$PATH" RONINOS_CMDLINE="$W/cmdline" RONINOS_RESTORE_TOP="$t" bash "$r" 4 --no-reboot
  echo "$output"
  [ "$status" -eq 1 ]
  [[ $output != *"could not be moved out of it"* ]]
  [[ $output == *"could not be deleted"* ]]
  [ ! -e "$t/@restored" ]
}
