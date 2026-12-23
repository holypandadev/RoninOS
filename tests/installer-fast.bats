#!/usr/bin/env bats
# A fast install (owner 23 Dec: 2:19 was too long): the stick checked and read ahead, the installed
# system ready-made on it. The ready-made system itself is checked in iso.bats and in the VM.

setup() {
  B="$BATS_TEST_DIRNAME/../packages/roninos-installer/backend"
  M=$(mktemp -d); mkdir -p "$M/live" "$M/roninos"
  head -c 9000000 /dev/urandom > "$M/live/filesystem.squashfs"
  for f in open nvidia; do head -c 5000000 /dev/urandom > "$M/roninos/$f.sfs"; echo boot/x > "$M/roninos/$f.exclude"; echo "$f+" > "$M/roninos/$f.initrd"; done
  echo shared > "$M/roninos/initrd.img-7.3"
  sums
  export RONINOS_LIVE_MEDIUM="$M" RONINOS_CHECK_STATE="$M/state" RONINOS_NVIDIA_FLAVOUR=nvidia
  printf 'MemTotal: 32000000 kB\nMemAvailable: 28000000 kB\n' > "$M/mem"; export RONINOS_MEMINFO="$M/mem"
}
teardown() { rm -rf "$M"; }
sums() { (cd "$M" && find ./live ./roninos -type f | sort | xargs sha256sum > sha256sum.txt); }

