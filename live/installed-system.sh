#!/bin/bash
# installed-system.sh <live folder> <Nvidia pool's folder> <dest>: makes the installed system ahead, while
# the ISO is built, so installing only writes it to the disk (an install took 2:19, most of it the same
# work on every PC; unpacking it file by file still took 40 s: owner 23 Dec).
#
# <live folder>/filesystem.squashfs is the live system live-build made. It becomes two layers:
#   base.squashfs        the installed system, without Nvidia's drivers: a compressed btrfs filesystem with
#                        the subvolumes an install has (roninos-install). Installing writes it to the
#                        partition as it is; the live system starts from it, read only.
#   filesystem.squashfs  what the live system has more, less or different. On top of the other one it is
#                        the live system live-build made, file by file (compared here), with the start's
#                        slow part done (first_start).
# Both are called .squashfs because live-boot mounts as layers only files with such names, in their
# names' order; it looks at what each one is, and mounts the first as btrfs.
# For each of Nvidia's drivers (nvidia: 620; nvidia-legacy: 580), what it changes in the installed system:
#   <dest>/<driver>.sfs     the files that are new or changed
#   <dest>/<driver>.gone    the paths that are gone, one per line
#   <dest>/<driver>.initrd  its settings for the initramfs, a small archive that goes in front of the
#                           installed system's own (as the kernel lets)
# <dest> is /roninos on the ISO, not /live: live-boot mounts every /live/*.squashfs as the live system.
# Nothing of this machine may stay in them: no network, no /sys, a /run of its own; see clean() and check().
# Runs as root and privileged (loop and overlay mounts). FLAVOURS: which drivers (default: both).
set -Eeuo pipefail
live=$(readlink -f "${1:?live folder}") pool=$(readlink -f "${2:?Nvidia pool}") dest=${3:?dest}
mkdir -p "$dest"; dest=$(readlink -f "$dest")
W=$(mktemp -d "${RONINOS_WORK:-$PWD}/installed.XXXXXX")
: "${W:?}"
R=$W/top/@
drop() { umount "$1" 2>/dev/null || umount -l "$1" 2>/dev/null || true; }
unmount() {
  local m
  for m in dev/pts dev proc run tmp; do umount -l "$R/$m" 2>/dev/null || true; done
  drop "$R"
}
finish() {
  local m
  unmount; for m in run tmp dev proc; do drop "$W/started/$m"; done
  drop "$W/started"; drop "$W/both"; drop "$W/live"; drop "$W/base"; drop "$W/lower"
  # never through a mount that would not go: /dev is one of them
  if grep -qF " $W/" /proc/self/mountinfo; then echo "installed-system: still mounted, left there: $W" >&2; return 0; fi
  [ -z "$other" ] || losetup -d "$other" || true
  rm -rf "${W:?}"
}
other=   # the loop device of shrink's second disk
empty=   # MiB given out with nothing in them, after a shrink
trap finish EXIT
mkdir -p "$W/lower" "$W/base" "$W/both" "$W/started" "$R"
loop_mount() {   # <image> <where> [<option>]. A container's /dev has only the loop devices there were when it started
  local free; free=$(losetup -f) || free=""
  [ -z "$free" ] || [ -b "$free" ] || mknod "$free" b 7 "${free#/dev/loop}"
  case ${3:-} in rw,*) ;; *) set -- "$1" "$2" "ro${3:+,$3}" ;; esac
  mount -o "loop,$3" "$1" "$2"
}
same() {   # <folder> <folder> <what to say>: every file, owner, permission, attribute and hard link
  local d
  d=$(rsync -aHAX --numeric-ids --checksum --delete --dry-run --itemize-changes "$1" "$2")
  [ -z "$d" ] || { echo "installed-system: $3:" >&2; head -n 40 <<<"$d" >&2; exit 1; }
}
# "force": without it the kernel gives up on a file whose start does not compress, and the image is 680 MB
# bigger (24 Dec). It still writes as it is each piece that would not get smaller.
COMPRESS=compress-force=zstd:${LEVEL:-15}
can_write_btrfs() {   # the kernel of the computer that builds writes the image: said now, not half an hour later
  truncate -s 256M "$W/try.img"
  if mkfs.btrfs -q "$W/try.img" && loop_mount "$W/try.img" "$W/base" "rw,$COMPRESS"; then
    umount "$W/base"; rm "$W/try.img"
  else echo "installed-system: this kernel does not write btrfs with $COMPRESS" >&2; return 1; fi
}
shrink() {   # <image> <MiB to spare>: the filesystem in it as small as what it has. 1: it could not, and the image is lost
  # Space is given out in pieces of up to 1 GiB, with room for what each file would take uncompressed, so
  # some end half empty. What is in them goes to a second disk for a moment, the first is cut to the full
  # ones and the room the rest needs, and it comes back. (Moved within the disk, it would take pieces as
  # big again.)
  # The index of all of it grows with what is on its way, and where it has no room to the kernel stops
  # halfway, with some of the data in both places (4.4 GB instead of 3.85: 24 Dec). So it waits on the
  # second disk, in a piece of 1 GiB, until the data is back, and then the first gets the room for it.
  local index data m=$W/base opts="rw,noatime,$COMPRESS"
  truncate -s 60G "$W/other.img"   # the index's pieces are of 1 GiB when a mount finds over 50 GB; of 256 MiB if not
  other=$(losetup -f); [ -b "$other" ] || mknod "$other" b 7 "${other#/dev/loop}"
  losetup "$other" "$W/other.img" || return 1
  loop_mount "$1" "$m" "$opts" && cut_end && btrfs device add "$other" "$m" >/dev/null && umount "$m" &&
    btrfs device scan "$other" >/dev/null && loop_mount "$1" "$m" "$opts" || return 1
  # the index first, so it is at the start of the second disk and that one can be cut right after it
  btrfs balance start -m "$m" >/dev/null && btrfs balance start -dusage=97 "$m" >/dev/null && btrfs filesystem sync "$m" || return 1
  # the data that stays, and what comes back with a little for what does not fit exactly
  data=$(chunks | awk '$3 ~ /^Data/ { n += $1 == 2 ? $5 * $9 / 100 * 1.005 : $5 } END { printf "%d", n / 1048576 }')
  btrfs filesystem resize "1:$((data + $2))M" "$m" >/dev/null &&
    btrfs filesystem resize "2:$(chunks | awk '$1 == 2 && $3 !~ /^Data/ && $6 > end { end = $6 } END { printf "%d", end }')" "$m" >/dev/null &&
    btrfs filesystem sync "$m" || { where_it_is; return 1; }
  index=$(btrfs filesystem df --raw "$m" | sed -n 's/^Metadata.* used=//p')
  # twice what the index takes, with room to move in; and the system's own piece
  btrfs filesystem resize "1:+$((index * 13 / 10 / 1048576 * 2 + 64))M" "$m" >/dev/null &&
    btrfs device remove "$other" "$m" && cut_end || { where_it_is; return 1; }
  empty=$(chunks | awk '{ n += $5 * (100 - $9) / 100 } END { printf "%d", n / 1048576 }')
  umount "$m" && losetup -d "$other" && rm "$W/other.img" && other= || return 1
}
cut_end() { btrfs filesystem resize "1:$(chunks | awk '$1 == 1 && $6 > end { end = $6 } END { printf "%d", end }')" "$W/base" >/dev/null; }
chunks() { btrfs inspect-internal list-chunks --raw "$W/base" | awk '$1 ~ /^[0-9]+$/'; }   # device number type start length end number start used%
where_it_is() { btrfs filesystem usage -m "$W/base" >&2; btrfs inspect-internal list-chunks "$W/base" >&2; }
declared() { btrfs inspect-internal dump-super "$1" | awk '$1 == "total_bytes" { print $2 }'; }   # the size a filesystem says it has
write_image() {   # $W/top as a filesystem, in $W/base.img
  # The kernel writes it, not mkfs.btrfs --rootdir: that one compresses with one core, and it leaves the
  # space each file would take uncompressed, a third of the image (5.95 GB: 23 Dec).
  local x
  rm -f "$W/base.img"; truncate -s 24G "$W/base.img"
  mkfs.btrfs -q -L RoninOS "$W/base.img"
  loop_mount "$W/base.img" "$W/base" "rw,noatime,$COMPRESS"
  for x in "$W"/top/@*; do btrfs subvolume create "$W/base/${x##*/}" >/dev/null; done
  rsync -aHAX --numeric-ids "$W/top/" "$W/base/"
  btrfs subvolume set-default "$W/base/@"
  umount "$W/base"
}
make_image() {   # $W/top as a filesystem as small as it goes, in $W/base.img
  local size spare turn whole limit=$((4 << 30)) room=$((200 << 20))
  for spare in 32 160 320 0; do
    [ "$spare" != 0 ] || { echo "installed-system: the image does not shrink" >&2; return 1; }
    write_image
    # again while it has room to win: how the pieces fall changes from one time to the next
    for turn in 1 2 3; do
      whole=; shrink "$W/base.img" "$spare" || break
      whole=1
      echo "installed-system: turn $turn, $spare MiB to spare: $(($(declared "$W/base.img") >> 20)) MiB, $empty of them empty"
      if [ "$empty" -le $((220 + spare)) ]; then break; fi   # 180 in the index and the system's piece, and what was to spare
    done
    [ -z "$whole" ] || break
    # one the kernel stopped halfway is never the one on the stick, even if it looks good: from the start
    echo "installed-system: stopped halfway with $spare MiB to spare; the image is written again"
    drop "$W/base"; [ -z "$other" ] || losetup -d "$other"; other=; rm -f "$W/other.img"
  done
  size=$(declared "$W/base.img")
  [ "$size" -gt $((1 << 30)) ] && [ "$size" -lt "$(stat -c %s "$W/base.img")" ] && [ $((size % 4096)) = 0 ] ||
    { echo "installed-system: the image did not shrink ($size bytes)" >&2; return 1; }
  truncate -s "$size" "$W/base.img"
  # cut at its end, it is whole; and it is what went in, file by file: anything lost would show in no
  # live system, only once installed
  btrfs check --readonly --check-data-csum "$W/base.img" >"$W/check" 2>&1 || { cat "$W/check" >&2; return 1; }
  loop_mount "$W/base.img" "$W/base" subvolid=5
  same "$W/top/" "$W/base/" "the filesystem is not the installed system"
  [ $((limit - size)) -ge "$room" ] || where_it_is
  umount "$W/base"
  # FAT32, where some tools unpack the ISO, takes no file of 4 GiB (iso.bats)
  echo "installed-system: the image is $size bytes, $(((limit - size) >> 20)) MiB under 4 GiB"
  [ "$size" -lt "$limit" ] || { echo "installed-system: the image is over 4 GiB" >&2; return 1; }
  [ $((limit - size)) -ge "$room" ] || echo "::warning::installed-system: the image is close to 4 GiB: $size bytes"
}
overlay() {   # <lower> <upper> <where>
  rm -rf "${W:?}/work"; mkdir -p "$2" "$W/work"
  mount -t overlay overlay -o "lowerdir=$1,upperdir=$2,workdir=$W/work,redirect_dir=off,metacopy=off,index=off" "$3"
}
can_write_btrfs
loop_mount "$live/filesystem.squashfs" "$W/lower"
backend=${RONINOS_BACKEND:-$W/lower/usr/lib/roninos-installer}

