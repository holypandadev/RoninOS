#!/usr/bin/env bats
# roninos-tuning: the performance defaults RoninOS adopts from CachyOS, Bazzite and Nobara (list A).

setup_file() {
  export TUNE_OUT=$(mktemp -d)
  tools/build-package.sh packages/roninos-tuning --out "$TUNE_OUT" >&3 2>&1 || true
}
teardown_file() { rm -rf "$TUNE_OUT"; }
setup() { deb=$(ls "$TUNE_OUT"/roninos-tuning_*_all.deb); X=$(mktemp -d); dpkg-deb -x "$deb" "$X"; }
teardown() { rm -rf "$X" "${W:-}"; }

val() { sed -n "s/^-\{0,1\}$1 *= *//p" "$X/usr/lib/sysctl.d/70-roninos.conf"; }

@test "sysctl: game memory maps, zram-friendly swap, smoother writes, BBR, no split-lock stalls" {
  [ "$(val vm.max_map_count)" = 2147483642 ]
  [ "$(val vm.swappiness)" = 100 ]
  [ "$(val vm.page-cluster)" = 0 ]
  [ "$(val vm.vfs_cache_pressure)" = 50 ]
  [ "$(val vm.dirty_ratio)" = 10 ]
  [ "$(val vm.dirty_background_ratio)" = 3 ]
  [ "$(val net.ipv4.tcp_congestion_control)" = bbr ]
  [ "$(val net.ipv4.tcp_mtu_probing)" = 1 ]
  [ "$(val kernel.split_lock_mitigate)" = 0 ]
}

@test "zram swap of RAM size with zstd, and the generator that makes it" {
  f="$X/usr/lib/systemd/zram-generator.conf.d/50-roninos.conf"
  # zram-generator's own file belongs to systemd-zram-generator: packages add a snippet instead.
  [ ! -e "$X/usr/lib/systemd/zram-generator.conf" ]
  grep -qx 'zram-size = ram' "$f"
  grep -qx 'compression-algorithm = zstd' "$f"
  grep -qx 'swap-priority = 100' "$f"
  dpkg-deb -f "$deb" Depends | grep -q systemd-zram-generator
}

@test "installs next to everything it depends on (no file clashes with other packages)" {
  apt-get update -qq
  apt-get install -y -qq --no-install-recommends "$deb" >/dev/null
  dpkg -s roninos-tuning | grep -qx 'Status: install ok installed'
}

@test "NTSync and BBR modules load at boot; hardware watchdogs do not" {
  grep -qx ntsync "$X/usr/lib/modules-load.d/roninos.conf"
  grep -qx tcp_bbr "$X/usr/lib/modules-load.d/roninos.conf"
  for m in iTCO_wdt sp5100_tco wdat_wdt; do grep -qx "blacklist $m" "$X/usr/lib/modprobe.d/roninos-watchdog.conf"; done
}

@test "I/O scheduler by disk: none for NVMe, mq-deadline for SSD, bfq for HDD" {
  r="$X/usr/lib/udev/rules.d/60-roninos-ioschedulers.rules"
  h=/usr/lib/roninos/roninos-iosched
  # Set through a helper that retries: the kernel answers "busy" when two disks on one
  # controller switch at the same moment, and a plain ATTR write would leave one on none.
  grep -q 'KERNEL=="nvme\[0-9\]\*n\[0-9\]\*".*RUN+="'$h' %k none"' "$r"
  grep -q 'ATTR{queue/rotational}=="0".*RUN+="'$h' %k mq-deadline"' "$r"
  grep -q 'ATTR{queue/rotational}=="1".*RUN+="'$h' %k bfq"' "$r"
  ! grep -q 'ATTR{queue/scheduler}=' "$r" || false
  [ -x "$X$h" ]
  # bfq is a module: it must be loaded before the rule picks it, or the disk silently stays on none
  grep -qx bfq "$X/usr/lib/modules-load.d/roninos.conf"
  a=$(grep -n 'IMPORT{builtin}="kmod load bfq"' "$r" | cut -d: -f1)
  b=$(grep -n "RUN+=\"$h %k bfq\"" "$r" | cut -d: -f1)
  [ -n "$a" ]
  [ "$a" -lt "$b" ]
}

@test "the scheduler helper retries while the disk is busy, and gives up after its tries" {
  h="$X/usr/lib/roninos/roninos-iosched"
  sys=$(mktemp -d)
  # The disk's queue appears only after a moment: writes fail first, then succeed.
  (sleep 0.5; mkdir -p "$sys/block/sdz/queue"; : > "$sys/block/sdz/queue/scheduler") &
  RONINOS_SYSFS="$sys" RONINOS_IOSCHED_DELAY=0.1 run "$h" sdz mq-deadline
  wait
  [ "$status" -eq 0 ]
  [ "$(cat "$sys/block/sdz/queue/scheduler")" = mq-deadline ]
  # Never writable: exits non-zero after its tries, quickly.
  RONINOS_SYSFS="$sys" RONINOS_IOSCHED_DELAY=0.01 run timeout 10 "$h" sdy bfq
  [ "$status" -ne 0 ]
  [ "$status" -ne 124 ]
  # Only disk names: nothing else can be written through it.
  RONINOS_SYSFS="$sys" run "$h" ../../etc none
  [ "$status" -ne 0 ]
}

@test "open-file limit, THP defrag, journal cap, weekly TRIM and gamemode" {
  grep -qx 'DefaultLimitNOFILE=2048:2097152' "$X/usr/lib/systemd/system.conf.d/10-roninos-limits.conf"
  grep -qx 'w! /sys/kernel/mm/transparent_hugepage/defrag - - - - defer+madvise' "$X/usr/lib/tmpfiles.d/roninos-thp.conf"
  grep -qx 'SystemMaxUse=200M' "$X/usr/lib/systemd/journald.conf.d/roninos.conf"
  dpkg-deb -f "$deb" Depends | grep -q gamemode
  dpkg-deb -e "$deb" "$X/ctl"; grep -q 'fstrim.timer' "$X/ctl/postinst"
}

