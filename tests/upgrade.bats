#!/usr/bin/env bats
# A RoninOS PC on the packages published today updates to these ones the way RoninHub does it
# (apt-get full-upgrade --no-remove): nothing is removed, nothing is left broken, and every package
# RoninOS builds ends at the new version. Audit 2026-12-12: every other test starts from a clean
# install. Needs DEBS=<dir with the candidate .debs> and the network; run as root in the build
# container (it installs the whole desktop into it).

setup() { [ -n "${DEBS:-}" ] || skip "set DEBS to a directory of built packages"; }

@test "a PC on the published packages updates to these with RoninHub's command, removing nothing" {
  export DEBIAN_FRONTEND=noninteractive
  dpkg --add-architecture i386
  sed -i 's/^Components: main$/Components: main contrib non-free non-free-firmware/' /etc/apt/sources.list.d/debian.sources
  printf 'Types: deb\nURIs: http://deb.debian.org/debian\nSuites: trixie-backports\nComponents: main contrib non-free non-free-firmware\nSigned-By: /usr/share/keyrings/debian-archive-keyring.pgp\n' \
    > /etc/apt/sources.list.d/backports.sources
  install -Dm644 packages/roninos-archive-keyring/roninos-archive-keyring.pgp /usr/share/keyrings/roninos-archive-keyring.pgp
  cp packages/roninos-archive-keyring/roninos.sources /etc/apt/sources.list.d/
  apt-get update -qq
  # the published batch's own apt pins come with its roninos-branding
  d=$(mktemp -d); (cd "$d" && apt-get download -qq roninos-branding) && dpkg-deb -x "$d"/roninos-branding_*.deb "$d/x"
  cp "$d"/x/etc/apt/preferences.d/* /etc/apt/preferences.d/
  # as on a RoninOS PC, /etc/os-release is a file of its own (the ISO writes it), not Debian's link
  cp --remove-destination "$(readlink -f /etc/os-release)" /etc/os-release
  run apt-get install -y -qq --no-install-recommends roninos-desktop
  [ "$status" -eq 0 ] || { echo "the published desktop did not install:"; echo "$output" | grep -iE -B2 -A6 'dkms|^E:|returned|Error!' | tail -n 60
    tail -n 25 /var/lib/dkms/*/*/build/make.log 2>/dev/null; false; }

  # the candidate packages, served like the published ones
  R=$(mktemp -d); chmod 755 "$R"; cp "$DEBS"/*.deb "$R"/
  (cd "$R" && dpkg-scanpackages --multiversion . /dev/null > Packages 2>/dev/null)
  # with the published repository's Origin and Label: the backports pins of roninos-branding let
  # a newer kernel or firmware in only from o=RoninOS, so a repository without them keeps the old one
  (cd "$R" && apt-ftparchive -o APT::FTPArchive::Release::Origin=RoninOS -o APT::FTPArchive::Release::Label=RoninOS release . > Release)
  echo "deb [trusted=yes] file:$R ./" > /etc/apt/sources.list.d/candidate.list
  rm /etc/apt/sources.list.d/roninos.sources
  apt-get update -qq
  run apt-get -y -o Dpkg::Options::=--force-confold --no-remove full-upgrade
  [ "$status" -eq 0 ] || { echo "$output" | tail -n 40; false; }
  run apt-get -s -o Dpkg::Options::=--force-confold full-upgrade
  [[ $output == *"0 upgraded, 0 newly installed, 0 to remove and 0 not upgraded"* ]] || { echo "$output" | tail -n 20; false; }
  [ -z "$(dpkg --audit)" ]
  apt-get check -qq
  # every package RoninOS builds that is installed is at the candidate's version
  for f in "$DEBS"/*.deb; do
    p=$(dpkg-deb -f "$f" Package); a=$(dpkg-deb -f "$f" Architecture); v=$(dpkg-deb -f "$f" Version)
    [ "$a" = all ] && q=$p || q=$p:$a
    # only installed ones: dpkg also answers, with no version, for packages it merely knows of
    [ "$(dpkg-query -W -f='${db:Status-Abbrev}' "$q" 2>/dev/null)" = "ii " ] || continue
    have=$(dpkg-query -W -f='${Version}' "$q")
    dpkg --compare-versions "$have" ge "$v" || { echo "$q is $have, not $v"; false; }
  done
}
