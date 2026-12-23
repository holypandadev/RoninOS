#!/bin/bash
# installed-system.sh <live squashfs> <Nvidia pool's folder> <dest>: makes the installed system ahead,
# while the ISO is built, so installing only unpacks it (an install took 2:19, most of it the same work
# on every PC). For each graphics driver (open: none of Nvidia's; nvidia: 620; nvidia-legacy: 580) the
# live system gets, on an overlay, what the installer would do to a copy of it
# (roninos-install-common, roninos-install-nvidia), and only the difference is kept:
#   <dest>/<driver>.sfs      the files that are new or changed
#   <dest>/<driver>.exclude  the live system's paths that are gone or replaced, one per line
#   <dest>/initrd.img-<kernel> the initramfs, one for all: 70 MB that do not compress, and with Nvidia's
#                            drivers it only gains their settings
#   <dest>/<driver>.initrd   those settings, a small archive that goes in front of it (as the kernel lets)
# <dest> is /roninos on the ISO, not /live: live-boot mounts every /live/*.squashfs as the live system.
# Nothing of this machine may stay in them: no network, no /sys, a /run of its own; see clean() and check().
# Runs as root and privileged (loop and overlay mounts). FLAVOURS: which drivers (default: both).
set -Eeuo pipefail
base=$(readlink -f "${1:?live squashfs}") pool=$(readlink -f "${2:?Nvidia pool}") dest=${3:?dest}
mkdir -p "$dest"; dest=$(readlink -f "$dest")
W=$(mktemp -d "${RONINOS_WORK:-$PWD}/installed.XXXXXX")
R=$W/root
unmount() {
  local m
  for m in dev/pts dev proc run tmp; do umount -l "$R/$m" 2>/dev/null || true; done
  umount "$R" 2>/dev/null || umount -l "$R" 2>/dev/null || true
}
trap 'unmount; umount "$W/lower" 2>/dev/null || umount -l "$W/lower" 2>/dev/null || true; rm -rf "$W"' EXIT
mkdir -p "$W/lower" "$R"
# a container's /dev has only the loop devices there were when it started
free=$(losetup -f) || free=""
[ -z "$free" ] || [ -b "$free" ] || mknod "$free" b 7 "${free#/dev/loop}"
mount -o loop,ro "$base" "$W/lower"