@test "the rules and sysctl files parse: udevadm verify and sysctl accept them" {
  command -v udevadm >/dev/null || apt-get install -y -qq --no-install-recommends udev >/dev/null
  udevadm verify "$X/usr/lib/udev/rules.d/60-roninos-ioschedulers.rules"
  # every line is key = value with a key the running kernel knows; "-key" may be absent (CPU-specific)
  while IFS= read -r l; do
    case $l in ''|\#*|-*) continue ;; esac
    k=${l%% =*}; [ -e "/proc/sys/${k//.//}" ] || { echo "unknown sysctl $k"; false; }
  done < "$X/usr/lib/sysctl.d/70-roninos.conf"
}

@test "roninos-desktop pulls in roninos-tuning" {
  grep -q 'roninos-tuning' packages/roninos-desktop/debian/control
}

# ---- hibernation: a swap file on its own subvolume (roninos-swapfile, run by the installer) ------
# btrfs stand-in: mkswapfile makes the file; map-swapfile -r prints only the offset, as the real one
# does (btrfs-progs 6.14, cmds/inspect.c, "-r: print only the value for resume_offset"; same output
# recorded in the VM round of tests/vm/install-test.py). stat -f stands in for the disk's size.
swapfile() {   # swapfile MEM_KIB FS_BYTES [the btrfs command that fails: mkswapfile or map-swapfile]
  W=$(mktemp -d); mkdir -p "$W/bin" "$W/swap" "$W/grub.d"
  printf 'MemTotal:       %s kB\nMemFree:          123456 kB\n' "$1" > "$W/meminfo"
  printf 'UUID=1111-aaaa / btrfs subvol=@ 0 0\n' > "$W/fstab"
  cat > "$W/bin/btrfs" <<EOF
#!/bin/sh
echo "\$*" >> "$W/btrfs.log"
case "\$1 \$2" in
  "filesystem mkswapfile") [ "${3:-}" != mkswapfile ] || { echo "ERROR: cannot make it" >&2; exit 1; }
    eval "f=\\\${\$#}"; : > "\$f"; chmod 600 "\$f" ;;
  "inspect-internal map-swapfile") [ "${3:-}" != map-swapfile ] || { echo "ERROR: not a swap file" >&2; exit 1; }
    echo 533760 ;;
esac
EOF
  printf '#!/bin/sh\n[ "$1" = -f ] || exec /usr/bin/stat "$@"\necho "%s 4096"\n' $(($2 / 4096)) > "$W/bin/stat"
  chmod 755 "$W/bin/btrfs" "$W/bin/stat"
  run env PATH="$W/bin:$PATH" RONINOS_SWAP_DIR="$W/swap" RONINOS_MEMINFO="$W/meminfo" RONINOS_FSTAB="$W/fstab" \
    RONINOS_SECUREBOOT="${SB:-$W/no-secureboot}" RONINOS_HIBERNATE_CFG="$W/grub.d/roninos-hibernate.cfg" "$X/usr/lib/roninos/roninos-swapfile" 2222-bbbb
}
cmdline() { GRUB_CMDLINE_LINUX="$1" sh -c ". '$W/grub.d/roninos-hibernate.cfg'; ${2:-}echo \$GRUB_CMDLINE_LINUX"; }

@test "hibernation: a swap file as big as the RAM, used after zram, and resume= in the boot menu" {
  swapfile 16318460 $((500 * 1000 ** 3))      # 16 GB of RAM (15.6 GiB), a 500 GB disk
  echo "$output"; [ "$status" -eq 0 ]
  grep -qx "filesystem mkswapfile --size 16g $W/swap/swapfile" "$W/btrfs.log"
  grep -qx "inspect-internal map-swapfile -r $W/swap/swapfile" "$W/btrfs.log"
  grep -qx "$W/swap/swapfile none swap defaults,pri=10 0 0" "$W/fstab"
  # zram (priority 100) fills first; the file below it takes what zram cannot, and the hibernation image
  [ "$(sed -n 's/^swap-priority = //p' "$X/usr/lib/systemd/zram-generator.conf.d/50-roninos.conf")" -gt 10 ]
  [ "$(cmdline "")" = "resume=UUID=2222-bbbb resume_offset=533760" ]
  # read twice (update-grub may): no second copy; the line keeps what was there
  [ "$(cmdline "quiet" ". '$W/grub.d/roninos-hibernate.cfg'; ")" = "quiet resume=UUID=2222-bbbb resume_offset=533760" ]
}

@test "hibernation: on a small disk the swap file takes at most a quarter of it, and no less than half the RAM" {
  swapfile $((16 * 1024 * 1024)) $((40 * 1000 ** 3))   # 16 GiB of RAM, the smallest disk RoninOS takes
  [ "$status" -eq 0 ]
  grep -qx "filesystem mkswapfile --size 9g $W/swap/swapfile" "$W/btrfs.log"   # 40 GB / 4 = 9.3 GiB
  # 32 GiB of RAM there: 9 GiB would often not hold the image, so no file and no hibernation
  swapfile $((32 * 1024 * 1024)) $((40 * 1000 ** 3))
  [ "$status" -ne 0 ]
  [ ! -e "$W/btrfs.log" ]
  [ ! -e "$W/swap/swapfile" ]
  [ "$(cmdline "quiet")" = "quiet nohibernate" ]
}

@test "hibernation: with Secure Boot on (no hibernation there) no swap file takes the disk (audit 18 Dec)" {
  # Debian's kernel never hibernates under Secure Boot (lockdown): 64 GB of RAM lost 59 GiB of disk
  SB=$(mktemp); printf '\006\000\000\000\001' > "$SB"    # the SecureBoot EFI variable: attributes, then 1
  swapfile 16318460 $((500 * 1000 ** 3))
  echo "$output"; [ "$status" -eq 0 ]
  [ ! -e "$W/btrfs.log" ]
  [ ! -e "$W/swap/swapfile" ]
  ! grep -q swapfile "$W/fstab" || false
  [ "$(cmdline "quiet")" = "quiet nohibernate" ]
  # Secure Boot off (0): the file as before
  printf '\006\000\000\000\000' > "$SB"
  swapfile 16318460 $((500 * 1000 ** 3))
  [ "$status" -eq 0 ]
  grep -qx "filesystem mkswapfile --size 16g $W/swap/swapfile" "$W/btrfs.log"
  SB=
}

