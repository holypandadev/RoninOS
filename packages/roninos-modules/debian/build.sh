#!/bin/bash
# Builds each driver's modules with DKMS, as a PC would, for the RoninOS kernel whose headers are installed,
# and packs them where DKMS puts its own (/lib/modules/<kernel>/updates/dkms).
#   roninos-<driver>-modules-<kernel>  the modules, and a mark: which version of the driver they are, and their files
#   roninos-<driver>-modules           depends on the newest kernel's; /etc/dkms/<module>.conf, which DKMS
#                                      reads: it skips a kernel that has the mark, and builds for any other
# Runs only in the build container (tools/build-package.sh), as root.
set -euo pipefail
out=$(realpath "$1")
h=$(dpkg-query -W -f='${Depends}' linux-headers-roninos | grep -oE 'linux-headers-[0-9][^ ]*-roninos'); K=${h#linux-headers-}
[ -e "/lib/modules/$K/build/include" ] || { echo "roninos-modules: no headers of $K" >&2; exit 1; }
who='holypanda.dev <239265931+holypandadev@users.noreply.github.com>'
# never signed: the key would be another in every build, and no PC trusts it (Secure Boot is off)
mkdir -p /etc/dkms/framework.conf.d
printf 'sign_file=/nonexistent\n' > /etc/dkms/framework.conf.d/roninos-build.conf
# Nvidia's 620 source writes who built it, where and when into the modules
export NV_BUILD_USER=roninos NV_BUILD_HOST=roninos DATE="date -u -d @$SOURCE_DATE_EPOCH"

pack() { # <tree>: dates and owners fixed, so the same input gives the same file
  (cd "$1" && find . -type f ! -path './DEBIAN/*' -printf '%P\0' | LC_ALL=C sort -z | xargs -0 md5sum > DEBIAN/md5sums)
  find "$1" -exec touch --no-dereference --date="@$SOURCE_DATE_EPOCH" {} +
  local f; f=$(sed -n 's/^Package: //p' "$1/DEBIAN/control")_$(sed -n 's/^Version: //p' "$1/DEBIAN/control")_amd64.deb
  dpkg-deb --root-owner-group -Zxz -b "$1" "$out/$f"
  dpkg-distaddfile "$f" "$(sed -n 's/^Section: //p' "$1/DEBIAN/control")" optional
}

one() { # <driver> <-dkms package> <section> <what it is> [another driver it cannot be with]
  local name=roninos-$1-modules deb=fetched/$2.deb section=$3 what=$4 other=${5:-} x m v pv t n
  x=$(mktemp -d); dpkg-deb -x "$deb" "$x"
  local c; c=$(echo "$x"/usr/src/*/dkms.conf); n=$(basename "$(dirname "$c")")
  # as DKMS names it: the folder is <module>-<version>
  m=$(bash -c '. "$1" >/dev/null 2>&1; echo "$PACKAGE_NAME"' _ "$c"); v=${n#"$m"-}
  [ -n "$m" ] && [ "$m-$v" = "$n" ] || { echo "roninos-modules: $2 has no $n" >&2; exit 1; }
  pv=$(dpkg-deb -f "$deb" Version)+k${K%-roninos}.$REV
  rm -rf "/usr/src/$n"; cp -a "$x/usr/src/$n" /usr/src/
  [ ! -e "/var/lib/dkms/$m" ] || dkms remove -m "$m" -v "$v" --all >/dev/null 2>&1 || true
  dkms add -m "$m" -v "$v" >/dev/null
  dkms build -m "$m" -v "$v" -k "$K" || { tail -n 60 "/var/lib/dkms/$m/$v/build/make.log" >&2; exit 1; }

  t=debian/pkg/$name-$K; mkdir -p "$t/DEBIAN" "$t/lib/modules/$K/updates/dkms" "$t/usr/share/roninos-modules/$K" "$t/usr/share/doc/$name-$K"
  local ko; for ko in $(find "/var/lib/dkms/$m/$v/$K" -path '*/module/*' -name '*.ko*' | LC_ALL=C sort); do
    cp "$ko" "$t/lib/modules/$K/updates/dkms/"
  done
  # as the kernel's own: it reads xz with this check only
  find "$t/lib/modules" -name '*.ko' -exec xz -T1 --check=crc32 --lzma2=dict=1MiB -6 {} +
  ls "$t/lib/modules/$K/updates/dkms/"*.ko.xz >/dev/null
  for ko in "$t/lib/modules/$K/updates/dkms/"*; do
    [ "$(modinfo -F vermagic "$ko" | cut -d' ' -f1)" = "$K" ] || { echo "roninos-modules: $ko is not for $K" >&2; exit 1; }
  done
  ls "$t/lib/modules/$K/updates/dkms" > "$t/usr/share/roninos-modules/$K/$n"
  cp "$x"/usr/share/doc/*/copyright "$t/usr/share/doc/$name-$K/copyright"
  cat > "$t/DEBIAN/control" <<C
Package: $name-$K
Source: roninos-modules ($REV)
Version: $pv
Architecture: amd64
Maintainer: $who
Section: $section
Priority: optional
Depends: linux-image-$K, kmod${other:+, $2}
${other:+Conflicts: roninos-$other-modules-$K
Replaces: roninos-$other-modules-$K
}Description: $what, built for the kernel $K
 The modules $2 would build on the PC, built already.
C
  # an update configures all of these one after another, and each depmod takes seconds: the first one's index
  # already has every driver unpacked with it, so the others only check it. None goes in the initramfs
  # (made without them, 22 Dec) unless the person asked for one there.
  local kos early; kos=$(ls "$t/lib/modules/$K/updates/dkms" | xargs)
  early=$(ls "$t/lib/modules/$K/updates/dkms" | sed 's/\.ko.*//; s/[-_]/[-_]/g' | paste -sd'|')
  cat > "$t/DEBIAN/postinst" <<C
#!/bin/sh
set -e
d=/lib/modules/$K
if [ "\$1" = configure ] && [ -e \$d/modules.order ]; then
  todo=
  for m in $kos; do grep -q "^updates/dkms/\$m:" \$d/modules.dep 2>/dev/null || todo=1; done
  # something put there since, or an index from the future (the clock was wrong)
  [ -z "\$(find \$d/updates/dkms -cnewer \$d/modules.dep 2>&1; find \$d/modules.dep -newermt now 2>&1)" ] || todo=1
  [ -z "\$todo" ] || depmod -a $K
  if grep -qsE '^[[:space:]]*($early)([[:space:]]|\$)' /etc/initramfs-tools/modules; then
    dpkg-trigger --by-package=$name-$K update-initramfs || true
  fi
fi
C
  printf '#!/bin/sh\nset -e\nif [ "$1" = remove ] && [ -e /lib/modules/%s/modules.order ]; then depmod -a %s || true; fi\n' "$K" "$K" > "$t/DEBIAN/postrm"
  chmod 755 "$t/DEBIAN/postinst" "$t/DEBIAN/postrm"
  pack "$t"

  t=debian/pkg/$name; mkdir -p "$t/DEBIAN" "$t/etc/dkms" "$t/usr/share/doc/$name"
  cat > "$t/etc/dkms/$m.conf" <<C
# RoninOS gives this driver built for its own kernels (roninos-*-modules-<kernel>): DKMS
# skips a kernel that has this very version of it, every file there, and builds it for any other.
if [ -s "/usr/share/roninos-modules/\$kernelver/\$module-\$module_version" ] &&
   (cd "/lib/modules/\$kernelver/updates/dkms" && xargs ls < "/usr/share/roninos-modules/\$kernelver/\$module-\$module_version") >/dev/null 2>&1; then
  BUILD_EXCLUSIVE_KERNEL='^\$'
fi
C
  # not a conffile: dpkg puts those in place only when it configures the package, and the -dkms packages,
  # configured before it, built every module (tried 22 Dec)
  cp "$x"/usr/share/doc/*/copyright "$t/usr/share/doc/$name/copyright"
  cat > "$t/DEBIAN/control" <<C
Package: $name
Source: roninos-modules ($REV)
Version: $pv
Architecture: amd64
Maintainer: $who
Section: $section
Priority: optional
Depends: $name-$K (= $pv)
${other:+Conflicts: roninos-$other-modules
Replaces: roninos-$other-modules
}Description: $what, built for the RoninOS kernel (the newest one)
 Always depends on the modules for the newest RoninOS kernel. DKMS builds them
 only for a kernel that is not RoninOS's.
C
  pack "$t"
  dkms remove -m "$m" -v "$v" --all >/dev/null; rm -rf "/usr/src/$n" "$x"
}

# Nvidia's two: each needs its -dkms package, so changing the driver, which takes that one out, takes its
# modules out too (RoninHub's driver change installs with --no-remove); and the same /etc/dkms/nvidia.conf in
# both, so dpkg has nothing to ask when one replaces the other
one nvidia nvidia-kernel-open-dkms non-free/kernel "Nvidia's 620 driver's kernel modules" nvidia-legacy
one nvidia-legacy nvidia-kernel-dkms non-free/kernel "Nvidia's 580 driver's kernel modules" nvidia
one xone xone-dkms kernel "Xbox Wireless Adapter driver"
one xpadneo xpadneo-dkms kernel "driver of Xbox controllers over Bluetooth"
one v4l2loopback v4l2loopback-dkms kernel "virtual camera driver"
one broadcom broadcom-sta-dkms non-free/kernel "Broadcom WiFi driver"
