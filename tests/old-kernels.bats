#!/usr/bin/env bats
# Kernels nobody needs any more go by themselves (roninos-desktop's old-kernels, after Debian's daily
# upgrade run). Debian's unattended-upgrades does it only for names like 6.12.9-1-amd64, never for
# RoninOS's 7.3.10.2-roninos (tried 22 Dec: four kernels in, none taken out). Run as root in the build container.

setup_file() {
  export R; R=$(mktemp -d)
  mk() { # <package> <version> <depends>
    mkdir -p "$R/p/DEBIAN"
    printf 'Package: %s\nVersion: %s\nArchitecture: all\nMaintainer: x\nDepends: %s\nDescription: x\n' "$1" "$2" "$3" > "$R/p/DEBIAN/control"
    dpkg-deb -b "$R/p" "$R/$1_$2.deb" >/dev/null; rm -r "$R/p"
  }
  for v in 7.3.8 7.3.9 7.3.10 7.3.11; do k=$v.1-roninos
    mk "linux-image-$k" "$v" dpkg; mk "linux-headers-$k" "$v" dpkg; mk "roninos-nvidia-modules-$k" "$v" "linux-image-$k"
    mk linux-image-roninos "$v" "linux-image-$k"; mk linux-headers-roninos "$v" "linux-headers-$k"
    mk roninos-nvidia-modules "$v" "roninos-nvidia-modules-$k"
  done
  mk roninos-leftover-lib 1 dpkg
}
teardown_file() { rm -rf "$R"; }

setup() {
  W=$(mktemp -d); mkdir "$W/bin"; printf '#!/bin/sh\necho 7.0.0-other\n' > "$W/bin/uname"; chmod +x "$W/bin/uname"
  dpkg -i "$R"/linux-image-[0-9]*.deb "$R"/linux-headers-[0-9]*.deb "$R"/roninos-nvidia-modules-[0-9]*.deb "$R"/roninos-leftover-lib_1.deb \
          "$R"/linux-image-roninos_7.3.11.deb "$R"/linux-headers-roninos_7.3.11.deb "$R"/roninos-nvidia-modules_7.3.11.deb >/dev/null
  apt-mark auto $(dpkg-query -W -f='${Package} ' 'linux-*-7.*-roninos' 'roninos-nvidia-modules-7*' roninos-leftover-lib) >/dev/null
}
teardown() { dpkg --purge --force-depends $(dpkg-query -W -f='${Package} ' 'linux-*-roninos' linux-image-roninos linux-headers-roninos 'roninos-nvidia-modules*' roninos-leftover-lib 2>/dev/null) >/dev/null 2>&1; rm -rf "$W"; }

clean() { PATH="$W/bin:$PATH" RONINHUB_STATE_DIR="$W" packages/roninos-desktop/files/libexec/old-kernels; }
kernels() { dpkg-query -W -f='${db:Status-Abbrev}${Package}\n' "$1-7*-roninos" 2>/dev/null | grep -oP '^i.*\K7\.3\.[0-9]+(?=\.1-roninos)' | sort -V | xargs; }

@test "the two newest kernels stay, with their headers and drivers; older ones go, and nothing else" {
  run clean; echo "$output"; [ "$status" -eq 0 ]
  [ "$(kernels linux-image)" = "7.3.10 7.3.11" ]
  [ "$(kernels linux-headers)" = "7.3.10 7.3.11" ]
  [ "$(kernels roninos-nvidia-modules)" = "7.3.10 7.3.11" ]
  dpkg-query -W -f='${db:Status-Abbrev}' roninos-leftover-lib | grep -q '^ii'
  dpkg-query -W -f='${db:Status-Abbrev}' linux-image-roninos | grep -q '^ii'
  # again: nothing to do
  run clean; [ "$status" -eq 0 ]; [ -z "$output" ]
}

@test "the kernel in use stays, and the one RoninHub kept because the driver was not ready" {
  printf '#!/bin/sh\necho 7.3.8.1-roninos\n' > "$W/bin/uname"; echo 7.3.9.1-roninos > "$W/kernel-kept"
  run clean; echo "$output"; [ "$status" -eq 0 ]
  [ "$(kernels linux-image)" = "7.3.8 7.3.9 7.3.10 7.3.11" ]
  [ "$(kernels roninos-nvidia-modules)" = "7.3.8 7.3.9 7.3.10 7.3.11" ]
}

@test "nothing goes while an update waits for the restart, nor a kernel something else asks for" {
  echo "dms 2.2.1" > "$W/staged"
  run clean; [ "$status" -eq 0 ]; [ "$(kernels linux-image)" = "7.3.8 7.3.9 7.3.10 7.3.11" ]
  rm "$W/staged"; apt-mark manual roninos-nvidia-modules-7.3.8.1-roninos >/dev/null
  run clean; [ "$status" -eq 0 ]; [ "$(kernels linux-image)" = "7.3.8 7.3.10 7.3.11" ]
}

@test "the only kernel there is never goes, whatever runs and even if nothing asks for it any more" {
  dpkg --purge $(dpkg-query -W -f='${Package} ' 'linux-*-7.3.[89]*-roninos' 'linux-*-7.3.10*-roninos' 'roninos-nvidia-modules-7.3.[89]*' 'roninos-nvidia-modules-7.3.10*') >/dev/null
  run clean; echo "$output"; [ "$status" -eq 0 ]; [ "$(kernels linux-image)" = "7.3.11" ]
  # the package that brings the newest kernel gone too: the last one stays
  dpkg --purge linux-image-roninos linux-headers-roninos roninos-nvidia-modules >/dev/null
  run clean; echo "$output"; [ "$status" -eq 0 ]
  [ "$(kernels linux-image)" = "7.3.11" ]
}

@test "it runs after Debian's daily upgrade, and never makes it fail" {
  c=packages/roninos-desktop/files/apt-daily-upgrade.service.d/roninos-old-kernels.conf
  grep -qx 'ExecStartPost=-/usr/lib/roninos/old-kernels' "$c"
  grep -q 'files/apt-daily-upgrade.service.d/roninos-old-kernels.conf usr/lib/systemd/system/apt-daily-upgrade.service.d/' packages/roninos-desktop/debian/install
  grep -q 'files/libexec/old-kernels usr/lib/roninos/' packages/roninos-desktop/debian/install
}