@test "hibernation: without a swap file the kernel offers no hibernation (the power menu shows none)" {
  for fails in mkswapfile map-swapfile; do     # map-swapfile failing: the file made just before goes
    swapfile 16318460 $((500 * 1000 ** 3)) $fails
    [ "$status" -ne 0 ]
    grep -q "filesystem mkswapfile" "$W/btrfs.log"
    [ ! -e "$W/swap/swapfile" ]
    ! grep -q swapfile "$W/fstab" || false
    [ "$(cmdline "quiet")" = "quiet nohibernate" ]
  done
  grep -q "inspect-internal map-swapfile" "$W/btrfs.log"
}

@test "hibernation: the installer makes the @swap subvolume, mounts it and runs roninos-swapfile" {
  b=packages/roninos-installer/backend/roninos-install
  grep -q '^  for x in @swap .*; do' $b
  grep -qE '^mkdir -p "\$W"/top/@\{([a-z]+,)*swap[,}]' live/installed-system.sh
  grep -qF 'for x in "$W"/top/@*; do btrfs subvolume create "$W/base/${x##*/}"' live/installed-system.sh
  grep -q 'mount -o "subvol=@swap,noatime" "$root" "$T/swap"' $b
  grep -q 'UUID=$(uuid "$root") /swap .*btrfs subvol=@swap,noatime ' $b
  grep -q 'inroot /usr/lib/roninos/roninos-swapfile "$(uuid "$root")"' $b
  # it runs before the boot menu is made, and the target's /swap is unmounted on the way out
  # (it runs beside other steps, which are waited for before that)
  at() { grep -n "$1" $b | tail -n 1 | cut -d: -f1; }
  made=$(at '|| beside swapfile swapfile$') waited=$(at '^together   #') menu=$(at '^inroot env PATH="$grub_path" update-grub$')
  [ "$made" -lt "$waited" ]
  [ "$waited" -lt "$menu" ]
  grep -q 'boot/efi swap var/lib/flatpak' $b
}

@test "hibernation: the USB stick's live system offers none (it has no swap to hibernate to)" {
  grep -q -- '--bootappend-live "[^"]* nohibernate' live/auto/config
}

@test "the kernel preempts fully, for low audio latency; GRUB picks it up when the package installs" {
  # owner 2026-12-11: streaming and music production without crackles
  cfg="$X/etc/default/grub.d/roninos-tuning.cfg"
  export RONINOS_TUNING_MARK="$X/usr/lib/roninos/roninos-iosched"   # the package's files are in $X here
  [ "$(GRUB_CMDLINE_LINUX_DEFAULT="quiet splash" sh -c ". '$cfg'; echo \$GRUB_CMDLINE_LINUX_DEFAULT")" = "quiet splash preempt=full" ]
  # sourced twice (update-grub reads every file): the option is not repeated
  [ "$(GRUB_CMDLINE_LINUX_DEFAULT="quiet" sh -c ". '$cfg'; . '$cfg'; echo \$GRUB_CMDLINE_LINUX_DEFAULT")" = "quiet preempt=full" ]
  grep -q 'update-grub' packages/roninos-tuning/debian/postinst
}

@test "removing roninos-tuning takes its kernel option out of the boot menu" {
  # the GRUB file is a conffile and stays until purge; once the package's files are gone it adds nothing
  cfg="$X/etc/default/grub.d/roninos-tuning.cfg"
  [ "$(RONINOS_TUNING_MARK=/nonexistent GRUB_CMDLINE_LINUX_DEFAULT="quiet" sh -c ". '$cfg'; echo \$GRUB_CMDLINE_LINUX_DEFAULT")" = "quiet" ]
  # and the menu is made again on removal
  grep -q 'remove' packages/roninos-tuning/debian/postrm
  grep -q 'update-grub' packages/roninos-tuning/debian/postrm
}

# --- from CachyOS and Bazzite (17 Dec), each checked against RoninOS first ---

