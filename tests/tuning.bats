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
  grep -q 'KERNEL=="nvme\[0-9\]\*".*ATTR{queue/scheduler}="none"' "$r"
  grep -q 'ATTR{queue/rotational}=="0".*ATTR{queue/scheduler}="mq-deadline"' "$r"
  grep -q 'ATTR{queue/rotational}=="1".*ATTR{queue/scheduler}="bfq"' "$r"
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
