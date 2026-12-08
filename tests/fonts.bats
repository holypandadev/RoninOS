#!/usr/bin/env bats
# tools/check-fonts.sh: every font shipped must be listed with a redistributable licence.

@test "a tree with only listed open-licence fonts passes" {
  run tools/check-fonts.sh tests/fixtures/fonts-ok
  [ "$status" -eq 0 ]
}

@test "an unlisted font fails and is named" {
  t=$(mktemp -d); cp tests/fixtures/fonts-ok/SixCaps.ttf "$t/Mystery.ttf"
  printf '| File | Family | Licence | Source |\n|---|---|---|---|\n' > "$t/FONTS-LICENCES.md"
  run tools/check-fonts.sh "$t"
  [ "$status" -eq 1 ]
  [[ "$output" == *"Mystery.ttf"* ]]
}

@test "a font listed with a non-free licence fails" {
  t=$(mktemp -d); cp tests/fixtures/fonts-ok/SixCaps.ttf "$t/"
  printf '| File | Family | Licence | Source |\n|---|---|---|---|\n| SixCaps.ttf | Six Caps | Proprietary | x |\n' > "$t/FONTS-LICENCES.md"
  run tools/check-fonts.sh "$t"
  [ "$status" -eq 1 ]
}

@test "a font whose family is on the denylist fails even if listed as free" {
  t=$(mktemp -d); cp tests/fixtures/fonts-ok/SixCaps.ttf "$t/"
  printf '| File | Family | Licence | Source |\n|---|---|---|---|\n| SixCaps.ttf | Six Caps | OFL-1.1 | x |\n' > "$t/FONTS-LICENCES.md"
  FONT_DENYLIST='Six Caps' run tools/check-fonts.sh "$t"
  [ "$status" -eq 1 ]
}

@test "the upstream shell fonts are rejected" {
  [ -d /roninde-upstream ] || skip "upstream tree not mounted (EXTRA_MOUNTS=<tree>:/roninde-upstream)"
  run tools/check-fonts.sh /roninde-upstream
  [ "$status" -eq 1 ]
  [[ "$output" == *"SFPRODISPLAYREGULAR.OTF"* ]]
}
