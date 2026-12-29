#!/usr/bin/env bats
# A fast install (owner 23 Dec: 2:19 was too long): the stick checked and read ahead, the installed
# system ready-made on it. The ready-made system itself is checked in iso.bats and in the VM.

setup() {
  B="$BATS_TEST_DIRNAME/../packages/roninos-installer/backend"
  M=$(mktemp -d); mkdir -p "$M/live" "$M/roninos"
  head -c 9000000 /dev/urandom > "$M/live/base.squashfs"
  for f in nvidia nvidia-legacy; do head -c 5000000 /dev/urandom > "$M/roninos/$f.sfs"; echo boot/x > "$M/roninos/$f.gone"; echo "$f+" > "$M/roninos/$f.initrd"; done
  sums
  export RONINOS_LIVE_MEDIUM="$M" RONINOS_CHECK_STATE="$M/state" RONINOS_NVIDIA_FLAVOUR=nvidia
  printf 'MemTotal: 32000000 kB\nMemAvailable: 28000000 kB\n' > "$M/mem"; export RONINOS_MEMINFO="$M/mem"
}
teardown() { rm -rf "$M"; }
# as the ISO's build makes it (live/config/hooks/normal/0600-installed-system.hook.binary)
sums() { (cd "$M" && find ./live ./roninos -type f | sort | xargs b3sum > b3sum.txt); }
# Eight bytes, not one: the file is random, and one time in 256 the byte was already there, so nothing was damaged (29 Dec)
damage() { printf 'damaged!' | dd of="$M/live/base.squashfs" bs=1 seek=4500000 conv=notrunc 2>/dev/null; }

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
  printf x >> "$M/roninos/nvidia-legacy.sfs"
  run "$B/roninos-install-check"
  [ "$status" -eq 0 ]
  # without an Nvidia card, the system alone
  RONINOS_NVIDIA_FLAVOUR='' run "$B/roninos-install-check"
  [ "$status" -eq 0 ]
  RONINOS_NVIDIA_FLAVOUR=nvidia-legacy run "$B/roninos-install-check"
  [ "$status" -eq 1 ]
  grep -q 'roninos/nvidia-legacy.sfs is damaged' <<<"$output"
}

@test "a damaged stick is found, said each time, and good again once it is" {
  cp "$M/live/base.squashfs" "$M/copy"
  damage
  for i in 1 2; do
    run "$B/roninos-install-check"
    [ "$status" -eq 1 ]
    grep -q 'live/base.squashfs is damaged' <<<"$output"
  done
  cat "$M/copy" > "$M/live/base.squashfs"
  run "$B/roninos-install-check"
  [ "$status" -eq 0 ]
}

@test "a file on the stick's list that is gone, or no list at all, is a damaged stick" {
  rm "$M/roninos/nvidia.sfs"
  run "$B/roninos-install-check"
  [ "$status" -eq 1 ]
  # an empty list proves nothing
  sums; : > "$M/b3sum.txt"
  run "$B/roninos-install-check"
  [ "$status" -eq 1 ]
  rm "$M/b3sum.txt"
  run "$B/roninos-install-check"
  [ "$status" -eq 1 ]
}

@test "a check that could not be done is not taken for a damaged stick, nor for a good one (28 Dec)" {
  mkdir "$M/bin"
  # b3sum missing, stopped half way, or saying nothing: 2 is "could not be checked"
  RONINOS_B3SUM="$M/bin/none" run "$B/roninos-install-check"
  echo "$output"; [ "$status" -eq 2 ]
  for c in 'head -c 100000 >/dev/null; exit 1' 'cat >/dev/null; exit 1' 'cat >/dev/null'; do
    printf '#!/bin/sh\n%s\n' "$c" > "$M/bin/b3"; chmod +x "$M/bin/b3"
    RONINOS_B3SUM="$M/bin/b3" run "$B/roninos-install-check"
    echo "$c: $output"; [ "$status" -eq 2 ]
    ! grep -q 'is damaged' <<<"$output" || false
    [ ! -s "$M/state/good" ]
  done
}

