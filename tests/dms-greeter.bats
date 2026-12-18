#!/usr/bin/env bats
# dms-greeter: the login screen of installed RoninOS systems. Needs DEBS=<dir with built .debs>.

setup() {
  [ -n "${DEBS:-}" ] || skip "set DEBS to a directory of built packages"
  x=$(mktemp -d); dpkg-deb -x "$DEBS"/dms-greeter_*_amd64.deb "$x"
}

@test "the login screen runs on trixie, is 2.2.0 and starts on Hyprland" {
  run "$x/usr/bin/dms-greeter" version
  [ "$status" -eq 0 ]
  [[ $output == *2.2.0* ]]
  "$x/usr/bin/dms-greeter" --help | grep -q -- '--command'
}

@test "the login screen has its own system user and cache folder, created at install" {
  grep -q '^u greeter ' "$x/usr/lib/sysusers.d/dms-greeter.conf"
  grep -q '^d /var/cache/dms-greeter 0750 greeter greeter' "$x/usr/lib/tmpfiles.d/dms-greeter.conf"
  dpkg-deb -e "$DEBS"/dms-greeter_*_amd64.deb "$x/ctl"
  grep -q 'systemd-sysusers /usr/lib/sysusers.d/dms-greeter.conf' "$x/ctl/postinst"
}

@test "the login screen needs greetd and Hyprland, and carries its MIT licence" {
  dpkg-deb -f "$DEBS"/dms-greeter_*_amd64.deb Depends | grep -q 'greetd'
  dpkg-deb -f "$DEBS"/dms-greeter_*_amd64.deb Depends | grep -q 'hyprland'
  # 2.2 runs its UI in dux-qt-runtime, which RoninOS builds (no quickshell)
  dpkg-deb -f "$DEBS"/dms-greeter_*_amd64.deb Depends | grep -q 'libdux-qt-runtime0 (>= 0.4.85)'
  ! dpkg-deb -f "$DEBS"/dms-greeter_*_amd64.deb Depends | grep -q quickshell || false
  # quickshell used to bring Qt's SVG image plugin and hicolor
  dpkg-deb -f "$DEBS"/dms-greeter_*_amd64.deb Depends | grep -q 'qt6-svg-plugins'
  dpkg-deb -f "$DEBS"/dms-greeter_*_amd64.deb Depends | grep -q 'hicolor-icon-theme'
  grep -q 'MIT License' "$x/usr/share/doc/dms-greeter/LICENSE"
}
