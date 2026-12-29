#!/bin/sh
# packages.sh: the packages under test as they are in this system, "PACKAGE <name> <version> <sha256> installed" each.
# Not "installed": another version is there, or the same version from another build (dpkg's own list of its files).
cd /var/tmp || exit 1
for deb in *.deb; do
  [ -e "$deb" ] || exit 1
  name=$(dpkg-deb -f "$deb" Package) version=$(dpkg-deb -f "$deb" Version) state=installed
  [ "$(dpkg-query -W -f='${Version}\n' "$name" 2>/dev/null | head -n 1)" = "$version" ] || state=other-version
  list=/var/lib/dpkg/info/$name.md5sums
  [ -e "$list" ] || list=/var/lib/dpkg/info/$name:amd64.md5sums
  dpkg-deb --ctrl-tarfile "$deb" | tar -xO ./md5sums | cmp -s - "$list" || state=other-build
  if [ "$name" = hyprland ]; then
    [ "$(dpkg-deb --fsys-tarfile "$deb" | tar -xO ./usr/bin/Hyprland | sha256sum)" = "$(sha256sum < /usr/bin/Hyprland)" ] || state=other-file
  fi
  echo "PACKAGE $name $version $(sha256sum < "$deb" | cut -d' ' -f1) $state"
done
