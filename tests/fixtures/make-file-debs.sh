#!/bin/bash
# make-file-debs.sh <dir>: "downloaded" .debs for RoninHub's file tests, built with dpkg-deb.
#   thirdparty-app_1.0_all.deb  depends on app-dummy (from the RoninOS test repo), ships its own
#                               (commented-out) apt source and a launcher
#   arm-only_1.0_arm64.deb      another architecture
#   bash_99_all.deb             claims to be part of the system
#   needs-missing_1.0_all.deb   depends on a package no repo has
#   notes.deb                   plain text with a .deb name
set -euo pipefail
out=$1; mkdir -p "$out"
deb() {  # deb <package> <version> <arch> <depends> <file name>
  local d; d=$(mktemp -d); mkdir -p "$d/DEBIAN"
  printf 'Package: %s\nVersion: %s\nArchitecture: %s\nMaintainer: Example Games <games@example.org>\n' "$1" "$2" "$3" > "$d/DEBIAN/control"
  [ -z "$4" ] || printf 'Depends: %s\n' "$4" >> "$d/DEBIAN/control"
  printf 'Description: Example launcher\n A test package from outside RoninOS.\n' >> "$d/DEBIAN/control"
  if [ "$1" = thirdparty-app ]; then
    mkdir -p "$d/etc/apt/sources.list.d" "$d/usr/share/applications" "$d/usr/bin"
    echo '# deb http://127.0.0.1:9/thirdparty ./' > "$d/etc/apt/sources.list.d/thirdparty-app.list"
    printf '#!/bin/sh\necho third party\n' > "$d/usr/bin/thirdparty-app"; chmod 755 "$d/usr/bin/thirdparty-app"
    printf '[Desktop Entry]\nType=Application\nName=Third Party App\nExec=thirdparty-app\nIcon=thirdparty-app\n' > "$d/usr/share/applications/thirdparty-app.desktop"
  fi
  dpkg-deb --root-owner-group -b "$d" "$out/$5" >/dev/null; rm -rf "$d"
}
deb thirdparty-app 1.0 all app-dummy thirdparty-app_1.0_all.deb
deb arm-only 1.0 arm64 "" arm-only_1.0_arm64.deb
deb bash 99 all "" bash_99_all.deb
deb needs-missing 1.0 all "libdoesnotexist1 (>= 2)" needs-missing_1.0_all.deb
echo "just some notes" > "$out/notes.deb"
