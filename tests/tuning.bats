#!/usr/bin/env bats
# roninos-tuning: the performance defaults RoninOS adopts from CachyOS, Bazzite and Nobara (list A).

setup_file() {
  export TUNE_OUT=$(mktemp -d)
  tools/build-package.sh packages/roninos-tuning --out "$TUNE_OUT" >&3 2>&1 || true
}
teardown_file() { rm -rf "$TUNE_OUT"; }
setup() { deb=$(ls "$TUNE_OUT"/roninos-tuning_*_all.deb); X=$(mktemp -d); dpkg-deb -x "$deb" "$X"; }
teardown() { rm -rf "$X"; }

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
  [ -n "$a" ] && [ "$a" -lt "$b" ]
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
  [ "$status" -ne 0 ] && [ "$status" -ne 124 ]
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