clean() {   # <upper>: what a package's script or a tool left that belongs to this machine or moment
  local u=$1
  rm -rf "$u"/{run,tmp,proc,sys,dev,root,home,var/tmp} "$u"/var/cache/apt/{archives,*.bin} "$u"/var/cache/ldconfig \
    "$u"/var/cache/debconf/*-old "$u"/var/lib/dpkg/*-old "$u"/etc/{resolv.conf,hostname,hosts,mtab,.pwd.lock} \
    "$u"/var/lib/systemd/random-seed "$u"/var/lib/dkms/mok.key "$u"/var/lib/dkms/mok.pub "$u"/var/lib/shim-signed/mok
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

initramfs() {   # <driver>: its initramfs into <dest>, as the one without drivers and what it adds
  local f=$1 i x
  i=$(cd "$R/boot"; ls initrd.img-*); [ "$(wc -w <<<"$i")" = 1 ]
  chroot "$R" sh -c "unmkinitramfs /boot/$i /tmp/initramfs"
  # what is in it: files with their sum, links with where they go
  (cd "$R/tmp/initramfs"; find . -type f -exec sha256sum {} +; find . -type l -printf 'link:%l  %p\n') | awk '{s = $1; sub(/^[^ ]+  /, ""); print $0 "\t" s}' |
    grep -v '/var/cache/fontconfig/' | sort > "$W/in.$f"
  [ "$f" != open ] || cp "$R/boot/$i" "$dest/$i"
  x=$(comm -23 "$W/in.open" "$W/in.$f")
  [ -z "$x" ] || { echo "installed-system: the initramfs of $f is not the shared one and more: $x" >&2; return 1; }
  mkdir "$R/tmp/more"
  comm -13 "$W/in.open" "$W/in.$f" | cut -f1 | while IFS= read -r x; do
    [[ $x = ./main/* ]] || { echo "installed-system: $x is new in the initramfs of $f" >&2; return 1; }
    (cd "$R/tmp/initramfs/main"; cp -a --parents "${x#./main/}" "$R/tmp/more/")
  done
  [ "$f" = open ] || ls "$R/tmp/more/etc/modprobe.d/roninos-nvidia.conf" >/dev/null
  (cd "$R/tmp/more"; find . -mindepth 1 -exec touch -hd @0 {} +)
  chroot "$R" sh -c "cd /tmp/more && find . -mindepth 1 -printf '%P\\n' | sort | cpio -o -H newc -R 0:0 --reproducible --quiet" > "$dest/$f.initrd"
  rm -rf "$R/tmp/more" "$R/tmp/initramfs"
}

# without a driver first: the others' initramfs is compared with its one
for f in open ${FLAVOURS:-nvidia nvidia-legacy}; do
  echo "installed-system: $f"
  U=$W/$f; mkdir -p "$U" "$W/work"
  mount -t overlay overlay -o "lowerdir=$W/lower,upperdir=$U,workdir=$W/work,redirect_dir=off,metacopy=off,index=off" "$R"
  mount -t proc proc "$R/proc"; mount --bind /dev "$R/dev"; mount --bind /dev/pts "$R/dev/pts"
  mount -t tmpfs tmpfs "$R/run"; mount -t tmpfs tmpfs "$R/tmp"
  backend=${RONINOS_BACKEND:-$W/lower/usr/lib/roninos-installer}
  RONINOS_OFFLINE_DEBS=$W/lower/usr/share/roninos-installer/debs "$backend/roninos-install-common" "$R" packages
  if [ "$f" != open ]; then
    RONINOS_NVIDIA_FLAVOUR=$f RONINOS_SECURE_BOOT=0 RONINOS_NVIDIA_OFFLINE=$pool RONINOS_NVIDIA_STICK_ONLY=1 \
      "$backend/roninos-install-nvidia" "$R"
  fi
  "$backend/roninos-install-common" "$R" initramfs
  check "$U" "$f"
  initramfs "$f"
  unmount
  clean "$U"
  # What is gone (an overlay marks it with a 0:0 character device, or a folder with its "opaque" mark)
  # or replaced is not unpacked from the live system at all: less to write.
  (cd "$U"
   find . -mindepth 1 -type c -printf '%P\n' | while IFS= read -r p; do
     [ "$(stat -c %t:%T "$p")" != 0:0 ] || { printf '%s\n' "$p"; rm -f "$p"; }
   done
   find . -mindepth 1 -type d -printf '%P\n' | while IFS= read -r p; do
     [ "$(getfattr -h --only-values -n trusted.overlay.opaque "$p" 2>/dev/null || true)" != y ] || printf '%s\n' "$p"
   done
   find . -mindepth 1 ! -type d -printf '%P\n' | while IFS= read -r p; do
     [ ! -e "$W/lower/$p" ] && [ ! -L "$W/lower/$p" ] || printf '%s\n' "$p"
   done
  ) | sort -u > "$dest/$f.exclude"
  [ -s "$dest/$f.exclude" ]
  # every line really takes its path out (names with a backslash, spaces...)
  unsquashfs -d '' -l -no-wildcards -excludes -exclude-file "$dest/$f.exclude" "$base" 2>/dev/null | sed 's|^/||' | sort > "$W/left"
  [ -s "$W/left" ]
  bad=$(comm -12 "$W/left" "$dest/$f.exclude")
  [ -z "$bad" ] || { echo "installed-system: $f: still unpacked from the live system:" >&2; head <<<"$bad" >&2; exit 1; }
  rm -f "$dest/$f.sfs" "$U"/boot/initrd.img-*
  mksquashfs "$U" "$dest/$f.sfs" -comp "${COMP:-zstd}" ${COMP_OPTS--Xcompression-level 22 -b 1M} -xattrs-exclude '^trusted\.' -no-progress -quiet
  rm -rf "$U" "$W/work"
  echo "installed-system: $f: $(du -m "$dest/$f.sfs" | cut -f1) MB, $(wc -l < "$dest/$f.exclude") paths of the live system gone or replaced"
done
