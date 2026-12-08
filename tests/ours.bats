#!/usr/bin/env bats
# Packages RoninOS builds for RoninDE dependencies Debian lacks. Needs DEBS=<dir with built .debs>.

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