@test "a program that eats all the memory is closed instead of the whole desktop freezing: earlyoom, set for zram" {
  # not systemd-oomd: it closes whole cgroups, and Hyprland runs every app in the session's own scope,
  # so it would close the whole desktop (review 17 Dec)
  dpkg-deb -f "$deb" Depends | grep -qw earlyoom
  ! dpkg-deb -f "$deb" Depends | grep -qw systemd-oomd || false
  f="$X/usr/lib/systemd/system/earlyoom.service.d/10-roninos.conf"
  grep -qx 'ExecStart=' "$f"
  args=$(sed -n 's|^ExecStart=/usr/bin/earlyoom ||p' "$f")
  grep -qF ")\$\$'" <<<"$args"            # systemd's literal dollar
  args=${args//\$\$/\$}                   # what earlyoom is given
  # by memory alone: zram swap of RAM size is seldom full while the PC freezes
  # both thresholds: one value sets the SIGKILL one at half, which a mostly free zram never meets
  grep -q -- '-m 5 -s 100,100 ' <<<"$args"
  # an update's children (zstd, mkinitramfs, maintainer scripts, flatpak) inherit a low score, so
  # earlyoom never picks them: it closes the highest score (review 17 Dec)
  for s in roninhub-offline-update roninhub-helper unattended-upgrades apt-daily-upgrade; do
    grep -qx 'OOMScoreAdjust=-900' "$X/usr/lib/systemd/system/$s.service.d/10-roninos-oom.conf"
  done
  # an upgrade of a running PC takes the new arguments at once
  dpkg-deb -e "$deb" "$X/ctl2"; grep -q 'try-restart earlyoom.service' "$X/ctl2/postinst"
  # updates are never closed; the desktop itself only last
  grep -qF -- "--ignore '(^|/)(dpkg|apt|apt-get|unattended-upgr|roninhub-.*)\$'" <<<"$args"
  # RoninHub's helpers, never its window: a store that takes the memory is closed like any app (audit 18 Dec)
  re=$(sed -n "s/.*--ignore '\([^']*\)'.*/\1/p" <<<"$args")
  for n in roninhub-helper roninhub-offlin roninhub-boot-r dpkg; do [[ $n =~ $re ]] || { echo "not ignored: $n"; false; }; done
  for n in roninhub firefox; do ! [[ $n =~ $re ]] || { echo "ignored: $n"; false; }; done
  grep -qF -- "--avoid '(^|/)(Hyprland|start-hyprland|dms|dms-greeter|qs|quickshell|Xwayland|greetd|pipewire|wireplumber|dbus-daemon|dbus-broker)\$'" <<<"$args"
  # earlyoom itself takes them
  apt-get update -qq; apt-get install -y -qq --no-install-recommends earlyoom >/dev/null
  out=$(eval "timeout 2 /usr/bin/earlyoom --dryrun $args" 2>&1 || true)
  grep -q 'Will ignore process names' <<<"$out" && grep -q 'Will avoid killing process names' <<<"$out" || { echo "$out"; false; }
  # and roninhub's helper is given time to finish a package install at shutdown
  grep -qx 'TimeoutStopSec=30min' "$X/usr/lib/systemd/system/roninhub-helper.service.d/20-roninos-timeouts.conf"
  # SIGTERM to the helper alone, which waits for apt; apt and dpkg are not stopped halfway (audit 18 Dec)
  grep -qx 'KillMode=mixed' "$X/usr/lib/systemd/system/roninhub-helper.service.d/20-roninos-timeouts.conf"
  # stopped before the network at shutdown (audit 18 Dec); the running system's view of both is checked
  # in the VM install test (systemctl show)
  grep -qx 'After=network.target' "$X/usr/lib/systemd/system/roninhub-helper.service.d/20-roninos-timeouts.conf"
}

@test "earlyoom is on once the package installs" {
  apt-get update -qq
  apt-get install -y -qq --no-install-recommends "$deb" >/dev/null
  [ -L /etc/systemd/system/multi-user.target.wants/earlyoom.service ]
}

@test "a copy to a USB stick or hard disk is really done when it says so: slow disks get a cap on unwritten data" {
  f="$X/usr/lib/udev/rules.d/61-roninos-writeback.rules"
  # 64 MiB, not 16: an install on a USB SSD keeps this cap for its system disk (review 17 Dec)
  grep -q 'ENV{ID_BUS}=="usb".*ATTR{bdi/strict_limit}="1", ATTR{bdi/max_bytes}="67108864"' "$f"
  grep -q 'ATTR{queue/rotational}=="1".*ATTR{bdi/max_bytes}="268435456"' "$f"
  grep -q 'ATTR{removable}=="1".*ATTR{bdi/max_bytes}="268435456"' "$f"
  # the USB rule last: a USB disk also matches the removable or rotational ones
  [ "$(grep -v '^#' "$f" | grep -c 'max_bytes')" -eq 4 ]
  tail -n 2 "$f" | grep -q 'ID_BUS}=="usb"'
  command -v udevadm >/dev/null || apt-get install -y -qq --no-install-recommends udev >/dev/null
  udevadm verify "$f"
}

@test "shutdown waits 10 s, not 90, for a program that will not stop; start-up waits are left alone" {
  for d in system user; do
    f="$X/usr/lib/systemd/$d.conf.d/20-roninos-timeouts.conf"
    grep -qx '\[Manager\]' "$f"; grep -qx 'DefaultTimeoutStopSec=10s' "$f"
    # CachyOS dropped DefaultTimeoutStartSec: slow devices then failed to start (their issue 235)
    ! grep -q 'TimeoutStartSec' "$f" || false
  done
}

wifi_country() { # <zone> → what the script did
  z=$(mktemp -d); mkdir -p "$z/zoneinfo/Europe" "$z/bin"
  printf 'ES\t+4024-00341\tEurope/Madrid\nUS\t+340308-1181434\tAmerica/Los_Angeles\nPR\t+182806-0660622\tAmerica/Puerto_Rico\n' > "$z/zoneinfo/zone.tab"
  printf 'L America/Los_Angeles US/Pacific\n' > "$z/zoneinfo/tzdata.zi"
  ln -s "$z/zoneinfo/$1" "$z/localtime"
  printf '#!/bin/sh\necho "iw $*" >> "%s/calls"\n' "$z" > "$z/bin/iw"; chmod +x "$z/bin/iw"
  PATH="$z/bin:$PATH" RONINOS_LOCALTIME="$z/localtime" RONINOS_ZONEINFO="$z/zoneinfo" "$X/usr/lib/roninos/wifi-country" >/dev/null 2>&1; echo "rc=$?"
  cat "$z/calls" 2>/dev/null || true
}

@test "WiFi uses the channels allowed where the PC is: the country comes from the time zone, and follows it" {
  dpkg-deb -f "$deb" Depends | grep -qw iw
  [ "$(wifi_country Europe/Madrid)" = "$(printf 'rc=0\niw reg set ES')" ]
  [ "$(wifi_country America/Puerto_Rico)" = "$(printf 'rc=0\niw reg set PR')" ]
  [ "$(wifi_country US/Pacific)" = "$(printf 'rc=0\niw reg set US')" ]      # an old alias
  [ "$(wifi_country Etc/UTC)" = "rc=0" ]                                    # no country: nothing set
  [ "$(wifi_country Nowhere/Atlantis)" = "rc=0" ]                           # unknown: nothing set, no failure
  # when a WiFi card appears and whenever the time zone changes
  grep -q 'SUBSYSTEM=="ieee80211", ACTION=="add".*SYSTEMD_WANTS}+="roninos-wifi-country.service"' "$X/usr/lib/udev/rules.d/85-roninos-wifi-country.rules"
  # a timer on time zone changes: timedatectl renames a new link over /etc/localtime, which a path
  # unit watching the old link's target misses (review 17 Dec)
  grep -qx 'OnTimezoneChange=yes' "$X/usr/lib/systemd/system/roninos-wifi-country.timer"
  dpkg-deb -e "$deb" "$X/ctl"; grep -q 'roninos-wifi-country.timer' "$X/ctl/postinst"
}

@test "btrfs gives back unused space on its own, so it never says the disk is full while it is not" {
  f="$X/usr/lib/tmpfiles.d/roninos-btrfs-reclaim.conf"
  grep -qx 'w /sys/fs/btrfs/\*/allocation/data/dynamic_reclaim - - - - 1' "$f"
  grep -qx 'w /sys/fs/btrfs/\*/allocation/data/periodic_reclaim - - - - 1' "$f"
}

@test "editors, Steam and Electron apps can watch all their files: inotify limits raised" {
  [ "$(val fs.inotify.max_user_instances)" = 8192 ]
  # the kernel's own default grows with RAM up to 1048576: never lower than that (review 17 Dec)
  [ "$(val fs.inotify.max_user_watches)" = 1048576 ]
}

@test "MediaTek MT7921/MT7922 WiFi (many AMD laptops) does not drop: its link power saving is off" {
  grep -qx 'options mt7921e disable_aspm=Y' "$X/usr/lib/modprobe.d/roninos-mt7921.conf"
}

@test "emulators can lock the memory they need (RPCS3) and read a PlayStation controller's motion sensors" {
  grep -qx 'DefaultLimitMEMLOCK=2147484K' "$X/usr/lib/systemd/system.conf.d/10-roninos-limits.conf"
  grep -qx '\* hard memlock 2147484' "$X/etc/security/limits.d/roninos-memlock.conf"
  grep -qx '\* soft memlock 2147484' "$X/etc/security/limits.d/roninos-memlock.conf"
  f="$X/usr/lib/udev/rules.d/70-roninos-motion-sensors.rules"   # before 73-seat-late, which applies uaccess
  grep -q 'SUBSYSTEM=="input", KERNEL=="event\*", ATTRS{name}=="\*Motion Sensors", TAG+="uaccess"' "$f"
  command -v udevadm >/dev/null || apt-get install -y -qq --no-install-recommends udev >/dev/null
  udevadm verify "$f"
}

hdmi_awake() { # <chassis type> → whether the setting is on after the helper ran
  h=$(mktemp -d); echo "$1" > "$h/chassis"
  RONINOS_CHASSIS="$h/chassis" RONINOS_WIREPLUMBER_DIR="$h/wp" RONINOS_HDMI_CONF="$X/usr/share/roninos/wireplumber/51-roninos-hdmi-awake.conf" \
    "$X/usr/lib/roninos/hdmi-audio-awake"
  [ -L "$h/wp/51-roninos-hdmi-awake.conf" ] && echo on || echo off
}

@test "a TV or receiver on HDMI plays the first second of every sound: HDMI outputs stay awake, on desktops only" {
  c="$X/usr/share/roninos/wireplumber/51-roninos-hdmi-awake.conf"
  grep -q 'node.name = "~alsa_output.\*hdmi\*"' "$c"
  grep -q 'session.suspend-timeout-seconds = 0' "$c"
  ! grep -q 'alsa_input' "$c" || false
  [ "$(hdmi_awake 3)" = on ]       # desktop
  [ "$(hdmi_awake 35)" = on ]      # mini PC
  # laptops: Nvidia's HDMI audio kept awake keeps the Nvidia GPU awake (CachyOS b1d7790)
  [ "$(hdmi_awake 10)" = off ]
  [ "$(hdmi_awake 9)" = off ]
  [ "$(hdmi_awake 31)" = off ]
  # a laptop that had it (a disk moved from a desktop) loses it
  h=$(mktemp -d); mkdir -p "$h/wp"; ln -s /x "$h/wp/51-roninos-hdmi-awake.conf"; echo 10 > "$h/chassis"
  RONINOS_CHASSIS="$h/chassis" RONINOS_WIREPLUMBER_DIR="$h/wp" "$X/usr/lib/roninos/hdmi-audio-awake"
  [ ! -e "$h/wp/51-roninos-hdmi-awake.conf" ]
  [ ! -L "$h/wp/51-roninos-hdmi-awake.conf" ]
  grep -q 'Before=.*greetd.service' "$X/usr/lib/systemd/system/roninos-hdmi-audio.service"
  grep -q 'wireplumber.conf.d/51-roninos-hdmi-awake.conf' packages/roninos-tuning/debian/postrm   # removed with the package
}

@test "a program earlyoom closes is told on the desktop, not just gone: its notice reaches the session (audit 18 Dec)" {
  # -n: earlyoom sends net.nuetzlich.SystemNotifications.Notify on the system bus (what Debian's
  # unit allows: dbus-send, no access to the session); a user service shows it (systembus-notify is
  # not in Debian)
  args=$(sed -n 's|^ExecStart=/usr/bin/earlyoom ||p' "$X/usr/lib/systemd/system/earlyoom.service.d/10-roninos.conf")
  grep -qE '(^| )-n( |$)' <<<"$args"
  dpkg-deb -f "$deb" Depends | grep -qw dbus-bin
  dpkg-deb -f "$deb" Depends | grep -qw libnotify-bin
  u="$X/usr/lib/systemd/user/roninos-oom-notice.service"
  grep -qx 'ExecStart=/usr/lib/roninos/oom-notice' "$u"
  grep -qx 'Restart=always' "$u"   # dbus-monitor ends with the system bus, and the script with it (review 18 Dec)
  [ -L "$X/usr/lib/systemd/user/graphical-session.target.wants/roninos-oom-notice.service" ]
  # the real signal, on a real system bus, sent by another user as earlyoom's sandbox does
  apt-get update -qq; apt-get install -y -qq --no-install-recommends dbus-daemon dbus-bin dbus-system-bus-common >/dev/null
  W=$(mktemp -d); chmod 755 "$W"; mkdir -p /run/dbus "$W/bin"
  # its own descriptors closed: bats waits for every process holding its output
  [ -S /run/dbus/system_bus_socket ] || dbus-daemon --system --fork --print-pid > "$W/dbus.pid" 2>/dev/null 3>&- 4>&-
  printf '#!/bin/sh\necho "$*" >> %s/notes\n' "$W" > "$W/bin/notify-send"; chmod 755 "$W/bin" "$W/bin/notify-send"
  touch "$W/notes"; chmod 666 "$W/notes"
  su nobody -s /bin/sh -c "PATH=$W/bin:\$PATH timeout 6 $X/usr/lib/roninos/oom-notice" 3>&- 4>&- &
  sleep 2
  su nobody -s /bin/sh -c 'dbus-send --system / net.nuetzlich.SystemNotifications.Notify string:earlyoom "string:Low memory! Killing process 1234 firefox-esr"'
  # a program's name is any text: the notification's markup is escaped (audit 18 Dec)
  su nobody -s /bin/sh -c 'dbus-send --system / net.nuetzlich.SystemNotifications.Notify string:earlyoom "string:Low memory! Killing process 99 <b>x&y</b>"'
  wait || true
  [ ! -s "$W/dbus.pid" ] || kill "$(cat "$W/dbus.pid")" 2>/dev/null || true
  cat "$W/notes"
  [ "$(sed -n 1p "$W/notes")" = "-u critical -a RoninOS Memory was full RoninOS closed firefox-esr so the PC would not freeze." ]
  [ "$(sed -n 2p "$W/notes")" = "-u critical -a RoninOS Memory was full RoninOS closed &lt;b&gt;x&amp;y&lt;/b&gt; so the PC would not freeze." ]
}

# a fake firmware: efibootmgr prints $W/entries (and $W/order as BootOrder); -c adds an entry unless
# $W/refuse exists and puts it first in the order, as the real one; -o sets the order. This PC is
# $W/dmi/product_uuid; boot_seen records that RoninOS's entry was seen on it (first or later in the order).
boot_rig() {
  W=$(mktemp -d); mkdir -p "$W/bin" "$W/esp/EFI/RoninOS" "$W/efi" "$W/state" "$W/dmi"; touch "$W/esp/EFI/RoninOS/shimx64.efi" "$W/entries" "$W/order"
  echo 4c4c4544-0000-1111-2222-b1c04f4e3232 > "$W/dmi/product_uuid"
  cat > "$W/bin/efibootmgr" <<'EOS'
#!/bin/bash
echo "$*" >> "$W/calls"
case " $* " in
  *" -c "*) [ ! -e "$W/refuse" ] || exit 5
            [ ! -e "$W/drop" ] || exit 0     # takes it, and has lost it again by the next start
            printf 'Boot0009* RoninOS\tHD(1,GPT,%s,0x800,0x100000)/File(\\EFI\\RONINOS\\SHIMX64.EFI)\n' 0f2b8c1e-aaaa-4bbb-8ccc-123456789abc >> "$W/entries"
            o=$(cat "$W/order"); echo "0009${o:+,$o}" > "$W/order" ;;
  *" -o "*) shift $(( $# - 1 )); echo "$1" > "$W/order" ;;
  *) [ ! -s "$W/order" ] || echo "BootOrder: $(cat "$W/order")"; cat "$W/entries" 2>/dev/null ;;
esac
EOS
  chmod +x "$W/bin/efibootmgr"; export W
  export PATH="$W/bin:$PATH" RONINOS_ESP="$W/esp" RONINOS_EFI_DIR="$W/efi" RONINOS_STATE="$W/state" RONINOS_DMI="$W/dmi" \
    RONINOS_ESP_PART="sdb 1 0F2B8C1E-AAAA-4BBB-8CCC-123456789ABC"
  boot_seen first
}
boot_seen() { echo "$(cat "$W/dmi/product_uuid") $1" > "$W/state/boot-entry-seen"; }
check_entry() { "$X/usr/lib/roninos/boot-entry"; }

