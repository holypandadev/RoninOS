#!/usr/bin/env bats
# The text installer: its own tests (pytest), run with what its package pulls in. Needs DEBS=<dir with built .debs>.

setup_file() {
  [ -n "${DEBS:-}" ] || return 0
  apt-get update -qq
  DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends \
    "$(readlink -f "$DEBS"/python3-textual-image_*_all.deb)" "$(readlink -f "$DEBS"/roninos-installer_*_all.deb)" \
    python3-pytest python3-pytest-asyncio locales tzdata >/dev/null
}
needs_debs() { [ -n "${DEBS:-}" ] || skip "set DEBS to a directory of built packages"; }

@test "the installer's package pulls in everything it needs to start" {
  needs_debs
  run python3 -c 'import sys; sys.path.insert(0, "/usr/lib/roninos-installer/tui"); import roninos_installer_tui.app, textual_image.widget'
  [ "$status" -eq 0 ] || { echo "$output"; false; }
}

@test "the text installer's own tests pass" {
  needs_debs
  cd "$BATS_TEST_DIRNAME/../packages/roninos-installer/tui"
  run env PYTHONDONTWRITEBYTECODE=1 python3 -m pytest -q
  [ "$status" -eq 0 ] || { echo "$output" | tail -n 40; false; }
}

@test "the USB stick's first session opens the installer, then the desktop; roninos.desktop skips the installer" {
  s="$BATS_TEST_DIRNAME/../packages/roninos-installer/data/roninos-installer-session"
  bin=$(mktemp -d)
  printf '#!/bin/sh\necho "cage $* first=$RONINOS_INSTALLER_FIRST"\n' > "$bin/cage"
  printf '#!/bin/sh\necho desktop\n' > "$bin/session"
  chmod +x "$bin"/*
  run env PATH="$bin:$PATH" RONINOS_SESSION="$bin/session" RONINOS_CMDLINE="boot=live quiet" sh "$s"
  [ "${lines[0]}" = "cage -s -- foot --config=/usr/share/roninos-installer/foot.ini --app-id=roninos-installer roninos-installer first=1" ]
  [ "${lines[1]}" = desktop ]
  run env PATH="$bin:$PATH" RONINOS_SESSION="$bin/session" RONINOS_CMDLINE="boot=live roninos.desktop quiet" sh "$s"
  [ "$output" = desktop ]
}
