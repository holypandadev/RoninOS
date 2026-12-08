#!/usr/bin/env bats
# Packages RoninOS builds for RoninDE dependencies Debian lacks. Needs DEBS=<dir with built .debs>.

setup_file() { [ -z "${DEBS:-}" ] || apt-get update -qq; }
setup() { [ -n "${DEBS:-}" ] || skip "set DEBS to a directory of built packages"; }

@test "fonts-roninde ships only fonts with a listed open licence, and the families RoninDE names" {
  x=$(mktemp -d); dpkg-deb -x "$DEBS"/fonts-roninde_*_all.deb "$x"
  run tools/check-fonts.sh "$x/usr/share/fonts"
  [ "$status" -eq 0 ]
  dpkg -i "$DEBS"/fonts-roninde_*_all.deb >/dev/null
  for fam in "Rubik" "Readex Pro" "Space Grotesk" "Material Symbols Rounded" "JetBrainsMono Nerd Font"; do
    fc-list : family | grep -q "$fam"
  done
  [ "$(fc-match -f '%{family[0]}' 'JetBrains Mono NF')" = "JetBrainsMono Nerd Font" ]
}

@test "matugen runs on trixie and is the version RoninDE expects" {
  dpkg -i "$DEBS"/matugen_*_amd64.deb >/dev/null
  run matugen --version
  [ "$status" -eq 0 ]
  [[ "$output" == *"4.2.0"* ]]
}

@test "hyprmon runs on trixie" {
  dpkg -i "$DEBS"/hyprmon_*_amd64.deb >/dev/null
  run hyprmon --help
  [[ "$output" == *"hyprmon"* || "$output" == *"Usage"* ]]
}

@test "adw-gtk3 ships light and dark GTK 3 themes" {
  x=$(mktemp -d); dpkg-deb -x "$DEBS"/adw-gtk3_*_all.deb "$x"
  [ -f "$x/usr/share/themes/adw-gtk3/gtk-3.0/gtk.css" ]
  [ -f "$x/usr/share/themes/adw-gtk3-dark/gtk-3.0/gtk.css" ]
}

@test "breeze-plus ships icon themes that build on Breeze" {
  x=$(mktemp -d); dpkg-deb -x "$DEBS"/breeze-plus-icon-theme_*_all.deb "$x"
  grep -q '^Inherits=.*breeze' "$x/usr/share/icons/breeze-plus/index.theme"
  [ -f "$x/usr/share/icons/breeze-plus-dark/index.theme" ]
}

@test "hyprshot and trans are installed as commands" {
  x=$(mktemp -d)
  dpkg-deb -x "$DEBS"/hyprshot_*_all.deb "$x"; dpkg-deb -x "$DEBS"/translate-shell_*_all.deb "$x"
  bash -n "$x/usr/bin/hyprshot"
  [ -x "$x/usr/bin/trans" ]
  apt-get install -y -qq gawk >/dev/null
  run "$x/usr/bin/trans" -V
  [[ "$output" == *"0.9.7.1"* ]]
}

@test "python3-pyaxmlparser imports with the system Python" {
  apt-get install -y -qq "$(readlink -f "$DEBS"/python3-pyaxmlparser_*_all.deb)" >/dev/null
  python3 -c 'from pyaxmlparser.axmlprinter import AXMLPrinter'
}

@test "MicroTeX is where RoninDE runs it, with its resources" {
  x=$(mktemp -d); dpkg-deb -x "$DEBS"/microtex_*_amd64.deb "$x"
  [ -x "$x/opt/MicroTeX/LaTeX" ]
  [ -d "$x/opt/MicroTeX/res" ]
}

@test "Darkly installs a Qt 6 widget style plugin" {
  run dpkg-deb -c "$DEBS"/darkly_*_amd64.deb
  [[ "$output" == *"/qt6/plugins/styles/"* ]]
}

@test "songrec has the listen options RoninDE uses" {
  apt-get install -y -qq "$(readlink -f "$DEBS"/songrec_*_amd64.deb)" >/dev/null
  run songrec listen --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"--audio-device"* ]]
  [[ "$output" == *"--json"* ]]
  [[ "$output" == *"--disable-mpris"* ]]
}

@test "roninde-qtcompat provides Qt.labs.synchronizer for Qt 6.8, both ways" {
  apt-get install -y -qq --no-install-recommends "$(readlink -f "$DEBS"/roninde-qtcompat_*_amd64.deb)" >/dev/null
  apt-get install -y -qq --no-install-recommends qml-qt6 >/dev/null
  QT_QPA_PLATFORM=offscreen run timeout 60 /usr/lib/qt6/bin/qml tests/fixtures/qml/synchronizer.qml
  echo "$output"
  [ "$status" -eq 0 ]
}

@test "roninde-qtcompat provides RectangularShadow (Qt 6.9) for Qt 6.8" {
  apt-get install -y -qq --no-install-recommends "$(readlink -f "$DEBS"/roninde-qtcompat_*_amd64.deb)" qml-qt6 >/dev/null
  QT_QPA_PLATFORM=offscreen run timeout 60 /usr/lib/qt6/bin/qml tests/fixtures/qml/rectangular-shadow.qml
  echo "$output"
  [ "$status" -eq 0 ]
}