@test "a firmware that lost RoninOS's boot entry gets it back at the next start (owner's PC, 18 Dec)" {
  boot_rig
  printf 'Boot0000* Kubuntu\tHD(1,GPT,11111111-2222-4333-8444-555555555555,0x800,0x100000)/File(\\EFI\\ubuntu\\shimx64.efi)\n' > "$W/entries"
  run check_entry
  [ "$status" -eq 0 ]
  grep -qx -- '-q -c -d /dev/sdb -p 1 -L RoninOS -l \\EFI\\RoninOS\\shimx64.efi' "$W/calls"
  # there now: the next start changes nothing
  : > "$W/calls"; run check_entry
  [ "$status" -eq 0 ]; ! grep -q -- ' -c ' "$W/calls" || false
}

@test "the EFI partition mounted on demand (x-systemd.automount, as installed) is found: findmnt lists autofs first" {
  boot_rig; unset RONINOS_ESP_PART
  printf 'Boot0000* Kubuntu\tHD(1,GPT,11111111-2222-4333-8444-555555555555,0x800,0x100000)/File(\\EFI\\ubuntu\\shimx64.efi)\n' > "$W/entries"
  # what findmnt prints for a mounted automount point (checked on a real one, 19 Dec)
  printf '#!/bin/sh\nprintf "systemd-1\\n/dev/sdb1\\n"\n' > "$W/bin/findmnt"
  cat > "$W/bin/lsblk" <<'EOS'
#!/bin/bash
[ "${!#}" = /dev/sdb1 ] || exit 32
case "$2" in PKNAME) echo sdb ;; PARTN) echo 1 ;; PARTUUID) echo 0f2b8c1e-aaaa-4bbb-8ccc-123456789abc ;; esac
EOS
  chmod +x "$W/bin/findmnt" "$W/bin/lsblk"
  run check_entry
  [ "$status" -eq 0 ]
  grep -qx -- '-q -c -d /dev/sdb -p 1 -L RoninOS -l \\EFI\\RoninOS\\shimx64.efi' "$W/calls"
}