@test "the sum is the one of the official BLAKE3 program, over the whole file" {
  # known sums, from the BLAKE3 authors' own test vectors: an empty file, and one 0 byte
  [ "$(printf '' | b3sum --no-names)" = af1349b9f5f9a1a6a0404dea36dcc9499bcb25c9adc112b7cc9a93cae41f3262 ]
  [ "$(printf '\0' | b3sum --no-names)" = 2d3adedff11b61f14c886e35afa036736dcd87a74d27b5c1510225d0f592e213 ]
  run "$B/roninos-install-check"
  [ "$status" -eq 0 ]
  # damage in the first bytes, in the last ones, and a file cut short
  cp "$M/live/base.squashfs" "$M/copy"
  for d in first last short; do
    rm -rf "$M/state"   # what it found good it does not read again
    cat "$M/copy" > "$M/live/base.squashfs"
    case $d in
      first) printf '\377\376' | dd of="$M/live/base.squashfs" bs=1 seek=0 conv=notrunc 2>/dev/null ;;
      last) printf '\377\376' | dd of="$M/live/base.squashfs" bs=1 seek=8999998 conv=notrunc 2>/dev/null ;;
      short) truncate -s 8999999 "$M/live/base.squashfs" ;;
    esac
    cmp -s "$M/copy" "$M/live/base.squashfs" && continue   # those very bytes: 1 in 65536
    run "$B/roninos-install-check"
    echo "$d: $output"; [ "$status" -eq 1 ]
  done
}

@test "the build, the check, the install, the ISO's tests and the VM's all go by the same list (28 Dec)" {
  # a test that gave the check another list would find the stick "damaged" for want of a list: green, and nothing tested
  R="$BATS_TEST_DIRNAME/.."
  for f in live/config/hooks/normal/0600-installed-system.hook.binary packages/roninos-installer/backend/roninos-install \
           packages/roninos-installer/backend/roninos-install-check tests/iso.bats tests/vm/install-test.py; do
    l=$(grep -v '^ *#' "$R/$f" | grep -oE '[a-z0-9]+sum\.txt' | sort -u | xargs)
    [ "$l" = b3sum.txt ] || { echo "$f: $l"; false; }
  done
}

