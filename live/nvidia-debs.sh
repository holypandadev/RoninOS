#!/bin/bash
# Copy Nvidia's two drivers (620: roninos-nvidia, 580: roninos-nvidia-legacy), the Nvidia packages mirrored
# for them and their kernel modules, built already, from <repo> into <dest>, where the installer finds them
# on the USB stick (owner 19 and 21 Dec: both in the ISO, no internet and no build during the install).
set -euo pipefail
repo=${1:?repo dir} dest=${2:?dest dir}
here=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p "$dest"
n=0
for b in $(cat "$here"/packages/roninos-nvidia{,-legacy}/mirror.list | grep -v '^#' | awk '{print $1}' \
             | sed -e 's|.*/||' -e 's/%2[bB]/+/g' -e 's/%7[eE]/~/g' -e 's/%3[aA]/:/g' | sort -u); do
  [ -f "$repo/$b" ] || { echo "nvidia-debs: $b is not in $repo" >&2; exit 1; }
  cp "$repo/$b" "$dest/"; n=$((n + 1))
done
k=$(grep -om1 'linux-image-[0-9][^ ]*-roninos' "$here/packages/linux-roninos/debian/control"); k=${k#linux-image-}
# the ones built here: the drivers' own packages, 620's source with RoninOS's patches, both drivers' modules
# for the kernel of the ISO (the repository has them for the one before it too)
for p in nvidia-kernel-open-dkms roninos-nvidia roninos-nvidia-legacy roninos-nvidia-legacy-pin \
         roninos-nvidia-modules roninos-nvidia-legacy-modules "roninos-nvidia-modules-$k" "roninos-nvidia-legacy-modules-$k"; do
  f=$(ls "$repo/$p"_*.deb 2>/dev/null) || { echo "nvidia-debs: no $p in $repo" >&2; exit 1; }
  # shellcheck disable=SC2086
  cp $f "$dest/"; n=$((n + 1))
done
echo "nvidia-debs: $n packages"