@test "an entry that is there (any name, any letter case) is left alone; another disk's RoninOS does not count" {
  boot_rig
  printf 'Boot0003* My Linux\tHD(1,GPT,0f2b8c1e-aaaa-4bbb-8ccc-123456789abc,0x800,0x100000)/\\EFI\\RONINOS\\SHIMX64.EFI\n' > "$W/entries"
  run check_entry; [ "$status" -eq 0 ]; ! grep -q -- '-c' "$W/calls" || false
  printf 'Boot0003* RoninOS\tHD(1,GPT,99999999-2222-4333-8444-555555555555,0x800,0x100000)/File(\\EFI\\RoninOS\\shimx64.efi)\n' > "$W/entries"
  : > "$W/calls"; run check_entry; [ "$status" -eq 0 ]; grep -q -- '-c' "$W/calls"
}

@test "a firmware that refuses the entry is asked once, never at every start; RoninOS starts from the default path" {
  boot_rig; touch "$W/refuse"
  run check_entry; [ "$status" -eq 0 ]; grep -q -- '-c' "$W/calls"
  : > "$W/calls"; run check_entry; [ "$status" -eq 0 ]; [ ! -s "$W/calls" ]
}

@test "a firmware that takes the entry and drops it again is written to once more at most, never at every start (review 20 Dec)" {
  boot_rig; touch "$W/drop"
  run check_entry; [ "$status" -eq 0 ]; grep -q -- '-c' "$W/calls"
  # gone again at the next start: the firmware does not keep it; RoninOS starts from the default path
  : > "$W/calls"; run check_entry; [ "$status" -eq 0 ]
  ! grep -q -- '-c' "$W/calls" || false
  : > "$W/calls"; run check_entry; [ "$status" -eq 0 ]; [ ! -s "$W/calls" ]
  # never for good (second review 20 Dec: a firmware that lost it after two hangs in a row, or a
  # RoninOS started from another system's boot menu, was left without it): asked again a week later
  rm "$W/drop"; touch -d '8 days ago' "$W/state/boot-entry-refused"
  : > "$W/calls"; run check_entry; [ "$status" -eq 0 ]; grep -q -- '-c' "$W/calls"
  # a firmware that keeps it: lost once later (a hang), it is made again
  boot_rig
  run check_entry; [ "$status" -eq 0 ]; grep -q -- '-c' "$W/calls"
  : > "$W/calls"; run check_entry; [ "$status" -eq 0 ]; ! grep -q -- '-c' "$W/calls" || false
  : > "$W/entries"; : > "$W/calls"; run check_entry; [ "$status" -eq 0 ]; grep -q -- '-c' "$W/calls"
}

