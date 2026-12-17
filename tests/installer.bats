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
  [ "${lines[0]}" = "cage -s -- /usr/lib/roninos-installer/roninos-installer-one-screen foot --config=/usr/share/roninos-installer/foot.ini --app-id=roninos-installer roninos-installer first=1" ]
  [ "${lines[1]}" = desktop ]
  run env PATH="$bin:$PATH" RONINOS_SESSION="$bin/session" RONINOS_CMDLINE="boot=live roninos.desktop quiet" sh "$s"
  [ "$output" = desktop ]
}

# A fake wlr-randr: lists the screens in $SCREENS (JSON, as wlr-randr --json), logs every change.
fake_randr() { # <dir>
  cat > "$1/wlr-randr" <<'SH'
#!/bin/sh
if [ "$1" = --json ]; then cat "$SCREENS"; else echo "$*" >> "$RANDR_LOG"; fi
SH
  chmod +x "$1/wlr-randr"
}
screen() { # <name> <width> <height> <enabled>
  printf '{"name":"%s","enabled":%s,"modes":[{"width":%s,"height":%s,"refresh":60.0,"preferred":true,"current":true}]}' "$1" "$4" "$2" "$3"
}

@test "with two screens the installer shows on the bigger one only, not cut in half across both (owner's PC, 17 Dec)" {
  one="$BATS_TEST_DIRNAME/../packages/roninos-installer/data/roninos-installer-one-screen"
  d=$(mktemp -d); fake_randr "$d"
  echo "[$(screen HDMI-A-1 1920 1080 true),$(screen DP-1 2560 1440 true)]" > "$d/screens"
  run env PATH="$d:$PATH" SCREENS="$d/screens" RANDR_LOG="$d/log" "$one" sh -c 'echo app ran; exit 3'
  [ "$status" -eq 3 ]                        # the installer's own exit status
  [ "$output" = "app ran" ]
  [ "$(cat "$d/log")" = "--output HDMI-A-1 --off" ]
}

@test "a screen plugged in while the installer is open is turned off too; one screen alone is left as it is" {
  one="$BATS_TEST_DIRNAME/../packages/roninos-installer/data/roninos-installer-one-screen"
  d=$(mktemp -d); fake_randr "$d"
  echo "[$(screen eDP-1 1920 1200 true)]" > "$d/screens"
  run env PATH="$d:$PATH" SCREENS="$d/screens" RANDR_LOG="$d/log" RONINOS_SCREEN_POLL=0.2 "$one" \
    sh -c "sleep 0.5; echo '[$(screen eDP-1 1920 1200 true),$(screen HDMI-A-1 1280 720 true)]' > '$d/screens'; sleep 1"
  [ "$status" -eq 0 ]
  [ "$(sort -u "$d/log")" = "--output HDMI-A-1 --off" ]
}

@test "the installer opens all the same when the screens cannot be listed" {
  one="$BATS_TEST_DIRNAME/../packages/roninos-installer/data/roninos-installer-one-screen"
  d=$(mktemp -d); printf '#!/bin/sh\nexit 1\n' > "$d/wlr-randr"; chmod +x "$d/wlr-randr"
  run env PATH="$d:$PATH" "$one" echo app ran
  [ "$status" -eq 0 ]
  [ "$output" = "app ran" ]
}

@test "the installer's package brings wlr-randr and installs the one-screen helper" {
  grep -q 'wlr-randr' "$BATS_TEST_DIRNAME/../packages/roninos-installer/debian/control"
  grep -q 'data/roninos-installer-one-screen $(D)/usr/lib/roninos-installer/roninos-installer-one-screen' \
    "$BATS_TEST_DIRNAME/../packages/roninos-installer/debian/rules"
}

@test "with three screens the installer shows on the biggest one and the other two are turned off" {
  one="$BATS_TEST_DIRNAME/../packages/roninos-installer/data/roninos-installer-one-screen"
  d=$(mktemp -d); fake_randr "$d"
  echo "[$(screen HDMI-A-1 1920 1080 true),$(screen DP-1 3840 2160 true),$(screen DP-2 2560 1440 true)]" > "$d/screens"
  run env PATH="$d:$PATH" SCREENS="$d/screens" RANDR_LOG="$d/log" "$one" true
  [ "$status" -eq 0 ]
  [ "$(sort "$d/log" | tr '\n' ' ')" = "--output DP-2 --off --output HDMI-A-1 --off " ]
}

@test "a laptop with its lid closed shows the installer on the monitor, even when its own screen is bigger (review 17 Dec)" {
  one="$BATS_TEST_DIRNAME/../packages/roninos-installer/data/roninos-installer-one-screen"
  d=$(mktemp -d); fake_randr "$d"; mkdir -p "$d/lid/LID0"
  echo "[$(screen eDP-1 2560 1600 true),$(screen HDMI-A-1 1920 1080 true)]" > "$d/screens"
  echo "state:      closed" > "$d/lid/LID0/state"
  run env PATH="$d:$PATH" SCREENS="$d/screens" RANDR_LOG="$d/log" RONINOS_LID_STATE="$d/lid/*/state" "$one" true
  [ "$(cat "$d/log")" = "--output eDP-1 --off" ]
  : > "$d/log"; echo "state:      open" > "$d/lid/LID0/state"      # lid open: the bigger one, as always
  run env PATH="$d:$PATH" SCREENS="$d/screens" RANDR_LOG="$d/log" RONINOS_LID_STATE="$d/lid/*/state" "$one" true
  [ "$(cat "$d/log")" = "--output HDMI-A-1 --off" ]
  : > "$d/log"; echo "[$(screen eDP-1 2560 1600 true)]" > "$d/screens"; echo "state:      closed" > "$d/lid/LID0/state"
  run env PATH="$d:$PATH" SCREENS="$d/screens" RANDR_LOG="$d/log" RONINOS_LID_STATE="$d/lid/*/state" "$one" true
  [ ! -s "$d/log" ]                                      # its own screen alone stays on, lid or not
}

