#!/bin/bash
# Build the ISO: run ./build.sh from live/ as root (CI: privileged debian:trixie container).
#   RONINOS_REPO=<dir with built .debs>   packages RoninOS builds (out/debs)
#   RONINOS_SELFTEST=1                     add the VM self-test (never in release ISOs)
#   RONINOS_BATCH=<tag>                    name the ISO roninos-<tag>-amd64.iso
set -eo pipefail
repo=${RONINOS_REPO:?set RONINOS_REPO to a directory of built .debs}
lb clean --purge >/dev/null 2>&1 || true
rm -rf config/packages.chroot config/includes.chroot/usr/share/roninos-installer/nvidia config/package-lists/selftest.list.chroot config/includes.chroot/usr/lib/roninos-selftest config/includes.chroot/etc/systemd/system/roninos-selftest.service config/includes.chroot/etc/systemd/system/roninos-late-driver.service config/includes.chroot/etc/systemd/system/roninos-late-driver-verdict.service config/includes.chroot/etc/systemd/system/graphical.target.wants/roninos-late-driver-verdict.service config/includes.chroot/etc/systemd/system/sysinit.target.wants/roninos-late-driver.service config/includes.chroot/etc/modprobe.d/roninos-late-driver.conf
lb config
# RoninOS packages go into the image as a local package set; apt pinning matches an installed system.
mkdir -p config/packages.chroot
../live/select-debs.sh "$repo" config/packages.chroot   # not the Nvidia drivers
../live/nvidia-debs.sh "$repo" config/includes.chroot/usr/share/roninos-installer/nvidia/pool   # 620 for the installer
mkdir -p config/archives
cp ../packages/roninos-branding/files/preferences.d/roninos config/archives/roninos.pref.chroot
if [ "${RONINOS_SELFTEST:-0}" = 1 ]; then
  install -Dm755 ../tests/vm/selftest/roninos-selftest.sh config/includes.chroot/usr/lib/roninos-selftest/roninos-selftest.sh
  install -Dm644 ../tests/vm/selftest/roninos-selftest.service config/includes.chroot/etc/systemd/system/roninos-selftest.service
  mkdir -p config/includes.chroot/etc/systemd/system/multi-user.target.wants
  ln -sf ../roninos-selftest.service config/includes.chroot/etc/systemd/system/multi-user.target.wants/roninos-selftest.service
  install -Dm755 ../tests/vm/selftest/late-driver.sh config/includes.chroot/usr/lib/roninos-selftest/late-driver.sh
  install -Dm644 ../tests/vm/selftest/roninos-late-driver.service config/includes.chroot/etc/systemd/system/roninos-late-driver.service
  install -Dm644 ../tests/vm/selftest/roninos-late-driver-verdict.service config/includes.chroot/etc/systemd/system/roninos-late-driver-verdict.service
  mkdir -p config/includes.chroot/etc/systemd/system/sysinit.target.wants config/includes.chroot/etc/modprobe.d
  # the VM's card loads as nouveau does on a real PC
  sed -n 's/nouveau/bochs/gp' ../packages/roninos-branding/files/modprobe.d/roninos-graphics.conf | grep '^install' > config/includes.chroot/etc/modprobe.d/roninos-late-driver.conf
  ln -sf ../roninos-late-driver.service config/includes.chroot/etc/systemd/system/sysinit.target.wants/roninos-late-driver.service
  mkdir -p config/includes.chroot/etc/systemd/system/graphical.target.wants
  ln -sf ../roninos-late-driver-verdict.service config/includes.chroot/etc/systemd/system/graphical.target.wants/roninos-late-driver-verdict.service
  echo jq > config/package-lists/selftest.list.chroot   # the self-test reads hyprctl's JSON
fi
# A checkout made with a loose umask has files its group can write; in the image they would be too.
chmod -R go-w config/includes.chroot
# Left out of the live system's image: apt's setting that takes no recommended packages, which is for the
# build alone (live-build writes it again after the chroot's hooks; an installed RoninOS takes them, as Debian
# does: owner 25 Dec), Nvidia's packages and the initramfs the stick starts from (it has it in /live). The
# ready-made installed systems have what an installed one needs of them, made from the image by
# config/hooks/normal/0600-installed-system.hook.binary, with these tools.
mkdir -p config/rootfs
printf '%s\n' etc/apt/apt.conf.d/00recommends usr/share/roninos-installer/nvidia 'boot/initrd.img-*' > config/rootfs/excludes
apt-get install -y -qq --no-install-recommends squashfs-tools attr rsync btrfs-progs b3sum >/dev/null
lb build   # auto/build keeps the log in build.log
mkdir -p ../out
mv roninos-amd64.hybrid.iso "../out/roninos-${RONINOS_BATCH:-dev}-amd64.iso"
