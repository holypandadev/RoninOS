#!/usr/bin/env bats
# Packages RoninOS builds because Debian lacks them or has too old a version. Needs DEBS=<dir with built .debs>.

setup_file() { [ -z "${DEBS:-}" ] || apt-get update -qq; }
setup() { [ -n "${DEBS:-}" ] || skip "set DEBS to a directory of built packages"; }
# the version versions.toml pins: the daily check moves it there, the tests follow
pinned() { python3 -c 'import sys,tomllib;print(tomllib.load(open("versions.toml","rb"))[sys.argv[1]][sys.argv[2]]["version"])' "$1" "$2"; }

@test "matugen runs on trixie and is the version DMS expects" {
  dpkg -i "$DEBS"/matugen_*_amd64.deb >/dev/null
  run matugen --version
  [ "$status" -eq 0 ]
  [[ "$output" == *"$(pinned files matugen)"* ]]
}

@test "adw-gtk3 ships light and dark GTK 3 themes" {
  x=$(mktemp -d); dpkg-deb -x "$DEBS"/adw-gtk3_*_all.deb "$x"
  [ -f "$x/usr/share/themes/adw-gtk3/gtk-3.0/gtk.css" ]
  [ -f "$x/usr/share/themes/adw-gtk3-dark/gtk-3.0/gtk.css" ]
}