@test "an answer from wlr-randr it cannot read never stops the installer" {
  one="$BATS_TEST_DIRNAME/../packages/roninos-installer/data/roninos-installer-one-screen"
  d=$(mktemp -d); fake_randr "$d"
  for bad in '[{"name":"DP-1","enabled":true,"modes":[{"width":null,"height":1080,"current":true}]}]' '["DP-1"]' '{"DP-1":1}'; do
    echo "$bad" > "$d/screens"
    run env PATH="$d:$PATH" SCREENS="$d/screens" RANDR_LOG="$d/log" "$one" sh -c 'echo app ran; exit 4'
    [ "$status" -eq 4 ] || { echo "$bad: $output"; false; }
    [ "$output" = "app ran" ]
  done
}

@test "a keyboard chosen in the installer reopens cage with that keyboard, so the password is typed on it (owner 17 Dec)" {
  s="$BATS_TEST_DIRNAME/../packages/roninos-installer/data/roninos-installer-session"
  bin=$(mktemp -d); run_dir=$(mktemp -d)
  # the first cage: the installer asks for Spanish and closes; the second: it finishes
  cat > "$bin/cage" <<SH
#!/bin/sh
n=\$(cat "$bin/n" 2>/dev/null || echo 0); n=\$((n + 1)); echo \$n > "$bin/n"
echo "cage \$n layout=\${XKB_DEFAULT_LAYOUT-unset} variant=\${XKB_DEFAULT_VARIANT-unset} dir=\$RONINOS_INSTALLER_RESTART_DIR"
[ \$n = 1 ] && printf 'es\nnodeadkeys\n' > "\$RONINOS_INSTALLER_RESTART_DIR/keyboard"
exit 0
SH
  printf '#!/bin/sh\necho "desktop layout=${XKB_DEFAULT_LAYOUT-unset} variant=${XKB_DEFAULT_VARIANT-unset}"\n' > "$bin/session"; chmod +x "$bin"/*
  run env PATH="$bin:$PATH" RONINOS_SESSION="$bin/session" RONINOS_CMDLINE="boot=live" XDG_RUNTIME_DIR="$run_dir" sh "$s"
  [ "${lines[0]}" = "cage 1 layout=us variant= dir=$run_dir/roninos-installer" ]
  [ "${lines[1]}" = "cage 2 layout=es variant=nodeadkeys dir=$run_dir/roninos-installer" ]
  # "Try RoninOS first" after choosing a keyboard: the live desktop types on it too (VM 17 Dec)
  [ "${lines[2]}" = "desktop layout=es variant=nodeadkeys" ]
  [ ! -e "$run_dir/roninos-installer/keyboard" ]
}

@test "the screen kept is turned on before the others go off, so there is never no screen at all (review 17 Dec)" {
  one="$BATS_TEST_DIRNAME/../packages/roninos-installer/data/roninos-installer-one-screen"
  d=$(mktemp -d); fake_randr "$d"
  echo "[$(screen eDP-1 2560 1600 true),$(screen HDMI-A-1 1920 1080 false)]" > "$d/screens"
  printf 'state:      closed\n' > "$d/lid"
  run env PATH="$d:$PATH" SCREENS="$d/screens" RANDR_LOG="$d/log" RONINOS_LID_STATE="$d/lid" "$one" true
  [ "$status" -eq 0 ]
  [ "$(cat "$d/log")" = "$(printf -- '--output HDMI-A-1 --on\n--output eDP-1 --off')" ]
}

@test "the desktop after the installer does not inherit its switches: an installer opened there is the desktop's own (review 17 Dec)" {
  s="$BATS_TEST_DIRNAME/../packages/roninos-installer/data/roninos-installer-session"
  bin=$(mktemp -d); run_dir=$(mktemp -d)
  printf '#!/bin/sh\nexit 0\n' > "$bin/cage"
  printf '#!/bin/sh\necho "dir=${RONINOS_INSTALLER_RESTART_DIR-unset} first=${RONINOS_INSTALLER_FIRST-unset} layout=${XKB_DEFAULT_LAYOUT-unset}"\n' > "$bin/session"
  chmod +x "$bin"/*
  run env -u XKB_DEFAULT_LAYOUT PATH="$bin:$PATH" RONINOS_SESSION="$bin/session" RONINOS_CMDLINE="boot=live" XDG_RUNTIME_DIR="$run_dir" sh "$s"
  # no keyboard chosen: the desktop reads the system's own (/etc/default/keyboard), as before
  [ "$output" = "dir=unset first=unset layout=unset" ]
}
