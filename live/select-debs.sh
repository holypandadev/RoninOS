#!/bin/bash
# Copy the packages the ISO installs from <repo> into <dest> (live-build's packages.chroot
# installs every .deb it finds there): all of RoninOS's, except the Nvidia drivers and the
# Nvidia packages mirrored for them. RoninHub installs the right driver for the card later,
# and the two branches cannot be installed together.
set -euo pipefail
repo=${1:?repo dir} dest=${2:?dest dir}
here=$(cd "$(dirname "$0")/.." && pwd)
skip=$(cat "$here"/packages/roninos-nvidia*/mirror.list | grep -v '^#' | awk '{print $1}' \
  | sed -e 's|.*/||' -e 's/%2[bB]/+/g' -e 's/%7[eE]/~/g' -e 's/%3[aA]/:/g')   # plain shell: the ISO build container has no python
mkdir -p "$dest"
for f in "$repo"/*.deb; do
  b=${f##*/}
  case $b in roninos-nvidia*) continue ;; esac
  grep -qxF "$b" <<<"$skip" && continue
  cp "$f" "$dest"/
done