@test "an external disk started on another PC writes nothing to that PC's firmware (audit 20 Dec)" {
  # the entry is made again only on a PC whose firmware had it: RoninOS on a USB disk, started on a
  # friend's PC from its boot menu, wrote an entry into every PC it started on
  boot_rig
  printf 'Boot0000* Windows Boot Manager\tHD(1,GPT,11111111-2222-4333-8444-555555555555,0x800,0x100000)/File(\\EFI\\Microsoft\\Boot\\bootmgfw.efi)\n' > "$W/entries"
  echo 03000200-0400-0500-0006-000700080009 > "$W/dmi/product_uuid"
  run check_entry; [ "$status" -eq 0 ]
  ! grep -q -- ' -c ' "$W/calls" || false
  ! grep -q -- ' -o ' "$W/calls" || false
}

@test "the installer records the PC it installed on: an entry the firmware refused or lost before the first start is still made again (audit 20 Dec)" {
  # only PCs seen with the entry got it back: one whose firmware refused it at the install, or lost it
  # before the first start, was never recorded, and RoninOS stopped asking it (before: once a week)
  boot_rig; rm "$W/state/boot-entry-seen"
  run "$X/usr/lib/roninos/boot-entry" --record first; [ "$status" -eq 0 ]
  [ "$(cat "$W/state/boot-entry-seen")" = "$(cat "$W/dmi/product_uuid") first" ]
  ! grep -q . "$W/calls" 2>/dev/null || false          # recording writes nothing to the firmware
  run check_entry; [ "$status" -eq 0 ]
  grep -q -- ' -c ' "$W/calls"
  # recorded once: a second record keeps one line
  "$X/usr/lib/roninos/boot-entry" --record first
  [ "$(wc -l < "$W/state/boot-entry-seen")" -eq 1 ]
}

@test "boards that all share one placeholder UUID are told apart by their serial number (review 20 Dec)" {
  # 03000200-0400-0500-0006-000700080009 and the like are on many boards: two PCs with it looked
  # like one, so an external disk wrote its entry into the second one too
  boot_rig; rm "$W/state/boot-entry-seen"
  ronin='Boot0003* RoninOS\tHD(1,GPT,0f2b8c1e-aaaa-4bbb-8ccc-123456789abc,0x800,0x100000)/File(\\EFI\\RONINOS\\SHIMX64.EFI)\n'
  echo 03000200-0400-0500-0006-000700080009 > "$W/dmi/product_uuid"; echo "Default string" > "$W/dmi/board_name"
  echo SERIAL-A > "$W/dmi/board_serial"
  printf "$ronin" > "$W/entries"; echo 0003 > "$W/order"
  run check_entry; [ "$status" -eq 0 ]      # seen on PC A
  [ -s "$W/state/boot-entry-seen" ]
  echo SERIAL-B > "$W/dmi/board_serial"; : > "$W/entries"; : > "$W/order"; : > "$W/calls"
  run check_entry; [ "$status" -eq 0 ]      # PC B, never had it: nothing written
  ! grep -q -- ' -c ' "$W/calls" || false
  echo SERIAL-A > "$W/dmi/board_serial"
  run check_entry; [ "$status" -eq 0 ]      # PC A lost it: made again
  grep -q -- ' -c ' "$W/calls"
}

