#!/bin/bash
# Do the five out-of-tree modules RoninOS installs build against kernel.org 7.3.10 + CachyOS 7.3.10-1 with
# Debian's 7.3.4 config (the own-kernel proposal)? Each through dkms, as the installed system builds it.
# MODE=prepare: against `make modules_prepare` (no Module.symvers: modpost only warns).
# MODE=full: the headers package from a full `make bindeb-pkg`, given as /w/headers.deb.
set -euo pipefail
cd /w; t() { echo "TIME $(date '+%H:%M:%S') $*"; }
apt-get update -qq
apt-get install -y -qq --no-install-recommends build-essential bc bison flex libssl-dev libelf-dev dwarves rsync cpio kmod \
  python3 curl xz-utils ca-certificates zstd dkms >/dev/null 2>&1
get() { curl -sSfL -o "$2" "$1"; echo "$3  $2" | sha256sum -c --quiet -; }
mkdir -p debs
while read -r u s v; do get "$u" "debs/${u##*/}" "$s"; done < <(cat nv620.list nv580.list)
for p in broadcom-sta-dkms xone-dkms v4l2loopback-dkms; do
  f=$(awk -v p="$p" '$0=="Package: "p{s=1} s&&/^Filename:/{print $2} s&&/^SHA256:/{print $2; exit}' Packages | paste -sd' ')
  get "https://github.com/holypandadev/RoninOS/releases/latest/download/${f%% *}" "debs/$p.deb" "${f##* }"
done
t fetched
K=7.3.10-roninos
if [ "$MODE" = prepare ]; then
  [ -d linux-7.3.10 ] || {
    curl -sSfLO https://cdn.kernel.org/pub/linux/kernel/v7.x/linux-7.3.10.tar.xz
    curl -sSfLO https://github.com/CachyOS/linux/releases/download/cachyos-7.3.10-1/cachyos-7.3.10-1.tar.gz
    get "http://deb.debian.org/debian/pool/main/l/linux/linux-base-7.3.4%2bdeb13-amd64_7.3.4-1%7ebpo13%2b1_amd64.deb" img.deb 5663505495b5c90be94af42105c7b28629802516779102dac48d5a00cc00fccf
    dpkg-deb -x img.deb img
    tar -xf linux-7.3.10.tar.xz; mkdir cachy; tar -xzf cachyos-7.3.10-1.tar.gz -C cachy --strip-components=1
    diff -urN --no-dereference linux-7.3.10 cachy > cachy.patch || true
    (cd linux-7.3.10 && patch -p1 -s < ../cachy.patch)
    rm -rf cachy
  }
  cd linux-7.3.10
  cp ../img/usr/lib/modules/7.3.4+deb13-amd64/config .config
  scripts/config --set-str SYSTEM_TRUSTED_KEYS "" --set-str MODULE_SIG_KEY "certs/signing_key.pem" --set-str BUILD_SALT "" -e CACHY --set-str LOCALVERSION "-roninos"
  make olddefconfig >/dev/null; make -s -j"$(nproc)" modules_prepare
  echo "kernel release: $(make -s kernelrelease)"; K=$(make -s kernelrelease)
  cd ..; mkdir -p /lib/modules/$K; ln -sfn /w/linux-7.3.10 /lib/modules/$K/build
  export KBUILD_MODPOST_WARN=1
else
  dpkg -i headers.deb >/dev/null; K=$(ls /lib/modules | head -n 1)
fi
t "kernel $K ready"
for d in debs/*.deb; do dpkg --unpack --force-depends "$d" >/dev/null 2>&1 || dpkg-deb -x "$d" /; done
fail=0
for src in /usr/src/*/dkms.conf; do
  name=$(sed -n 's/^PACKAGE_NAME=["]*\([^"]*\)["]*$/\1/p' "$src" | head -n 1)
  ver=$(sed -n 's/^PACKAGE_VERSION=["]*\([^"]*\)["]*$/\1/p' "$src" | head -n 1)
  [ -n "$name" ] || continue
  dkms add -m "$name" -v "$ver" >/dev/null 2>&1 || true
  if dkms build -m "$name" -v "$ver" -k "$K" > "/w/dkms-$name.log" 2>&1; then
    echo "RESULT ok   $name $ver: $(find /var/lib/dkms/$name/$ver/$K -name '*.ko*' | wc -l) modules"
  else
    echo "RESULT FAIL $name $ver"; fail=1
    cp /var/lib/dkms/$name/$ver/build/make.log "/w/make-$name.log" 2>/dev/null || true
    grep -a -m 15 -E "error:|Error " "/var/lib/dkms/$name/$ver/build/make.log" 2>/dev/null || tail -n 20 "/w/dkms-$name.log"
  fi
done
t done
exit $fail