@test "a good stick passes the check, with its progress, and is not read twice" {
  run "$B/roninos-install-check"
  echo "$output"; [ "$status" -eq 0 ]
  grep -qx 'CHECK 100' <<<"$output"
  grep -q 'kept in memory' <<<"$output"
  # the install asks again: nothing left to read
  run "$B/roninos-install-check"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "only the files this PC will use are read: another driver's damage does not stop it" {
  printf x >> "$M/roninos/open.sfs"
  run "$B/roninos-install-check"
  [ "$status" -eq 0 ]
  RONINOS_NVIDIA_FLAVOUR='' run "$B/roninos-install-check"
  [ "$status" -eq 1 ]
  grep -q 'roninos/open.sfs is damaged' <<<"$output"
}

@test "a damaged stick is found, said each time, and good again once it is" {
  cp "$M/live/filesystem.squashfs" "$M/copy"
  printf '\001' | dd of="$M/live/filesystem.squashfs" bs=1 seek=4500000 conv=notrunc 2>/dev/null
  for i in 1 2; do
    run "$B/roninos-install-check"
    [ "$status" -eq 1 ]
    grep -q 'live/filesystem.squashfs is damaged' <<<"$output"
  done
  cat "$M/copy" > "$M/live/filesystem.squashfs"
  run "$B/roninos-install-check"
  [ "$status" -eq 0 ]
}

@test "a file on the stick's list that is gone, or no list at all, is a damaged stick" {
  rm "$M/roninos/nvidia.sfs"
  run "$B/roninos-install-check"
  [ "$status" -eq 1 ]
  rm "$M/sha256sum.txt"
  run "$B/roninos-install-check"
  [ "$status" -eq 1 ]
}

@test "a stick without ready-made systems is checked all the same: the install goes step by step" {
  rm -rf "$M/roninos"; sums
  run "$B/roninos-install-check"
  [ "$status" -eq 0 ]
}

@test "with little memory the stick is checked but not kept in it" {
  printf 'MemTotal: 4000000 kB\nMemAvailable: 1900000 kB\n' > "$M/mem"
  run "$B/roninos-install-check"
  [ "$status" -eq 0 ]
  grep -q 'not kept in memory' <<<"$output"
}

@test "a check already running is waited for, with its progress shown, and its result used" {
  mkdir -p "$M/state"; echo 37 > "$M/state/percent"
  exec 8>"$M/state/lock"; flock 8
  "$B/roninos-install-check" > "$M/out" 2>&1 8>&- &
  p=$!
  for i in $(seq 50); do grep -q 'CHECK 37' "$M/out" && break; sleep 0.1; done
  grep -qx 'CHECK 37' "$M/out"
  kill -0 $p
  [ ! -e "$M/state/good" ]
  exec 8>&-
  wait $p
  grep -qx 'CHECK 100' "$M/out"
}

@test "the install checks the stick before it touches the disk, and says a damaged one changed nothing" {
  f="$B/roninos-install"
  c=$(grep -n '"$(dirname "$0")/roninos-install-check"' "$f" | cut -d: -f1)
  [ -n "$c" ]
  for w in 'swap_on_disk |' 'umount -q "$m"' 'wipefs -a "$disk"' 'ntfsresize --force'; do
    n=$(grep -nF -- "$w" "$f" | head -n 1 | cut -d: -f1)
    [ -n "$n" ]
    [ "$c" -lt "$n" ] || { echo "$w is before the check"; false; }
  done
  grep -q 'fail "The USB stick is damaged:.*Nothing on this PC was changed' "$f"
}

# The install's own lines up to the check, run as it runs them: set -E and its ERR trap included.
ask_check() {   # <roninos-install-check to use>
  mkdir -p "$M/b"; ln -sf "$1" "$M/b/roninos-install-check"
  { echo 'set -Eeuo pipefail; READY_DIR=$LIVE_MEDIUM/roninos; exec 3>&1 >>"$LOG" 2>&1'
    sed -n '/^say() /,/^trap .fail .*ERR$/p' "$B/roninos-install"
    sed -n '/^# ---- the stick: checked/,/^# the ready-made difference/p' "$B/roninos-install"
    echo 'say "goes on, $flavour"'; } > "$M/part"
  grep -q 'roninos-install-check' "$M/part"; grep -q '^trap ' "$M/part"
  LOG="$M/log" LIVE_MEDIUM="$M" run bash -c "$(cat "$M/part")" "$M/b/roninos-install"
  echo "$output"; cat "$M/log"
}

@test "what the person is told about the stick is true: good goes on, damaged says so, once (review 23 Dec)" {
  # set -E gave the check's own subshell the ERR trap: a damaged stick was "could not be checked", so
  # the person tried again and again with the same one
  ask_check "$B/roninos-install-check"
  [ "$status" -eq 0 ]
  grep -qx 'goes on, nvidia' <<<"$output"
  [ "$(grep -c FAILED <<<"$output" || true)" = 0 ]

  rm -rf "$M/state"
  printf '\001' | dd of="$M/live/filesystem.squashfs" bs=1 seek=4500000 conv=notrunc 2>/dev/null
  ask_check "$B/roninos-install-check"
  [ "$status" -eq 1 ]
  [ "$(grep -c FAILED <<<"$output")" = 1 ]
  grep -q '^FAILED The USB stick is damaged' <<<"$output"

  printf '#!/bin/sh\nexit 2\n' > "$M/cannot"; chmod +x "$M/cannot"
  ask_check "$M/cannot"
  [ "$status" -eq 1 ]
  [ "$(grep -c FAILED <<<"$output")" = 1 ]
  grep -q '^FAILED The USB stick could not be checked' <<<"$output"
}

@test "only the chosen disk's swap is turned off: the live system's in memory stays (a PC with little of it needs it)" {
  f="$B/roninos-install"
  ! grep -qE '^[^#]*swapoff -a' "$f" || false
  fake=$(mktemp -d)
  printf '#!/bin/sh\nprintf "/dev/sda\\n/dev/sda1\\n/dev/sda2\\n/dev/dm-0\\n"\n' > "$fake/lsblk"
  printf '#!/bin/sh\ncase "$*" in *"/mnt/a b/swapfile") echo "/dev/sda2[/@swap]" ;; *) echo /dev/sdb1 ;; esac\n' > "$fake/findmnt"
  chmod +x "$fake"/*
  printf 'Filename Type Size Used Priority\n/dev/zram0 partition 1 0 100\n/dev/sda1 partition 1 0 -2\n/dev/sdb3 partition 1 0 -3\n/dev/dm-0 partition 1 0 -4\n/mnt/a\\040b/swapfile file 1 0 -5\n/other/swapfile file 1 0 -6\n' > "$fake/swaps"
  fn=$(sed -n '/^swap_on_disk() {/,/^}/p' "$f")
  [ -n "$fn" ]
  run env PATH="$fake:$PATH" RONINOS_SWAPS="$fake/swaps" bash -c "set -Eeuo pipefail; disk=/dev/sda; $fn"$'\nswap_on_disk'
  echo "$output"; [ "$status" -eq 0 ]
  [ "$output" = "$(printf '/dev/sda1\n/dev/dm-0\n/mnt/a b/swapfile')" ]
}

@test "a swap file that cannot be found any more does not stop the install, nor say it failed" {
  f="$B/roninos-install"
  printf 'Filename Type Size Used Priority\n/gone/x/swapfile file 1 0 -1\n/dev/sda1 partition 1 0 -2\n' > "$M/swaps"
  mkdir "$M/bin"
  printf '#!/bin/sh\nexit 1\n' > "$M/bin/findmnt"; printf '#!/bin/sh\necho /dev/sda1\n' > "$M/bin/lsblk"; chmod +x "$M/bin"/*
  fn=$(sed -n '/^swap_on_disk() {/,/^}/p' "$f")
  # as in the script: with its ERR trap, which functions and subshells inherit
  run env PATH="$M/bin:$PATH" RONINOS_SWAPS="$M/swaps" bash -c "set -Eeuo pipefail; trap 'echo FAILED; exit 1' ERR; disk=/dev/sda; $fn"$'\nswap_on_disk | cat; echo after'
  echo "$output"; [ "$status" -eq 0 ]
  [ "$output" = "$(printf '/dev/sda1\nafter')" ]
}

@test "the log says how long each step took" {
  fn=$(sed -n '/^t0=/,/^}/p' "$B/roninos-install")
  run bash -c "$fn"$'\nstep first; sleep 0.3; step second; step ""'
  echo "$output"
  [[ ${lines[0]} =~ ^---\ [0-9]+s\ first:\ took\ 0\.[3-9]\ s$ ]]
  [[ ${lines[1]} =~ ^---\ [0-9]+s\ second:\ took\ 0\.[0-9]\ s$ ]]
  [ "${#lines[@]}" -eq 2 ]
}

@test "what runs beside the install is waited for, its words logged, and its failure fails the install" {
  fn=$(sed -n '/^beside_names=/,/^together() {/p' "$B/roninos-install" | sed '$d'; sed -n '/^together() {/,/^}/p' "$B/roninos-install")
  run bash -c "set -Eeuo pipefail; trap 'echo FAILED; exit 1' ERR; $fn"$'\nbeside one sh -c "sleep 0.2; echo word"; together; echo after'
  echo "$output"; [ "$status" -eq 0 ]
  grep -qx word <<<"$output"
  grep -qx after <<<"$output"
  run bash -c "set -Eeuo pipefail; trap 'echo FAILED; exit 1' ERR; $fn"$'\nbeside one false; beside two true; together; echo after'
  echo "$output"; [ "$status" -eq 1 ]
  [ "$(grep -c FAILED <<<"$output")" -eq 1 ]
  ! grep -qx after <<<"$output" || false
}

@test "the ready-made system's files go outside /live, where live-boot would mount them" {
  h="$BATS_TEST_DIRNAME/../live/config/hooks/normal/0600-installed-system.hook.binary"
  grep -q 'installed-system.sh live/filesystem.squashfs .* roninos$' "$h"
  # and the log of the install goes with the installed system
  grep -q 'cat "$LOG" > "$T/var/log/roninos-install.log"' "$B/roninos-install"
}

@test "the ready-made system is used only when it is whole and on the stick's list; one that does not go in is cleared away" {
  f="$B/roninos-install"
  part=$(sed -n '/^ready=1$/,/^done$/p' "$f")
  [ -n "$part" ]
  try() { bash -c "set -Eeuo pipefail; flavour=$1 READY_DIR=$M/roninos LIVE_MEDIUM=$M; $part"$'\necho "ready=$ready"'; }
  [ "$(try nvidia)" = ready=1 ]
  [ "$(try nvidia-legacy)" = ready= ]
  sed -i '/nvidia.exclude/d' "$M/sha256sum.txt"
  [ "$(try nvidia)" = ready= ]
  : > "$M/roninos/open.exclude"; sums
  [ "$(try open)" = ready= ]
  # the copy: a difference that fails half way leaves nothing behind, and the live system goes in whole
  part=$(sed -n '/^copy() {/,/^\[ -n "\$ready" \] || copy/p' "$f" | grep -v '^progress 10')
  mkdir -p "$M/bin" "$M/T/var/log" "$M/T/home"
  printf '#!/bin/bash\nd=; while [ $# -gt 1 ]; do [ "$1" != -d ] || d=$2; shift; done\necho "$1" >> "$CALLS"; echo 50\ncase $1 in *nvidia.sfs) touch "$d/half" "$d/home/half"; exit 1 ;; esac\ntouch "$d/base"\n' > "$M/bin/unsquashfs"; chmod +x "$M/bin/unsquashfs"
  run env PATH="$M/bin:$PATH" CALLS="$M/calls" bash -c "set -Eeuo pipefail; progress() { :; }; ready=1 flavour=nvidia READY_DIR=$M/roninos SQUASHFS=$M/live/filesystem.squashfs T=$M/T; $part"
  echo "$output"; [ "$status" -eq 0 ]
  [ "$(sed 's|.*/||' "$M/calls" | tr '\n' ' ')" = "filesystem.squashfs nvidia.sfs filesystem.squashfs " ]
  [ -e "$M/T/base" ]
  [ ! -e "$M/T/half" ]
  [ ! -e "$M/T/home/half" ]
  # one that goes in has its initramfs, the driver's settings in front of the shared part
  sed -i 's/ exit 1 ;; esac/ ;; esac/' "$M/bin/unsquashfs"
  mkdir "$M/T/boot"
  env PATH="$M/bin:$PATH" CALLS="$M/calls2" bash -c "set -Eeuo pipefail; progress() { :; }; ready=1 flavour=nvidia READY_DIR=$M/roninos SQUASHFS=$M/live/filesystem.squashfs T=$M/T; $part"
  [ "$(wc -l < "$M/calls2")" -eq 2 ]
  [ "$(cat "$M/T/boot/initrd.img-7.3")" = "$(printf 'nvidia+\nshared')" ]
}

@test "the other systems are looked for once, and the boot menu gets that answer each time it asks" {
  f="$B/roninos-install"
  mkdir -p "$M/bin" "$M/T/tmp"
  printf '#!/bin/sh\necho "os $*" >> "$CALLS"; echo "/dev/sdb2:Ubuntu:Ubuntu:linux"; echo "/dev/sdc1@/EFI/Microsoft/Boot/bootmgfw.efi:Windows:Windows:efi"\n' > "$M/bin/os-prober"
  printf '#!/bin/sh\necho "boot $*" >> "$CALLS"; echo "$1:$1::/boot/vmlinuz::"\n' > "$M/bin/linux-boot-prober"
  chmod +x "$M/bin"/*
  find=$(sed -n '/^find_others() {/,/^}/p' "$f"); use=$(sed -n '/^known="\$T/,/^fi/p' "$f")
  [ -n "$find" ]
  [ -n "$use" ]
  others="$M/others"; mkdir "$others"
  export CALLS="$M/calls"
  PATH="$M/bin:$PATH" bash -c "set -Eeuo pipefail; others=$others T=$M/T; $find"$'\nfind_others\n'"$use"
  for i in 1 2 3; do
    run "$M/T/tmp/roninos-other-systems/os-prober"
    [ "${#lines[@]}" -eq 2 ]
    run "$M/T/tmp/roninos-other-systems/linux-boot-prober" /dev/sdb2
    [ "$output" = "/dev/sdb2:/dev/sdb2::/boot/vmlinuz::" ]
  done
  [ "$(cat "$M/calls" | tr '\n' ',')" = "os ,boot /dev/sdb2," ]
}
