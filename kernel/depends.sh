#!/bin/bash
# What the kernel's packages need, as Debian's say: kernel.org's scripts/package/mkdebian names nothing.
#   kernel/depends.sh <mkdebian>
# The image: the tools its postinst makes the initramfs with (update-initramfs calls linux-version, from
# linux-base). Without them dpkg set the kernel up before initramfs-tools and nobody made the initrd: an
# ISO that does not start (run 50914527108).
# The headers: the compiler DKMS builds with (gcc: the kernel calls it by that name, and gcc-14 does not
# bring it), the one the kernel was built with, and what objtool loads.
set -euo pipefail
f=${1:?usage: kernel/depends.sh <mkdebian>}
add() { # <description line's start> <dependencies>
  [ "$(grep -cF "$1" "$f")" -eq 1 ] || { echo "kernel-depends: not one \"$1\" in $f" >&2; exit 1; }
  awk -v d="$1" -v n="Depends: $2" 'index($0, d) == 1 { print n } { print }' "$f" > "$f.new"
  cat "$f.new" > "$f"; rm "$f.new"   # keeps its mode
}
add 'Description: Linux kernel, version ' 'kmod, linux-base, initramfs-tools (>= 0.120+deb8u2) | linux-initramfs-tool'
add 'Description: Linux kernel headers for ' 'gcc, gcc-14, libelf1t64, zlib1g'