@test "a stick without ready-made drivers is checked all the same: the install puts the driver in itself" {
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

@test "the check stops reading while something opens from the stick, and only for a few seconds (24 Dec)" {
  # 40 MB/s stick, 4 GB: with the check reading, the installer took 10 s of black screen to open again
  # with another keyboard; without, 3
  export RONINOS_CHECK_QUIET="$M/user*/quiet"; mkdir "$M/user1"; touch "$M/user1/quiet"
  "$B/roninos-install-check" > "$M/out" 2>&1 &
  p=$!
  sleep 1.5
  kill -0 $p
  [ ! -e "$M/state/good" ]
  # opened: it goes on at once
  rm "$M/user1/quiet"
  for i in $(seq 20); do [ -e "$M/state/good" ] && break; sleep 0.1; done
  [ -e "$M/state/good" ]
  wait $p
  # a file left behind, or a clock set back, never holds it
  for t in '1 minute ago' 'next year'; do
    rm -rf "$M/state"; touch -d "$t" "$M/user1/quiet"
    run timeout 5 "$B/roninos-install-check"
    [ "$status" -eq 0 ] || { echo "$t: $output"; false; }
  done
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
    sed -n '/^# ---- the stick: checked/,/^# the ready-made driver for this PC/p' "$B/roninos-install"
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
  damage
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

@test "the bar never goes back while the stick is checked: a check cut short, or for other files, starts its own from 0 (24 Dec)" {
  # the VM's went from 39 back to 0: the check in the background ended and the install's read what was left
  printf '#!/bin/sh\nfor n in 0 50 97 0 1 60 98 100; do echo "CHECK $n"; done\n' > "$M/again"; chmod +x "$M/again"
  ask_check "$M/again"
  [ "$status" -eq 0 ]
  p=$(grep -oE '^PROGRESS [0-9]+' <<<"$output" | cut -d' ' -f2)
  [ "$(tail -n 1 <<<"$p")" = 39 ]
  [ "$p" = "$(sort -n <<<"$p")" ]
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
  # one of them alone: the others go on
  run bash -c "set -Eeuo pipefail; trap 'echo FAILED; exit 1' ERR; $fn"$'\nbeside slow sh -c "sleep 1; echo slow"; beside quick echo quick; together quick; echo between; together; echo after'
  echo "$output"; [ "$status" -eq 0 ]
  [ "$(grep -xE 'quick|between|slow|after' <<<"$output" | tr '\n' ' ')" = "quick between slow after " ]
}

@test "the ready-made system's files go outside /live, where live-boot would mount them" {
  h="$BATS_TEST_DIRNAME/../live/config/hooks/normal/0600-installed-system.hook.binary"
  grep -q 'installed-system.sh live .* roninos$' "$h"
  # and the log of the install goes with the installed system
  grep -q 'cat "$LOG" > "$T/var/log/roninos-install.log"' "$B/roninos-install"
}

# The kernel can stop halfway when it moves the image's data (no room for the index): what is left mounts,
# passes "btrfs check" and is 500 MB bigger (24 Dec). shrink itself needs a real btrfs: the ISO's build runs it.
@test "an image the kernel stopped halfway is written again, and a loose one is shrunk again" {
  part=$(sed -n '/^make_image() {/,/^}/p' "$BATS_TEST_DIRNAME/../live/installed-system.sh")
  [ -n "$part" ]
  # try <what each shrink does: "x" stops halfway, a number is the MiB it leaves empty>...
  try() {
    rm -f "$M/calls" "$M/base.img" "$M/other.img"
    bash -c 'set -Eeuo pipefail; W=$1; part=$2; shift 2; does=("$@"); n=0; other=; empty=
      write_image() { echo write >> "$W/calls"; truncate -s 24G "$W/base.img"; }
      shrink() {
        local d=${does[n]:-x}; n=$((n + 1)); echo "shrink $2" >> "$W/calls"
        other=/dev/loop99; : > "$W/other.img"
        if [ "$d" = x ]; then return 1; fi
        empty=$d; other=; rm "$W/other.img"
      }
      declared() { echo $((3600 << 20)); }
      losetup() { echo "losetup $*" >> "$W/calls"; }
      drop() { :; }; btrfs() { :; }; loop_mount() { :; }; same() { :; }; umount() { :; }; where_it_is() { :; }
      eval "$part"; make_image; [ -z "$other" ]; [ ! -e "$W/other.img" ]' _ "$M" "$part" "$@"
  }
  run try 211
  echo "$output"; [ "$status" -eq 0 ]
  [ "$(tr '\n' ' ' < "$M/calls")" = "write shrink 32 " ]
  [ "$(stat -c %s "$M/base.img")" = $((3600 << 20)) ]
  run try x 330   # with more to spare, more is empty
  echo "$output"; [ "$status" -eq 0 ]
  [ "$(tr '\n' ' ' < "$M/calls")" = "write shrink 32 losetup -d /dev/loop99 write shrink 160 " ]
  run try 600 211
  echo "$output"; [ "$status" -eq 0 ]
  [ "$(tr '\n' ' ' < "$M/calls")" = "write shrink 32 shrink 32 " ]
  # stopped in the second turn: the first one's image is gone with it
  run try 600 x 211
  echo "$output"; [ "$status" -eq 0 ]
  [ "$(tr '\n' ' ' < "$M/calls")" = "write shrink 32 shrink 32 losetup -d /dev/loop99 write shrink 160 " ]
  run try x x x
  echo "$output"; [ "$status" -ne 0 ]
  grep -q "the image does not shrink" <<<"$output"
}

@test "a ready-made driver is used only when it is whole and on the stick's list" {
  f="$B/roninos-install"
  part=$(sed -n '/^ready=1$/,/^fi$/p' "$f")
  [ -n "$part" ]
  try() { bash -c "set -Eeuo pipefail; flavour=$1 READY_DIR=$M/roninos LIVE_MEDIUM=$M; $part"$'\necho "ready=$ready"'; }
  [ "$(try open)" = ready=1 ]
  [ "$(try nvidia)" = ready=1 ]
  : > "$M/roninos/nvidia.gone"; sums   # a driver that takes nothing away
  [ "$(try nvidia)" = ready=1 ]
  sed -i '/nvidia.gone/d' "$M/b3sum.txt"
  [ "$(try nvidia)" = ready= ]
  rm "$M/roninos/nvidia-legacy.initrd"
  [ "$(try nvidia-legacy)" = ready= ]
}

@test "the image goes onto the partition byte for byte, and one that does not fit or is cut short is said" {
  t="$M/part"; img="$M/live/base.squashfs"
  truncate -s 20M "$img"; head -c 20971520 /dev/urandom > "$img"
  head -c 30000000 /dev/zero > "$t"
  run "$B/roninos-install-image" "$img" "$t"
  echo "$output"; [ "$status" -eq 0 ]
  [ "$(tail -n 1 <<<"$output")" = 100 ]
  [ "$(sort -n <<<"$output")" = "$output" ]
  cmp -n 20971520 "$img" "$t"
  [ "$(stat -c %s "$t")" -eq 30000000 ]
  head -c 5000 /dev/zero > "$img"          # not a whole filesystem
  run "$B/roninos-install-image" "$img" "$t"
  [ "$status" -eq 1 ]
  run "$B/roninos-install-image" "$M/none" "$t"
  [ "$status" -eq 1 ]
  grep -q '^roninos-install-image: ' <<<"$output"
}

@test "the image's first block goes last: power lost, or a disk that fails, halfway leaves nothing that looks like the stick (review 23 Dec)" {
  t="$M/part"; img="$M/live/base.squashfs"
  head -c 41943040 /dev/urandom > "$img"
  cat > "$M/traced.py" <<'PY'
import os, runpy, sys
real, sync, cut = os.pwritev, os.fsync, int(os.environ["CUT"])
def pwritev(fd, bufs, at):
    print("write", at, file=sys.stderr)
    if at == cut:
        raise OSError(5, "the disk failed")
    return real(fd, bufs, at)
def fsync(fd):
    print("sync", file=sys.stderr)
    return sync(fd)
os.pwritev, os.fsync = pwritev, fsync
sys.argv = sys.argv[1:]
runpy.run_path(sys.argv[0], run_name="__main__")
PY
  head -c 41943040 /dev/zero > "$t"
  CUT=-1 python3 "$M/traced.py" "$B/roninos-install-image" "$img" "$t" 2>"$M/order" >/dev/null
  [ "$(tr '\n' ',' < "$M/order")" = "write 8388608,write 16777216,write 25165824,write 33554432,sync,write 0,sync," ]
  cmp "$img" "$t"
  head -c 41943040 /dev/zero > "$t"
  CUT=25165824 run python3 "$M/traced.py" "$B/roninos-install-image" "$img" "$t"
  [ "$status" -eq 1 ]
  cmp -n 8388608 "$t" /dev/zero
}

# write_image and what follows it, with the disk's tools noting what they are asked
image_part() {
  mkdir -p "$M/bin" "$M/T" "$M/b"
  for x in blkdiscard wipefs btrfstune udevadm btrfs mount umount mkfs.btrfs; do
    printf '#!/bin/sh\necho "%s $*" >> "$CALLS"\ncase " $FAIL " in *" %s "*) exit 1 ;; esac\n' "$x" "$x" > "$M/bin/$x"
  done
  printf '#!/bin/sh\necho "image $*" >> "$CALLS"; flock -n "$DISK" true && echo "NOT LOCKED" >> "$CALLS"\necho 50; echo 100; case " $FAIL " in *" image "*) exit 1 ;; esac\n' > "$M/b/roninos-install-image"
  printf 'flock -n "$DISK" true || echo "wiped before letting go" >> "$CALLS"\n' >> "$M/bin/wipefs"
  # its id is the stick's until btrfstune gave it one
  printf '#!/bin/sh\nif grep -q ^btrfstune "$CALLS" && [ -z "$SAMEID" ]; then echo new; else echo stick; fi\n' > "$M/bin/blkid"
  chmod +x "$M/bin"/* "$M/b/roninos-install-image"
  : > "$M/disk"; : > "$M/calls"
  { echo 'set -Eeuo pipefail; trap "echo FAILED; exit 1" ERR; progress() { echo "P $1"; }; fail() { echo "FAILED $*"; exit 1; }'
    echo "disk=$M/disk root=$M/disk1 T=$M/T IMAGE=$M/live/base.squashfs others=$M/others IMAGE_MOUNTED=/none flavour=open ready=1 esp=e"
    sed -n '/^percents() {/,/^# The same system, made here/p' "$B/roninos-install"
    sed -n '/^opts=compress/p' "$B/roninos-install"
    echo 'if write_image; then echo WRITTEN; else echo "NOT WRITTEN"; fi'; } > "$M/part.sh"
  run env PATH="$M/bin:$PATH" CALLS="$M/calls" DISK="$M/disk" FAIL="${1:-}" SAMEID="${2:-}" bash -c "$(cat "$M/part.sh")" "$M/b/roninos-install"
  echo "$output"; cat "$M/calls"
}

@test "the partition gets an id of its own before udev sees it, then its whole size; a step that fails is not a system" {
  image_part
  [ "$status" -eq 0 ]
  grep -qx WRITTEN <<<"$output"
  grep -v '^udevadm\|^blkdiscard' "$M/calls" | cut -d' ' -f1,2 | tr '\n' ',' > "$M/order"
  [ "$(cat "$M/order")" = "wipefs -a,image $M/live/base.squashfs,btrfstune -f,btrfs device,mount -o,btrfs filesystem,btrfs subvolume,umount $M/T," ]
  ! grep -q 'NOT LOCKED' "$M/calls" || false
  flock -n "$M/disk" true                      # and let go of afterwards
  for x in image btrfstune mount btrfs; do
    image_part "$x"
    grep -qx 'NOT WRITTEN' <<<"$output" || { echo "$x failed, and the system counted as written"; false; }
  done
  image_part "" 1
  grep -qx 'NOT WRITTEN' <<<"$output"
  # with the stick's id still on it, or half written: udev never gets to see it
  for x in image btrfstune ""; do
    image_part "$x" 1
    [ "$(tail -n 1 "$M/calls")" = "wiped before letting go" ] || { echo "after $x: $(cat "$M/calls")"; false; }
  done
}

@test "what a driver takes away stays inside the new system, and its settings go in front of the initramfs" {
  fn=$(sed -n '/^percents() {/,/^}/p;/^ready_driver() {/,/^}/p' "$B/roninos-install")
  mkdir -p "$M/bin" "$M/T/boot" "$M/T/etc/a b" "$M/outside"
  printf '#!/bin/sh\necho 100; touch "%s/T/driver"\n' "$M" > "$M/bin/unsquashfs"; chmod +x "$M/bin/unsquashfs"
  driver() { env PATH="$M/bin:$PATH" bash -c "set -Eeuo pipefail; progress() { :; }; flavour=nvidia READY_DIR=$M/roninos T=$M/T; $fn"$'\nif ready_driver; then echo in; else echo "not in"; fi'; }
  echo shared > "$M/T/boot/initrd.img-7.3"; touch "$M/T/etc/kept"
  printf 'etc/a b\nboot/gone-already\n' > "$M/roninos/nvidia.gone"
  [ "$(driver)" = in ]
  [ ! -e "$M/T/etc/a b" ]
  [ -e "$M/T/etc/kept" ]
  [ -e "$M/T/driver" ]
  [ "$(cat "$M/T/boot/initrd.img-7.3")" = "$(printf 'nvidia+\nshared')" ]
  [ "$(ls "$M/T/boot")" = initrd.img-7.3 ]
  for bad in ../outside /etc etc/../../outside ''; do
    printf '%s\n' "$bad" > "$M/roninos/nvidia.gone"
    [ "$(driver)" = "not in" ] || { echo "took: $bad"; false; }
  done
  [ -d "$M/outside" ]
}

@test "a ready-made driver that does not go in: the system and the driver again, and only then from the internet (24 Dec)" {
  part=$(sed -n '/^put_system() {/,/^beside scrub/p' "$B/roninos-install")
  [ -n "$part" ]
  put() {   # <flavour> <what fails>
    bash -c "set -Eeuo pipefail; trap 'echo TRAP; exit 1' ERR; T=/t flavour=$1 ready=1
      no() { echo \"\$1\"; [[ ' $2 ' != *\" \$1 \"* ]]; }
      progress() { :; }; fail() { echo \"FAILED \$*\"; exit 1; }; umount() { echo \"umount \$*\"; }
      beside() { echo \"beside \$1\"; }; together() { echo \"together \$1\"; }; mount_target() { echo mounted; }
      write_image() { no write_image; }; copy_files() { no copy_files; }
      ready_driver() { if [[ ' $2 ' = *' once '* && ! -e $BATS_TEST_TMPDIR/once ]]; then : > $BATS_TEST_TMPDIR/once; echo ready_driver; return 1; fi; no ready_driver; }
      $part"$'\necho "ready=$ready"' | grep -v '^---' | tr '\n' ','
  }
  [ "$(put open "")" = "write_image,mounted,beside others,beside scrub,ready=1," ]
  [ "$(put nvidia "")" = "write_image,mounted,beside others,ready_driver,beside scrub,ready=1," ]
  # once: the stick has the driver only ready-made, so a PC with no internet was left without it
  [ "$(put nvidia once)" = "write_image,mounted,beside others,ready_driver,together others,umount -R /t,write_image,mounted,ready_driver,beside scrub,ready=1," ]
  [ -e "$BATS_TEST_TMPDIR/once" ]
  # twice: a system with nothing of it, and the internet
  [ "$(put nvidia ready_driver)" = "write_image,mounted,beside others,ready_driver,together others,umount -R /t,write_image,mounted,ready_driver,umount -R /t,write_image,mounted,beside scrub,ready=," ]
  [ "$(put open write_image)" = "write_image,umount -q /t,copy_files,mounted,beside others,beside scrub,ready=1," ]
  [ "$(put open "write_image copy_files")" = "write_image,umount -q /t,copy_files,FAILED Copying the system failed.," ]
}

@test "what was written to the disk is read again before the install says it is done (review 23 Dec)" {
  f="$B/roninos-install"
  read_again=$(grep '^beside scrub ' "$f")
  run bash -c 'T=/t; beside() { shift; "$@"; }; sync() { echo "sync $*"; }; btrfs() { echo "btrfs $*"; }
    export -f sync btrfs; '"${read_again//exec /}"
  echo "$output"; [ "$output" = $'sync -f /t\nbtrfs scrub start -B /t' ]
  waited=$(grep -n '^together scrub || fail ' "$f" | cut -d: -f1)
  [ "$waited" -lt "$(grep -n '^installed=1' "$f" | cut -d: -f1)" ]
  part=$(sed -n '/^beside_names=()/,/^}/p;/^together() {/,/^}/p' "$f")
  run bash -c "set -Eeuo pipefail; trap 'echo TRAP' ERR; fail() { echo \"FAILED \$*\"; exit 1; }; $part"$'\nbeside scrub sh -c "echo uncorrectable; exit 3"\n'"$(sed -n "${waited}p" "$f")"$'\necho "went on"'
  echo "$output"; [ "$status" -eq 1 ]
  grep -q '^FAILED The copy of RoninOS on the disk has errors' <<<"$output"
  grep -qx uncorrectable <<<"$output"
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
