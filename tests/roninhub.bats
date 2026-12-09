#!/usr/bin/env bats
# RoninHub, the RoninOS store, updates and drivers app. Needs DEBS=<dir with built .debs>.

setup_file() { [ -z "${DEBS:-}" ] || apt-get update -qq; }
setup() { [ -n "${DEBS:-}" ] || skip "set DEBS to a directory of built packages"; }

@test "roninhub installs with its minimal dependencies and starts headless" {
  apt-get install -y -qq "$(readlink -f "$DEBS"/roninhub_*_amd64.deb)" >/dev/null
  run roninhub --version
  [ "$status" -eq 0 ]; [[ "$output" == "roninhub "* ]]
  ! dpkg-deb -f "$DEBS"/roninhub_*_amd64.deb Depends | grep -q python
  apt-get install -y -qq desktop-file-utils appstream >/dev/null
  desktop-file-validate /usr/share/applications/org.roninos.Hub.desktop
  appstreamcli validate --no-net --pedantic /usr/share/metainfo/org.roninos.Hub.metainfo.xml
  [ -f /usr/share/icons/hicolor/scalable/apps/org.roninos.Hub.svg ]
}