clean() {   # <upper>: what a package's script or a tool left that belongs to this machine or moment
  local u=${1:?}
  rm -rf "${u:?}"/{run,tmp,proc,sys,dev,root,home,var/tmp} "${u:?}"/var/cache/apt/{archives,*.bin} "${u:?}"/var/cache/ldconfig \
    "${u:?}"/var/cache/debconf/*-old "${u:?}"/var/lib/dpkg/*-old "${u:?}"/etc/{resolv.conf,hostname,hosts,mtab,.pwd.lock} \
    "${u:?}"/var/lib/systemd/random-seed "${u:?}"/var/lib/dkms/mok.key "${u:?}"/var/lib/dkms/mok.pub "${u:?}"/var/lib/shim-signed/mok
  find "$u" -type s -delete
  # logs: the live system's are empty and stay; the folders a driver's package brings are kept
  [ ! -d "$u/var/log" ] || find "$u/var/log" ! -type d -delete
}
check() {   # <upper> <driver>: the build stops rather than ship something of this machine, or half a system
  local u=$1 f=$2 bad
  bad=$(find "$u" \( -name 'mok.*' -o -name 'ssh_host_*' -o -name random-seed -o -name '*.dpkg-new' -o -name '*.dpkg-tmp' \) -print)
  [ -z "$bad" ] || { echo "installed-system: $f has what must not ship: $bad" >&2; return 1; }
  [ ! -s "$R/etc/machine-id" ] || { echo "installed-system: $f has a machine-id" >&2; return 1; }
  [ -z "$(chroot "$R" dpkg --audit)" ] || { echo "installed-system: $f left packages half done" >&2; return 1; }
  [ ! -e "$R/usr/share/roninos-installer" ] || { echo "installed-system: $f still has the installer" >&2; return 1; }
  ls "$u"/boot/initrd.img-* >/dev/null
  chroot "$R" sh -c 'lsinitramfs /boot/initrd.img-*' > "$W/initramfs"
  grep -q 'scripts/local-bottom/roninos-snapshot$' "$W/initramfs"
  if grep -q 'scripts/live$' "$W/initramfs"; then echo "installed-system: live-boot in the initramfs of $f" >&2; return 1; fi
  if [ "$f" != open ]; then ls "$R"/usr/lib/modules/*/updates/dkms/nvidia.ko* >/dev/null; fi
}

