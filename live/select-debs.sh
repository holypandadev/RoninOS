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
# the drivers built for the kernel before the newest (packages/roninos-modules): for PCs that have it
k=$(grep -om1 'linux-image-[0-9][^ ]*-roninos' "$here/packages/linux-roninos/debian/control"); k=${k#linux-image-}
mkdir -p "$dest"
for f in "$repo"/*.deb; do
  b=${f##*/}
  case $b in roninos-nvidia*|nvidia-kernel-open-dkms_*) continue ;; esac
  case $b in roninos-*-modules-"$k"_*) ;; roninos-*-modules-[0-9]*-roninos_*) continue ;; esac
  case $b in *-dev_*|*-dbgsym_*) continue ;; esac   # to build or debug programs with: nothing in the image asks for them
  grep -qxF "$b" <<<"$skip" && continue
  case $b in
    *_amd64.deb|*_all.deb|*_i386.deb) cp "$f" "$dest"/ ;;
    # live-build takes only <name>_<version>_<arch>.deb: Mozilla's files end in _<arch>_<hash>.deb
    *) v=$(dpkg-deb -f "$f" Version)
       cp "$f" "$dest/$(dpkg-deb -f "$f" Package)_${v#*:}_$(dpkg-deb -f "$f" Architecture).deb" ;;
  esac
done
