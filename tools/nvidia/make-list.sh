#!/bin/bash
# Print the mirror list (one "url sha256 version" per line) of one Nvidia driver branch: every package the
# driver needs, 64- and 32-bit, at one version, from Nvidia's repository for Debian.
# The chain of trust: InRelease must carry a good signature from the key kept here, the Packages
# index must match InRelease's sha256, and each .deb's sha256 comes from that index.
#
#   tools/nvidia/make-list.sh 13 620.70.10-1 nvidia-kernel-open-dkms > packages/roninos-nvidia/mirror.list
#   tools/nvidia/make-list.sh 12 580.196.11-1 nvidia-kernel-dkms > packages/roninos-nvidia-legacy/mirror.list
# (Debian 12's repository is the only one with 580, the last branch for Maxwell, Pascal and Volta.
#  Its key is bound with SHA-1, which apt on trixie refuses; gpgv still checks the signature here,
#  and RoninOS serves the packages from its own signed repository.)
# KEEP=<the list before this one>: the packages it had stay in while Nvidia still makes them (closure.py).
set -euo pipefail
deb=${1:?debian release (12 or 13)} ver=${2:?version} kmod=${3:?kernel module package}
here=$(cd "$(dirname "$0")" && pwd)
repo() { echo "https://developer.download.nvidia.com/compute/cuda/repos/debian$1/x86_64"; }
fetch() { # release -> verified Packages in $t/Packages$1
  curl -fsSL "$(repo "$1")/InRelease" -o "$t/InRelease$1"
  gpgv --keyring "$here/debian$1-repo.gpg" "$t/InRelease$1" 2>/dev/null || { echo "bad InRelease signature (debian$1)" >&2; exit 1; }
  curl -fsSL "$(repo "$1")/Packages.gz" -o "$t/Packages$1.gz"
  local sum; sum=$(sha256sum "$t/Packages$1.gz" | cut -d' ' -f1)
  grep -qE "^ $sum +[0-9]+ Packages.gz$" "$t/InRelease$1" || { echo "Packages.gz does not match InRelease (debian$1)" >&2; exit 1; }
  zcat "$t/Packages$1.gz" > "$t/Packages$1"
}
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
fetch "$deb"
# the EGL platform libraries and other helpers: Debian 13's build when it has the same version
[ "$deb" = 13 ] || fetch 13
echo "# Nvidia $ver from $(repo "$deb") (signature and sha256 checked by tools/nvidia/make-list.sh)"
PREFER=$([ "$deb" = 13 ] || echo "$t/Packages13") python3 -I "$here/closure.py" "$t/Packages$deb" "$ver" "$kmod" \
    nvidia-driver nvidia-driver-libs:i386 nvidia-settings nvidia-persistenced nvidia-driver-cuda libnvcuvid1 libnvidia-encode1 |
  while read -r name arch v sha fn from; do
    # a package RoninOS patches is not served as Nvidia made it: it is built from this file instead
    note=; [ ! -d "$here/../../packages/$name/patches" ] || note="# patched by RoninOS (packages/$name): "
    echo "$note$(repo "$([ -n "$from" ] && echo 13 || echo "$deb")")/${fn#./} $sha $v"
  done
