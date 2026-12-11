#!/usr/bin/env bats
# Packages RoninOS builds because Debian lacks them or has too old a version. Needs DEBS=<dir with built .debs>.

setup_file() { [ -z "${DEBS:-}" ] || apt-get update -qq; }
setup() { [ -n "${DEBS:-}" ] || skip "set DEBS to a directory of built packages"; }

@test "matugen runs on trixie and is the version DMS expects" {
  dpkg -i "$DEBS"/matugen_*_amd64.deb >/dev/null
  run matugen --version
  [ "$status" -eq 0 ]
  [[ "$output" == *"4.2.0"* ]]
}

@test "adw-gtk3 ships light and dark GTK 3 themes" {
  x=$(mktemp -d); dpkg-deb -x "$DEBS"/adw-gtk3_*_all.deb "$x"
  [ -f "$x/usr/share/themes/adw-gtk3/gtk-3.0/gtk.css" ]
  [ -f "$x/usr/share/themes/adw-gtk3-dark/gtk-3.0/gtk.css" ]
}

@test "Darkly installs a Qt 6 widget style plugin" {
  run dpkg-deb -c "$DEBS"/darkly_*_amd64.deb
  [[ "$output" == *"/qt6/plugins/styles/"* ]]
}

@test "game-devices-udev lets the person at the PC use controllers, wheels and VR gear, nobody else" {
  x=$(mktemp -d); dpkg-deb -x "$DEBS"/game-devices-udev_*_all.deb "$x"
  r="$x/usr/lib/udev/rules.d"
  for v in 8bitdo sony nintendo microsoft valve thrustmaster logitech; do [ -f "$r/71-$v-gdu.rules" ]; done
  ! grep -rq 'MODE="0666"' "$r" || false        # never world-writable
  [ -z "$(grep -rL uaccess "$r")" ]              # every rule grants access through the seat (uaccess)
  grep -q 'MIT License' "$x/usr/share/doc/game-devices-udev/copyright"
}

@test "Zed installs as the desktop's code editor and starts" {
  DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "$(realpath "$DEBS"/zed_*_amd64.deb)" >/dev/null
  run runuser -u nobody -- env HOME=/tmp zed --version   # Zed refuses to run as root
  [ "$status" -eq 0 ]
  [[ "$output" == *"1.32.0"* ]]
  grep -qx 'Exec=zed %U' /usr/share/applications/dev.zed.Zed.desktop
  [ -f /usr/share/icons/hicolor/512x512/apps/zed.png ]
  ls /usr/share/doc/zed/licenses.md* >/dev/null   # dh_compress gzips it
}

@test "Decibels installs as GNOME's audio player and opens audio files" {
  DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "$(realpath "$DEBS"/decibels_*_all.deb)" >/dev/null
  d=/usr/share/applications/org.gnome.Decibels.desktop
  grep -q '^Exec=org.gnome.Decibels' "$d"
  grep -q '^MimeType=.*audio/mpeg;' "$d"
  [ -x /usr/bin/org.gnome.Decibels ]
  ls /usr/share/org.gnome.Decibels/org.gnome.Decibels.src.gresource >/dev/null
  # every GNOME library it imports is installed
  dpkg -s gjs libadwaita-1-0 gir1.2-gstreamer-1.0 gir1.2-gst-plugins-bad-1.0 >/dev/null
}

@test "PeaZip installs as the archive manager and finds every library it links" {
  DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "$(realpath "$DEBS"/peazip_*_amd64.deb)" libqt6widgets6 libqt6printsupport6 >/dev/null
  [ -x /usr/lib/peazip/peazip ]
  ! ldd /usr/lib/peazip/peazip | grep -q 'not found' || false
  [ -x /usr/lib/peazip/res/bin/7z/7z ]
  grep -q '^MimeType=.*application/zip;' /usr/share/applications/peazip.desktop
}
