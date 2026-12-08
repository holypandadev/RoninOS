#!/usr/bin/env bats
# tools/check-shell-deps.sh: every RoninDE dependency resolves to an installable Debian package.

fixture=tests/fixtures/deps-tree

@test "names come from depends arrays only, without comments or version limits" {
  run tools/check-shell-deps.sh --list "$fixture"
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf 'jq\nmatugen\nripgrep')" ]
}

@test "a name with no map line is reported and fails" {
  m=$(mktemp); printf 'jq\tjq\nripgrep\tripgrep\n' > "$m"
  run env NAME_MAP="$m" tools/check-shell-deps.sh "$fixture"
  [ "$status" -eq 1 ]
  [[ "$output" == *"matugen: not in the name map"* ]]
}

@test "a drop line needs a reason" {
  m=$(mktemp); printf 'jq\tjq\nripgrep\tripgrep\nmatugen\tdrop:\n' > "$m"
  run env NAME_MAP="$m" tools/check-shell-deps.sh "$fixture"
  [ "$status" -eq 1 ]
  [[ "$output" == *"matugen: drop needs a reason"* ]]
}

@test "an ours: line needs the package directory to exist" {
  m=$(mktemp); printf 'jq\tjq\nripgrep\tripgrep\nmatugen\tours:no-such-pkg\n' > "$m"
  run env NAME_MAP="$m" tools/check-shell-deps.sh "$fixture"
  [ "$status" -eq 1 ]
  [[ "$output" == *"matugen: packages/no-such-pkg does not exist"* ]]
}

@test "a Debian name with no install candidate fails" {
  m=$(mktemp); printf 'jq\tjq\nripgrep\tno-such-debian-package-xyz\nmatugen\tdrop:test\n' > "$m"
  run env NAME_MAP="$m" tools/check-shell-deps.sh "$fixture"
  [ "$status" -eq 1 ]
  [[ "$output" == *"ripgrep: no-such-debian-package-xyz has no candidate"* ]]
}

@test "a fully mapped tree passes and prints the Debian dependency list" {
  m=$(mktemp); printf 'jq\tjq\nripgrep\tripgrep\nmatugen\tdrop:test\n' > "$m"
  run env NAME_MAP="$m" tools/check-shell-deps.sh --depends "$fixture"
  [ "$status" -eq 0 ]
  [ "$output" = "jq, ripgrep" ]
}

@test "roninde-deps depends on exactly what the RoninDE tree needs" {
  [ -n "${RONINDE_TREE:-}" ] || skip "set RONINDE_TREE to a RoninDE checkout at the pinned commit"
  want=$(tools/check-shell-deps.sh --depends "$RONINDE_TREE")
  have=$(sed -n '/^Package: roninde-deps/,/^Description/p' packages/roninde-deps/debian/control \
    | sed -n '/^Depends:/,/^Description/p' | grep -v '^Description' | sed 's/^Depends://' | tr -d '\n' \
    | tr ',' '\n' | sed 's/^ *//; s/ *$//' | grep -v '^\${misc:Depends}$' | grep -v '^$' | paste -sd, | sed 's/,/, /g')
  [ "$have" = "$want" ]
}