@test "the entry comes back where it was in the boot order: first only if it was first (audit 20 Dec)" {
  # made again, it was always put first, even on a PC where it had been moved down on purpose
  boot_rig; rm "$W/state/boot-entry-seen"
  ronin='Boot0003* RoninOS\tHD(1,GPT,0f2b8c1e-aaaa-4bbb-8ccc-123456789abc,0x800,0x100000)/File(\\EFI\\RONINOS\\SHIMX64.EFI)\n'
  kub='Boot0000* Kubuntu\tHD(1,GPT,11111111-2222-4333-8444-555555555555,0x800,0x100000)/File(\\EFI\\ubuntu\\shimx64.efi)\n'
  # seen second in the order: recorded so
  printf "$kub$ronin" > "$W/entries"; echo 0000,0003 > "$W/order"
  run check_entry; [ "$status" -eq 0 ]
  grep -q ' later$' "$W/state/boot-entry-seen"
  # lost: made again, and put back after the others
  printf "$kub" > "$W/entries"; echo 0000 > "$W/order"; : > "$W/calls"
  run check_entry; [ "$status" -eq 0 ]
  grep -q -- ' -c ' "$W/calls"
  [ "$(cat "$W/order")" = 0000,0009 ]
  # seen first: made again first
  printf "$ronin$kub" > "$W/entries"; echo 0003,0000 > "$W/order"
  run check_entry; [ "$status" -eq 0 ]
  grep -q ' first$' "$W/state/boot-entry-seen"
  printf "$kub" > "$W/entries"; echo 0000 > "$W/order"; : > "$W/calls"
  run check_entry; [ "$status" -eq 0 ]
  [ "$(cat "$W/order")" = 0009,0000 ]
  ! grep -q -- ' -o ' "$W/calls" || false
}

@test "the boot entry check does nothing without UEFI, without RoninOS's boot loader, or on the USB stick" {
  boot_rig; rmdir "$W/efi"
  run check_entry; [ "$status" -eq 0 ]; [ ! -e "$W/calls" ]
  boot_rig; rm "$W/esp/EFI/RoninOS/shimx64.efi"
  run check_entry; [ "$status" -eq 0 ]; [ ! -e "$W/calls" ]
  u="$X/usr/lib/systemd/system/roninos-boot-entry.service"
  grep -qx 'ConditionKernelCommandLine=!boot=live' "$u"
  grep -qx 'ExecStart=/usr/lib/roninos/boot-entry' "$u"
  dpkg-deb -e "$deb" "$W/ctl"; grep -q 'roninos-boot-entry.service' "$W/ctl/postinst"
  dpkg-deb -f "$deb" Depends | tr ',' '\n' | grep -qx ' *efibootmgr'
}

@test "what Debian's own kernel carried as patches stays with RoninOS's kernel (21 Dec)" {
  # WiFi regions: Debian's default database is signed with Debian's key, which only Debian's kernel
  # knows; RoninOS's (kernel.org's keys) would refuse it and keep every card to the worldwide minimum
  apt-get update -qq
  apt-get install -y -qq --no-install-recommends "$deb" >/dev/null
  [ "$(readlink -f /lib/firmware/regulatory.db)" = /usr/lib/firmware/regulatory.db-upstream ]
  [ "$(readlink -f /lib/firmware/regulatory.db.p7s)" = /usr/lib/firmware/regulatory.db.p7s-upstream ]
  # links in shared folders cannot be used against another user's files, and ping works without root
  dpkg -s linux-sysctl-defaults | grep -qx 'Status: install ok installed'
  grep -qx 'fs.protected_symlinks = 1' /usr/lib/sysctl.d/50-default.conf
  # sockets no desktop uses, with a record of security holes, are not loaded because a program asks
  # (RDS, 802.15.4); the PC speaker does not appear as a sound card; and two drivers that name far more
  # hardware than they serve stay out (fjes would load on nearly every PC)
  c=$(modprobe --showconfig 2>/dev/null || cat /usr/lib/modprobe.d/*.conf)
  for l in 'alias net[-_]pf[-_]21 off' 'alias net[-_]pf[-_]36 off' 'blacklist snd[-_]pcsp' 'blacklist fjes' 'blacklist viafb'; do
    grep -qxE "$l" <<<"$c" || { echo "missing: $l"; return 1; }
  done
}

@test "with RAM full the desktop keeps its memory: 1 GB, an eighth of it on smaller PCs (owner 23 Dec)" {
  W=$(mktemp -d); s="$X/usr/lib/systemd/system-generators/roninos-desktop-memory"; u="$X/usr/lib/systemd/user-generators/roninos-desktop-memory"
  gen() { rm -rf "$W/o"; mkdir "$W/o"; echo "MemTotal:       $2 kB" > "$W/mem"; RONINOS_MEMINFO="$W/mem" "$1" "$W/o" "$W/o" "$W/o"; }
  gen "$s" 32700000
  # a floor counts only if every group above has it, up to the login session's and the user's own
  for g in user@.service session-.scope; do
    grep -qx 'MemoryMin=1048576K' "$W/o/$g.d/20-roninos-desktop-memory.conf"
  done
  # those above both have it for the two (review 23 Dec: Hyprland was left with part of its own)
  for g in user.slice user-.slice; do
    grep -qx 'MemoryMin=2097152K' "$W/o/$g.d/20-roninos-desktop-memory.conf"
  done
  grep -qx '\[Service\]' "$W/o/user@.service.d/20-roninos-desktop-memory.conf"
  grep -qx '\[Scope\]' "$W/o/session-.scope.d/20-roninos-desktop-memory.conf"
  [ ! -e "$W/o/session.slice.d" ]
  gen "$u" 32700000
  # the shell before the apps D-Bus opens inside the same group
  grep -qx 'MemoryMin=1048576K' "$W/o/dms.service.d/20-roninos-desktop-memory.conf"
  grep -qx '\[Service\]' "$W/o/dms.service.d/20-roninos-desktop-memory.conf"
  [ ! -e "$W/o/dbus.service.d" ]
  [ ! -e "$W/o/user.slice.d" ]
  grep -qx '\[Slice\]' "$W/o/session.slice.d/20-roninos-desktop-memory.conf"
  gen "$u" 4000000
  grep -qx 'MemoryMin=500000K' "$W/o/session.slice.d/20-roninos-desktop-memory.conf"
  # it never gets in the way of the start
  rm -rf "$W/o"; mkdir "$W/o"
  RONINOS_MEMINFO="$W/none" "$s" "$W/o" "$W/o" "$W/o"
  [ -z "$(ls "$W/o")" ]
}