@test "Qt draws an icon with a clipPath without a black square, and one without it as before (26 Dec: Adwaita's trash)" {
  DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends python3-pyqt6 python3-pyqt6.qtsvg "$(realpath "$DEBS"/libqt6svg6_*_amd64.deb)" >/dev/null
  [[ "$(dpkg-query -W -f '${Version}' libqt6svg6)" == *+roninos13+* ]]
  QT_QPA_PLATFORM=offscreen run python3 - <<'PY'
import sys
from PyQt6.QtCore import QByteArray
from PyQt6.QtGui import QGuiApplication, QImage, QPainter
from PyQt6.QtSvg import QSvgRenderer
app = QGuiApplication(sys.argv)
def corner_and_centre(body):
    r = QSvgRenderer(QByteArray(('<svg xmlns="http://www.w3.org/2000/svg" width="64" height="64" viewBox="0 0 64 64">' + body + '</svg>').encode()))
    im = QImage(64, 64, QImage.Format.Format_ARGB32); im.fill(0)
    p = QPainter(im); r.render(p); p.end()
    return im.pixelColor(2, 2).name(im.pixelColor(2, 2).NameFormat.HexArgb), im.pixelColor(32, 32).name(im.pixelColor(32, 32).NameFormat.HexArgb)
clip = '<clipPath id="c"><rect width="64" height="64"/><path d="M0 0h64v64h-64z"/></clipPath>'
dot = '<circle cx="32" cy="32" r="10" fill="#00ff00"/>'
print(*corner_and_centre(clip), *corner_and_centre(clip + dot), *corner_and_centre('<g clip-path="url(#c)">' + dot + '</g>' + clip),
      *corner_and_centre('<rect width="8" height="8"/>' + dot))
PY
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$output" = "#00000000 #00000000 #00000000 #ff00ff00 #00000000 #ff00ff00 #ff000000 #ff00ff00" ]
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
  [[ "$output" == *"$(pinned files zed)"* ]]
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

@test "uv installs: any Python version, including the newest, without touching the system's" {
  DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "$(realpath "$DEBS"/uv_*_amd64.deb)" >/dev/null
  run uv --version; [ "$status" -eq 0 ]; [[ "$output" == "uv $(pinned pkg uv)"* ]]
  run uvx --version; [ "$status" -eq 0 ]
}

@test "fnm installs, and the first node, npm or npx downloads the latest Node LTS" {
  DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "$(realpath "$DEBS"/fnm_*_amd64.deb)" >/dev/null
  run fnm --version; [ "$status" -eq 0 ]; [[ "$output" == "fnm $(pinned pkg fnm)" ]]
  for c in node npm npx corepack; do [ -x /usr/lib/fnm/first-use/$c ]; done
  grep -q 'fnm env --use-on-cd --shell fish' /usr/share/fish/vendor_conf.d/fnm.fish
  grep -q 'fnm env --use-on-cd --shell bash' /etc/profile.d/fnm.sh
  # the first-use commands come after fnm's own, so an installed Node always wins
  grep -q 'set -gx PATH $PATH /usr/lib/fnm/first-use' /usr/share/fish/vendor_conf.d/fnm.fish
  grep -qx 'PATH=${PATH}:/usr/lib/fnm/first-use' /usr/lib/environment.d/60-fnm.conf
  bash -n /usr/lib/fnm/first-use/node
  # the first node really installs Node LTS and runs
  h=$(mktemp -d)
  run env HOME="$h" PATH="/usr/bin:/bin:/usr/lib/fnm/first-use" node -e 'console.log("node ok")'
  [ "$status" -eq 0 ]; [[ "$output" == *"node ok"* ]]
  run env HOME="$h" PATH="/usr/bin:/bin:/usr/lib/fnm/first-use" npm --version
  [ "$status" -eq 0 ]
}

@test "the first-use node keeps the default Node someone chose" {
  x=$(mktemp -d); dpkg-deb -x "$DEBS"/fnm_*_amd64.deb "$x"
  b=$(mktemp -d)
  # a stand-in fnm: lists $LIST, logs every call
  printf '#!/bin/sh\necho "$*" >> %s/log\ncase "$1" in list) printf "$LIST";; esac\nexit 0\n' "$b" > "$b/fnm"; chmod 755 "$b/fnm"
  # Node 22 chosen as default, 24 also installed: nothing changes the default
  : > "$b/log"; LIST='* v22.1.0 default\n* v24.0.0\n' PATH="$b:$PATH" "$x/usr/lib/fnm/first-use/node" -v
  ! grep -q '^default' "$b/log" || false
  grep -qx 'exec --using=default node -v' "$b/log"
  # Node installed but no default yet: the newest becomes the default
  : > "$b/log"; LIST='* v22.1.0\n* v24.0.0\n' PATH="$b:$PATH" "$x/usr/lib/fnm/first-use/node" -v
  grep -qx 'default v24.0.0' "$b/log"
  # nothing installed: install the LTS, make it the default
  : > "$b/log"; LIST='' PATH="$b:$PATH" "$x/usr/lib/fnm/first-use/npm" -v 2>/dev/null
  grep -qx 'install --lts' "$b/log"
}

@test "Go installs at its newest release, and fetches newer toolchains a project asks for" {
  DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "$(realpath "$DEBS"/roninos-go_*_amd64.deb)" >/dev/null
  run go version; [ "$status" -eq 0 ]; [[ "$output" == "go version go$(pinned pkg roninos-go) linux/amd64" ]]
  [ "$(go env GOTOOLCHAIN)" = auto ]
  d=$(mktemp -d); printf 'package main\n\nimport "fmt"\n\nfunc main() { fmt.Println("hi") }\n' > "$d/m.go"
  [ "$(cd "$d" && GOCACHE=$d/c go run m.go)" = hi ]
  [ -z "$(gofmt -l "$d/m.go")" ]
}

@test "every package RoninOS builds says its licence, in /usr/share/doc/<package>/" {
  missing=""
  for p in $(sed -n 's/^Package: *//p' "$BATS_TEST_DIRNAME"/../packages/*/debian/control); do
    for f in "$DEBS/${p}"_*.deb; do
      [ -e "$f" ] || continue
      dpkg-deb -c "$f" > "$BATS_TEST_TMPDIR/list"
      grep -qiE "\./usr/share/doc/$p/(copyright|licen[cs]es?(\.md)?)" "$BATS_TEST_TMPDIR/list" || missing="$missing $p"
    done
  done
  echo "no licence:$missing"
  [ -z "$missing" ]
}
