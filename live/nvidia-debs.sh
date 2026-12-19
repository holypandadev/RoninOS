#!/bin/bash
# Copy Nvidia's 620 driver (roninos-nvidia and the Nvidia packages mirrored for it) from <repo> into
# <dest>, where the installer finds it on the USB stick (owner 19 Dec: the driver in the ISO, built
# already). The 580 driver stays on the internet: both would take the ISO past 4 GB (tests/iso.bats).
set -euo pipefail
repo=${1:?repo dir} dest=${2:?dest dir}
here=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p "$dest"
n=0
for b in $(grep -v '^#' "$here"/packages/roninos-nvidia/mirror.list | awk '{print $1}' \
             | sed -e 's|.*/||' -e 's/%2[bB]/+/g' -e 's/%7[eE]/~/g' -e 's/%3[aA]/:/g'); do
  [ -f "$repo/$b" ] || { echo "nvidia-debs: $b is not in $repo" >&2; exit 1; }
  cp "$repo/$b" "$dest/"; n=$((n + 1))
done
ls "$repo"/roninos-nvidia_*.deb >/dev/null || { echo "nvidia-debs: no roninos-nvidia in $repo" >&2; exit 1; }
cp "$repo"/roninos-nvidia_*.deb "$dest/"
echo "nvidia-debs: $((n + 1)) packages"