initramfs() {   # <driver>: what its initramfs adds to the one without drivers, into <dest>
  local f=$1 i x
  i=$(cd "$R/boot"; ls initrd.img-*); [ "$(wc -w <<<"$i")" = 1 ]
  chroot "$R" sh -c "unmkinitramfs /boot/$i /tmp/initramfs"
  # what is in it: files with their sum, links with where they go
  (cd "$R/tmp/initramfs"; find . -type f -exec sha256sum {} +; find . -type l -printf 'link:%l  %p\n') | awk '{s = $1; sub(/^[^ ]+  /, ""); print $0 "\t" s}' |
    grep -v '/var/cache/fontconfig/' | sort > "$W/in.$f"
  # it is in a tmpfs of its own (build), gone when that is unmounted
  if [ "$f" = open ]; then return 0; fi
  x=$(comm -23 "$W/in.open" "$W/in.$f")
  [ -z "$x" ] || { echo "installed-system: the initramfs of $f is not the shared one and more: $x" >&2; return 1; }
  mkdir "$R/tmp/more"
  comm -13 "$W/in.open" "$W/in.$f" | cut -f1 | while IFS= read -r x; do
    [[ $x = ./main/* ]] || { echo "installed-system: $x is new in the initramfs of $f" >&2; return 1; }
    (cd "$R/tmp/initramfs/main"; cp -a --parents "${x#./main/}" "$R/tmp/more/")
  done
  ls "$R/tmp/more/etc/modprobe.d/roninos-nvidia.conf" >/dev/null
  (cd "$R/tmp/more"; find . -mindepth 1 -exec touch -hd @0 {} +)
  chroot "$R" sh -c "cd /tmp/more && find . -mindepth 1 -printf '%P\\n' | sort | cpio -o -H newc -R 0:0 --reproducible --quiet" > "$dest/$f.initrd"
}

build() {   # <driver> <the system it is made from>: its changes are left in $W/<driver>
  local f=$1 U=$W/${1:?}
  echo "installed-system: $f"
  overlay "$2" "$U" "$R"
  mount -t proc proc "$R/proc"; mount --bind /dev "$R/dev"; mount --bind /dev/pts "$R/dev/pts"
  mount -t tmpfs tmpfs "$R/run"; mount -t tmpfs tmpfs "$R/tmp"
  if [ "$f" = open ]; then
    RONINOS_OFFLINE_DEBS=$W/lower/usr/share/roninos-installer/debs "$backend/roninos-install-common" "$R" packages
  else
    # the initramfs once, at the end
    sed -i 's/^update_initramfs=.*/update_initramfs=no/' "$R/etc/initramfs-tools/update-initramfs.conf"
    RONINOS_NVIDIA_FLAVOUR=$f RONINOS_SECURE_BOOT=0 RONINOS_NVIDIA_OFFLINE=$pool RONINOS_NVIDIA_STICK_ONLY=1 \
      "$backend/roninos-install-nvidia" "$R"
  fi
  "$backend/roninos-install-common" "$R" initramfs
  check "$U" "$f"
  initramfs "$f"
  unmount
  clean "$U"
}

first_start() {   # the live system in $W/started, as live-config leaves it: its account, language and time zone
  # It did this at every start from the stick, always the same: 2.2 of the 6.5 s the start took (24 Dec).
  # live-config marks each part it did and skips it then. The rest is quick, or each PC's own (a key).
  local parts=user-setup,sudo,locales,tzdata x
  overlay "$W/lower" "$W/start" "$W/started"
  mount -t proc proc "$W/started/proc"; mount --bind /dev "$W/started/dev"
  mount -t tmpfs tmpfs "$W/started/run"; mount -t tmpfs tmpfs "$W/started/tmp"
  chroot "$W/started" env LIVE_CONFIG_CMDLINE="boot=live components=$parts username=ronin" live-config
  for x in ${parts//,/ }; do
    [ -e "$W/started/var/lib/live/config/$x" ] || { echo "installed-system: live-config did not do $x" >&2; return 1; }
  done
  grep -q '^ronin:' "$W/started/etc/shadow" && [ -d "$W/started/home/ronin" ] ||
    { echo "installed-system: the live system has no account" >&2; return 1; }
  # Its session starts without a password, so nothing makes a keyring, and the first app with something to
  # keep (Edge, Chrome) asked to choose a password for one (27 Dec). An open one: the stick saves nothing.
  # Only here: an installed system's is made at its first login, locked with the account's password.
  x=$W/started/home/ronin/.local/share/keyrings
  mkdir -p "$x"
  printf '%s\n' '[keyring]' 'display-name=Default keyring' ctime=0 mtime=0 lock-on-idle=false lock-after=false > "$x/Default_keyring.keyring"
  printf Default_keyring > "$x/default"
  chmod 700 "$W"/started/home/ronin/.local{,/share,/share/keyrings}; chmod 600 "$x"/*
  chown -R 1000:1000 "$W/started/home/ronin/.local"
  for x in run tmp dev proc; do umount "$W/started/$x"; done
  rm -rf "$W"/started/var/log/live "$W"/started/var/cache/debconf/*-old "$W"/started/etc/{passwd,shadow,group,gshadow,subuid,subgid}- "$W/started/etc/.pwd.lock"
  umount "$W/started"
  # mksquashfs gives what is newer than the build's date that date: here too, or the comparison finds them different
  [ -z "${SOURCE_DATE_EPOCH:-}" ] || find "$W/start" -newermt "@$SOURCE_DATE_EPOCH" -exec touch -hd "@$SOURCE_DATE_EPOCH" {} +
  # to read only from here: the next overlay takes this one's work folder
  mount -t overlay overlay -o "ro,lowerdir=$W/start:$W/lower" "$W/started"
}

# ---- the installed system without Nvidia's drivers, as a filesystem -----------------------------
build open "$W/lower"
overlay "$W/lower" "$W/open" "$R"
# The subvolumes roninos-install documents. What the system has where one of them is mounted goes in it.
mkdir -p "$W"/top/@{home,snapshots,flatpak,log,swap}
for x in home:@home var/log:@log var/lib/flatpak:@flatpak; do
  from=$R/${x%:*} to=$W/top/${x#*:}
  mkdir -p "$from"
  rsync -aHAX --numeric-ids "$from/" "$to/"
  find "${from:?}" -mindepth 1 -delete
done
chmod 750 "$W/top/@snapshots"   # root's only: earlier versions keep their old setuid programs
mkdir -p "$R"/{boot/efi,.snapshots,swap}
# The kernel fills /dev at every start. mkfs.btrfs writes device files without their numbers (23 Dec), and
# those are what an overlay takes for "deleted": there may be none.
find "${R:?}/dev" -mindepth 1 -delete
bad=$(find "$W/top" -type b -o -type c)
[ -z "$bad" ] || { echo "installed-system: device files in the installed system: $bad" >&2; exit 1; }
make_image
umount "$R"
rm -rf "${W:?}"/top/@{home,snapshots,flatpak,log,swap} "${W:?}/open"

# ---- the live system, as what it changes in that one ---------------------------------------------
first_start
loop_mount "$W/base.img" "$W/base"
overlay "$W/base" "$W/live" "$W/both"
rsync -aHAX --numeric-ids --checksum --delete "$W/started/" "$W/both/"
umount "$W/both"
# with an overlay's marks for what is gone, which its lower layers may have too
mksquashfs "$W/live" "$W/filesystem.squashfs" -comp zstd -Xcompression-level 15 -b 1M -no-progress -quiet
rm -rf "${W:?}/live"; mkdir "$W/live"
loop_mount "$W/filesystem.squashfs" "$W/live"
mount -t overlay overlay -o "lowerdir=$W/live:$W/base" "$W/both"
same "$W/started/" "$W/both/" "the two layers are not the live system"
umount "$W/both"; umount "$W/live"; umount "$W/started"
rm -rf "${W:?}/start"

# ---- what each of Nvidia's drivers changes ---------------------------------------------------------
for f in ${FLAVOURS:-nvidia nvidia-legacy}; do
  build "$f" "$W/base"
  U=$W/${f:?}
  # What is gone (an overlay marks it with a 0:0 character device), or was replaced whole (a folder with
  # its "opaque" mark, which a new one has too): the install takes it out before it unpacks the rest.
  (cd "$U"
   find . -mindepth 1 -type c -printf '%P\n' | while IFS= read -r p; do
     [ "$(stat -c %t:%T "$p")" != 0:0 ] || { printf '%s\n' "$p"; rm -f "$p"; }
   done
   find . -mindepth 1 -type d -printf '%P\n' | while IFS= read -r p; do
     [ "$(getfattr -h --only-values -n trusted.overlay.opaque "$p" 2>/dev/null || true)" != y ] || printf '%s\n' "$p"
   done
  ) | sort -u | while IFS= read -r p; do
    if [ -e "$W/base/$p" ] || [ -L "$W/base/$p" ]; then printf '%s\n' "$p"; fi
  done > "$dest/$f.gone"
  rm -f "$dest/$f.sfs" "$U"/boot/initrd.img-*
  mksquashfs "$U" "$dest/$f.sfs" -comp "${COMP:-zstd}" ${COMP_OPTS--Xcompression-level 22 -b 1M} -xattrs-exclude '^trusted\.' -no-progress -quiet
  rm -rf "${W:?}/${f:?}"
  echo "installed-system: $f: $(stat -c %s "$dest/$f.sfs") bytes, $(wc -l < "$dest/$f.gone") paths gone"
done

umount "$W/base"; umount "$W/lower"
mv -f "$W/base.img" "$live/base.squashfs"
mv -f "$W/filesystem.squashfs" "$live/filesystem.squashfs"
chmod 444 "$live/base.squashfs" "$live/filesystem.squashfs"
echo "installed-system: base.squashfs $(stat -c %s "$live/base.squashfs") bytes, filesystem.squashfs $(stat -c %s "$live/filesystem.squashfs") bytes"
