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

card() { d=$(mktemp -d); touch "$d/card0"; echo "$d"; }   # a /dev/dri with a graphics card in it

@test "the USB stick's first session opens the installer, then the desktop; roninos.desktop skips the installer" {
  s="$BATS_TEST_DIRNAME/../packages/roninos-installer/data/roninos-installer-session"
  bin=$(mktemp -d)
  printf '#!/bin/sh\necho "cage $* first=$RONINOS_INSTALLER_FIRST"\n' > "$bin/cage"
  printf '#!/bin/sh\necho desktop\n' > "$bin/session"
  chmod +x "$bin"/*
  run env PATH="$bin:$PATH" RONINOS_SESSION="$bin/session" RONINOS_CMDLINE="boot=live quiet" RONINOS_DRI="$(card)" sh "$s"
  [ "${lines[0]}" = "cage -s -- /usr/lib/roninos-installer/roninos-installer-one-screen foot --config=/usr/share/roninos-installer/foot.ini --app-id=roninos-installer roninos-installer first=1" ]
  [ "${lines[1]}" = desktop ]
  run env PATH="$bin:$PATH" RONINOS_SESSION="$bin/session" RONINOS_CMDLINE="boot=live roninos.desktop quiet" sh "$s"
  [ "$output" = desktop ]
}

@test "what the installer's screen programs say goes to a file, not to the console behind it, seen while the PC restarts" {
  s="$BATS_TEST_DIRNAME/../packages/roninos-installer/data/roninos-installer-session"
  bin=$(mktemp -d); run_dir=$(mktemp -d)
  printf '#!/bin/sh\necho opened; echo "[EGL] command: eglInitialize, error: x" >&2\n' > "$bin/cage"
  printf '#!/bin/sh\necho desktop; echo said by the desktop >&2\n' > "$bin/session"
  chmod +x "$bin"/*
  run env PATH="$bin:$PATH" XDG_RUNTIME_DIR="$run_dir" RONINOS_SESSION="$bin/session" RONINOS_CMDLINE="boot=live quiet" RONINOS_DRI="$(card)" sh "$s"
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf 'opened\ndesktop\nsaid by the desktop')" ]
  grep -q eglInitialize "$run_dir/roninos-installer/screen.log"
  # a file that cannot be written never keeps the installer from opening
  printf '#!/bin/sh\n/bin/mkdir -p "$4/screen.log"; exec /bin/mkdir "$@"\n' > "$bin/mkdir"; chmod +x "$bin/mkdir"
  run env PATH="$bin:$PATH" XDG_RUNTIME_DIR="$(mktemp -d)" RONINOS_SESSION="$bin/session" RONINOS_CMDLINE="boot=live quiet" RONINOS_DRI="$(card)" sh "$s"
  [ "${lines[-3]}" = opened ]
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

@test "the installer's letters leave room for its lists on a small screen: 13-inch laptops and handhelds (owner 23 Dec: any device)" {
  one="$BATS_TEST_DIRNAME/../packages/roninos-installer/data/roninos-installer-one-screen"
  d=$(mktemp -d); fake_randr "$d"
  printf '#!/bin/sh\necho "$*"\n' > "$d/foot"; chmod +x "$d/foot"
  letters() { # <width> <height> <mm wide> <mm high>: what foot is started with
    screen eDP-1 "$1" "$2" true | sed "s/^{/[{\"physical_size\":{\"width\":$3,\"height\":$4},/;s/$/]/" > "$d/screens"
    PATH="$d:$PATH" SCREENS="$d/screens" RANDR_LOG="$d/log" "$one" foot --app-id=x installer
  }
  # the owner's 27" monitor and a 15.6" laptop's near it: 12 points as always
  [ "$(letters 2560 1440 597 336)" = "--app-id=x installer" ]
  # pixels = height / (36 lines x 1.32), so 36 lines always fit
  [ "$(letters 1920 1080 294 165)" = "-o main.font=JetBrains Mono:pixelsize=22 -o main.dpi-aware=no --app-id=x installer" ]
  [ "$(letters 1280 800 151 94)" = "-o main.font=JetBrains Mono:pixelsize=16 -o main.dpi-aware=no --app-id=x installer" ]
  # upright (800x1280): the width rules, 100 columns
  [ "$(letters 800 1280 94 151)" = "-o main.font=JetBrains Mono:pixelsize=13 -o main.dpi-aware=no --app-id=x installer" ]
  # a screen that says no size: 96 dots per inch, as foot does
  [ "$(letters 1024 600 0 0)" = "-o main.font=JetBrains Mono:pixelsize=12 -o main.dpi-aware=no --app-id=x installer" ]
}

@test "the installer opens all the same when the screens cannot be listed" {
  one="$BATS_TEST_DIRNAME/../packages/roninos-installer/data/roninos-installer-one-screen"
  d=$(mktemp -d); printf '#!/bin/sh\nexit 1\n' > "$d/wlr-randr"; chmod +x "$d/wlr-randr"
  run env PATH="$d:$PATH" "$one" echo app ran
  [ "$status" -eq 0 ]
  [ "$output" = "app ran" ]
}

@test "the installer's package brings hwclock, which sets the PC's clock to local time next to Windows (CI 18 Dec)" {
  # trixie moved hwclock to util-linux-extra; the live system had none, and the clock stayed in UTC
  [ -n "${DEBS:-}" ] || skip "set DEBS to a directory of built packages"
  dpkg-deb -f "$DEBS"/roninos-installer_*_all.deb Depends | tr ',' '\n' | grep -qx ' *util-linux-extra'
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

# a screen with its size in millimetres, as the screen itself reports it (EDID)
sized() { # <name> <width> <height> <mm wide> <mm tall>
  printf '{"name":"%s","enabled":true,"physical_size":{"width":%s,"height":%s},"modes":[{"width":%s,"height":%s,"refresh":60.0,"preferred":true,"current":true}]}' "$1" "$4" "$5" "$2" "$3"
}

@test "a TV beside the monitor never takes the installer, even when it has more pixels: it may be off or in standby (audit 18 Dec)" {
  one="$BATS_TEST_DIRNAME/../packages/roninos-installer/data/roninos-installer-one-screen"
  d=$(mktemp -d); fake_randr "$d"
  # a 55" 4K TV on HDMI and a 27" 1440p monitor on DisplayPort
  echo "[$(sized HDMI-A-1 3840 2160 1210 680),$(sized DP-1 2560 1440 597 336)]" > "$d/screens"
  run env PATH="$d:$PATH" SCREENS="$d/screens" RANDR_LOG="$d/log" "$one" true
  [ "$(cat "$d/log")" = "--output HDMI-A-1 --off" ]
  # a TV that does not give its size, on HDMI, beside a monitor on HDMI that does
  : > "$d/log"; echo "[$(sized HDMI-A-1 3840 2160 0 0),$(sized HDMI-A-2 1920 1080 527 296)]" > "$d/screens"
  run env PATH="$d:$PATH" SCREENS="$d/screens" RANDR_LOG="$d/log" "$one" true
  [ "$(cat "$d/log")" = "--output HDMI-A-1 --off" ]
  # both monitors on HDMI and DisplayPort, neither a TV: DisplayPort, then the most pixels
  : > "$d/log"; echo "[$(sized HDMI-A-1 3840 2160 597 336),$(sized DP-1 1920 1080 527 296)]" > "$d/screens"
  run env PATH="$d:$PATH" SCREENS="$d/screens" RANDR_LOG="$d/log" "$one" true
  [ "$(cat "$d/log")" = "--output HDMI-A-1 --off" ]
  # a laptop with its lid open and a TV: the laptop's own screen
  : > "$d/log"; mkdir -p "$d/lid/LID0"; echo "state:      open" > "$d/lid/LID0/state"
  echo "[$(sized HDMI-A-1 3840 2160 1210 680),$(sized eDP-1 1920 1080 344 194)]" > "$d/screens"
  run env PATH="$d:$PATH" SCREENS="$d/screens" RANDR_LOG="$d/log" RONINOS_LID_STATE="$d/lid/*/state" "$one" true
  [ "$(cat "$d/log")" = "--output HDMI-A-1 --off" ]
  # a laptop whose lid state is not known (no lid file): its own screen is not preferred (review 18 Dec)
  : > "$d/log"; echo "[$(sized eDP-1 2560 1600 344 194),$(sized DP-1 1920 1080 527 296)]" > "$d/screens"
  run env PATH="$d:$PATH" SCREENS="$d/screens" RANDR_LOG="$d/log" RONINOS_LID_STATE="$d/nolid/*/state" "$one" true
  [ "$(cat "$d/log")" = "--output eDP-1 --off" ]
  # the TV alone: it is used
  : > "$d/log"; echo "[$(sized HDMI-A-1 3840 2160 1210 680)]" > "$d/screens"
  run env PATH="$d:$PATH" SCREENS="$d/screens" RANDR_LOG="$d/log" "$one" true
  [ ! -s "$d/log" ]
}

@test "a TV that gives its shape instead of its size (160 x 90 mm) is still a TV (audit 18 Dec)" {
  one="$BATS_TEST_DIRNAME/../packages/roninos-installer/data/roninos-installer-one-screen"
  d=$(mktemp -d); fake_randr "$d"
  for shape in "160 90" "16 9" "160 100" "16 10"; do
    : > "$d/log"; echo "[$(sized HDMI-A-1 3840 2160 $shape),$(sized HDMI-A-2 1920 1080 527 296)]" > "$d/screens"
    run env PATH="$d:$PATH" SCREENS="$d/screens" RANDR_LOG="$d/log" "$one" true
    [ "$(cat "$d/log")" = "--output HDMI-A-1 --off" ] || { echo "$shape: $(cat "$d/log")"; false; }
  done
}

@test "a laptop's own screen chosen and nobody at it: after a while the installer tries the next one, until a key or the mouse is used (audit 18 Dec)" {
  # a laptop with its lid open whose panel is broken, a monitor beside it: the panel is chosen first
  one="$BATS_TEST_DIRNAME/../packages/roninos-installer/data/roninos-installer-one-screen"
  d=$(mktemp -d); fake_randr "$d"; mkdir -p "$d/lid/LID0"; echo "state:      open" > "$d/lid/LID0/state"
  echo "[$(sized eDP-1 1920 1080 344 194),$(sized DP-1 2560 1440 597 336)]" > "$d/screens"
  run env PATH="$d:$PATH" SCREENS="$d/screens" RANDR_LOG="$d/log" RONINOS_LID_STATE="$d/lid/*/state" \
    RONINOS_SCREEN_POLL=0.1 RONINOS_SCREEN_ROTATE=0.5 RONINOS_INSTALLER_INPUT="$d/input" "$one" sleep 1.3
  cat "$d/log"
  [ "$(sed -n 1p "$d/log")" = "--output DP-1 --off" ]
  # then the monitor, then the panel again: every screen in turn
  grep -qx -- "--output eDP-1 --off" "$d/log"
  [ "$(grep -c -- '--output DP-1 --off' "$d/log")" -ge 2 ]
  # a key pressed (the installer touches the file): it stays where it is
  : > "$d/log"; touch "$d/input"
  run env PATH="$d:$PATH" SCREENS="$d/screens" RANDR_LOG="$d/log" RONINOS_LID_STATE="$d/lid/*/state" \
    RONINOS_SCREEN_POLL=0.1 RONINOS_SCREEN_ROTATE=0.5 RONINOS_INSTALLER_INPUT="$d/input" "$one" sleep 1.3
  [ "$(sort -u "$d/log")" = "--output DP-1 --off" ]
  # a monitor chosen over a TV (no laptop panel): it stays, someone reading the first screen keeps it
  : > "$d/log"; rm -f "$d/input"; echo "[$(sized HDMI-A-1 3840 2160 1210 680),$(sized DP-1 2560 1440 597 336)]" > "$d/screens"
  run env PATH="$d:$PATH" SCREENS="$d/screens" RANDR_LOG="$d/log" RONINOS_SCREEN_POLL=0.1 RONINOS_SCREEN_ROTATE=0.5 \
    RONINOS_INSTALLER_INPUT="$d/input" "$one" sleep 1.3
  [ "$(sort -u "$d/log")" = "--output HDMI-A-1 --off" ]
  # one screen: nothing to try
  : > "$d/log"; rm -f "$d/input"; echo "[$(sized DP-1 2560 1440 597 336)]" > "$d/screens"
  run env PATH="$d:$PATH" SCREENS="$d/screens" RANDR_LOG="$d/log" RONINOS_SCREEN_POLL=0.1 RONINOS_SCREEN_ROTATE=0.5 \
    RONINOS_INSTALLER_INPUT="$d/input" "$one" sleep 1
  [ ! -s "$d/log" ]
  # the session tells the installer and the helper where
  grep -q 'export RONINOS_INSTALLER_INPUT="$XDG_RUNTIME_DIR/roninos-installer-input"' \
    "$BATS_TEST_DIRNAME/../packages/roninos-installer/data/roninos-installer-session"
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
  printf '#!/bin/sh\necho "desktop layout=${XKB_DEFAULT_LAYOUT-unset} variant=${XKB_DEFAULT_VARIANT-unset}"\n' > "$bin/session"
  printf '#!/bin/sh\n[ "$1" = -n ] && shift\nexec "$@" >/dev/null\n' > "$bin/sudo"; chmod +x "$bin"/*
  run env PATH="$bin:$PATH" RONINOS_SESSION="$bin/session" RONINOS_CMDLINE="boot=live" RONINOS_DRI="$(card)" XDG_RUNTIME_DIR="$run_dir" \
    RONINOS_KEYBOARD_FILE="$run_dir/kb" RONINOS_KEYBOARD_XKB="${s%/*}/roninos-keyboard-xkb" sh "$s"
  [ "${lines[0]}" = "cage 1 layout=us variant= dir=$run_dir/roninos-installer" ]
  [ "${lines[1]}" = "cage 2 layout=es variant=nodeadkeys dir=$run_dir/roninos-installer" ]
  # "Try RoninOS first" after choosing a keyboard: the live desktop types on it too (VM 17 Dec)
  [ "${lines[2]}" = "desktop layout=es variant=nodeadkeys" ]
  [ ! -e "$run_dir/roninos-installer/keyboard" ]
  # ...and the live system keeps it: logging out of the live desktop no longer goes back to US
  # (greetd's default session reads /etc/default/keyboard; audit 18 Dec)
  [ "$(cat "$run_dir/kb")" = "$(printf 'XKBMODEL="pc105"\nXKBLAYOUT="es"\nXKBVARIANT="nodeadkeys"\nXKBOPTIONS=""\nBACKSPACE="guess"')" ]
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

@test "the desktop opened after the installer asks the check of the stick to stop reading meanwhile (24 Dec)" {
  s="$BATS_TEST_DIRNAME/../packages/roninos-installer/data/roninos-installer-session"
  bin=$(mktemp -d); run_dir=$(mktemp -d)
  printf '#!/bin/sh\n[ ! -e "$RONINOS_INSTALLER_RESTART_DIR/quiet" ] && echo installer\n' > "$bin/cage"
  printf '#!/bin/sh\n[ -e "$XDG_RUNTIME_DIR/roninos-installer/quiet" ] && echo desktop\n' > "$bin/session"
  chmod +x "$bin"/*
  run env PATH="$bin:$PATH" RONINOS_SESSION="$bin/session" RONINOS_CMDLINE="boot=live" RONINOS_DRI="$(card)" XDG_RUNTIME_DIR="$run_dir" sh "$s"
  [ "$output" = "$(printf 'installer\ndesktop')" ]
  # the check looks for it there
  grep -q '"/run/user/\*/roninos-installer/quiet"' "$BATS_TEST_DIRNAME/../packages/roninos-installer/backend/roninos-install-check"
}

@test "the desktop after the installer does not inherit its switches: an installer opened there is the desktop's own (review 17 Dec)" {
  s="$BATS_TEST_DIRNAME/../packages/roninos-installer/data/roninos-installer-session"
  bin=$(mktemp -d); run_dir=$(mktemp -d)
  printf '#!/bin/sh\nexit 0\n' > "$bin/cage"
  printf '#!/bin/sh\necho "dir=${RONINOS_INSTALLER_RESTART_DIR-unset} first=${RONINOS_INSTALLER_FIRST-unset} layout=${XKB_DEFAULT_LAYOUT-unset}"\n' > "$bin/session"
  chmod +x "$bin"/*
  run env -u XKB_DEFAULT_LAYOUT PATH="$bin:$PATH" RONINOS_SESSION="$bin/session" RONINOS_CMDLINE="boot=live" RONINOS_DRI="$(card)" XDG_RUNTIME_DIR="$run_dir" sh "$s"
  # no keyboard chosen: the desktop reads the system's own (/etc/default/keyboard), as before
  [ "$output" = "dir=unset first=unset layout=unset" ]
}

@test "a keyboard that cannot type Latin letters gets English (US) beside it, switched with Alt+Shift (audit 18 Dec)" {
  # the user name needs Latin letters: with Russian alone it could not be typed, nor on the installed
  # system. The list and the rule are Debian's (keyboard-configuration's config).
  k="$BATS_TEST_DIRNAME/../packages/roninos-installer/data/roninos-keyboard-xkb"
  for l in ru ua gr ara il bg by th; do
    run "$k" $l ''
    [ "$status" -eq 0 ]
    [ "$output" = "$(printf 'us,%s\n,\ngrp:alt_shift_toggle' $l)" ] || { echo "$l: $output"; false; }
  done
  run "$k" ru phonetic
  [ "$output" = "$(printf 'us,ru\n,phonetic\ngrp:alt_shift_toggle')" ]
  # Serbian: Cyrillic by default, with its own Latin variant beside it (as Debian does)
  run "$k" rs ''
  [ "$output" = "$(printf 'rs,rs\nlatin,\ngrp:alt_shift_toggle')" ]
  run "$k" rs latin
  [ "$output" = "$(printf 'rs\nlatin\n')" ]
  # Latin keyboards stay alone, with no options
  run "$k" es nodeadkeys
  [ "$output" = "$(printf 'es\nnodeadkeys\n')" ]
  run "$k" us ''
  [ "$output" = "$(printf 'us\n\n')" ]
  # only names, never code
  run "$k" 'ru;x' ''
  [ "$status" -ne 0 ]
}

@test "every keyboard XKB knows that cannot type Latin letters gets English (US) beside it: the list is checked against xkb-data itself (audit 18 Dec)" {
  # Debian's list missed Malay (Jawi, preselected with ms_MY), Arabic (Egypt), N'Ko and others: each
  # layout and variant is compiled, and one typing fewer than 20 of a-z on its first two levels must
  # get "us" first
  k="$BATS_TEST_DIRNAME/../packages/roninos-installer/data/roninos-keyboard-xkb"
  command -v xkbcli >/dev/null || { apt-get update -qq; apt-get install -y -qq --no-install-recommends libxkbcommon-tools xkb-data >/dev/null; }
  lst=/usr/share/X11/xkb/rules/evdev.lst
  count() {  # count LAYOUT VARIANT: how many of a-z the keyboard types on levels 1-2
    xkbcli compile-keymap --layout "$1" --variant "$2" 2>/dev/null | python3 -c '
import re, sys
got = set()
for m in re.finditer(r"key\s+<\w+>\s*\{([^}]*)\}", sys.stdin.read()):
    g = re.search(r"symbols\[\w+\]\s*=\s*\[([^\]]*)\]", m.group(1)) or re.search(r"\[\s*([^\]]*)\]", m.group(1))
    for s in ([x.strip() for x in g.group(1).split(",")][:2] if g else []):
        if len(s) == 1 and s.isascii() and s.isalpha(): got.add(s.lower())
print(len(got))'
  }
  # the count itself: US types all 26, Russian none
  [ "$(count us '')" = 26 ]; [ "$(count ru '')" = 0 ]
  bad=""
  { awk '/^! layout/{f=1;next} /^!/{f=0} f{print $1, ""}' $lst
    awk '/^! variant/{f=1;next} /^!/{f=0} f{sub(":","",$2); print $2, $1}' $lst; } |
  while read -r l v; do
    [ "$l" = custom ] && continue     # never offered (regional.py)
    n=$(count "$l" "$v")
    [ "${n:-0}" -ge 20 ] && continue
    first=$("$k" "$l" "$v" | head -n 1)
    case "$first" in us,*|rs,rs) ;; *) echo "$l($v) types $n Latin letters and gets: $first" ;; esac
  done > "$BATS_TEST_TMPDIR/bad"
  cat "$BATS_TEST_TMPDIR/bad"
  [ ! -s "$BATS_TEST_TMPDIR/bad" ]
}

@test "a language written in Latin letters never preselects a keyboard that cannot type them (audit 18 Dec: Malay got Jawi)" {
  command -v xkbcli >/dev/null || { apt-get update -qq; apt-get install -y -qq --no-install-recommends libxkbcommon-tools xkb-data >/dev/null; }
  [ -s /usr/share/i18n/SUPPORTED ] || { apt-get update -qq; apt-get install -y -qq --no-install-recommends locales >/dev/null; }
  run python3 - "$BATS_TEST_DIRNAME/../packages/roninos-installer/tui" <<'PY'
import subprocess, sys, unicodedata
sys.path.insert(0, sys.argv[1])
from roninos_installer_tui import regional as r
keyboards = r.read_keyboards("/usr/share/X11/xkb/rules/evdev.lst")
langs = r.read_languages("/usr/share/i18n/SUPPORTED", "/usr/share/i18n/locales")
def latin_name(name):
    letters = [c for c in name if c.isalpha()]
    return bool(letters) and all("LATIN" in unicodedata.name(c, "") for c in letters)
cache = {}
def latin_keys(layout, variant):
    if (layout, variant) not in cache:
        km = subprocess.run(["xkbcli", "compile-keymap", "--layout", layout, "--variant", variant],
                            capture_output=True, text=True).stdout
        import re
        got = set()
        for m in re.finditer(r"key\s+<\w+>\s*\{([^}]*)\}", km):
            g = re.search(r"symbols\[\w+\]\s*=\s*\[([^\]]*)\]", m.group(1)) or re.search(r"\[\s*([^\]]*)\]", m.group(1))
            for x in ([y.strip() for y in g.group(1).split(",")][:2] if g else []):
                if len(x) == 1 and x.isascii() and x.isalpha():
                    got.add(x.lower())
        cache[(layout, variant)] = len(got)
    return cache[(layout, variant)]
assert len(langs) > 100, len(langs)
bad = []
for l in langs:
    if not latin_name(l.name) or l.name == l.locale:      # no name of its own (ps_AF): nothing known
        continue
    kb = r.default_keyboard(l.locale, keyboards)
    if latin_keys(*kb) < 20:
        bad.append(f"{l.locale} ({l.name}): {kb}")
print("\n".join(bad))
sys.exit(1 if bad else 0)
PY
  echo "$output"
  [ "$status" -eq 0 ]
}

@test "the installer reopened with a non-Latin keyboard types both: English (US) first, Alt+Shift to switch (audit 18 Dec)" {
  s="$BATS_TEST_DIRNAME/../packages/roninos-installer/data/roninos-installer-session"
  bin=$(mktemp -d); run_dir=$(mktemp -d)
  cat > "$bin/cage" <<SH
#!/bin/sh
n=\$(cat "$bin/n" 2>/dev/null || echo 0); n=\$((n + 1)); echo \$n > "$bin/n"
echo "cage \$n layout=\${XKB_DEFAULT_LAYOUT-unset} variant=\${XKB_DEFAULT_VARIANT-unset} options=\${XKB_DEFAULT_OPTIONS-unset}"
[ \$n = 1 ] && printf 'ru\n\n' > "\$RONINOS_INSTALLER_RESTART_DIR/keyboard"
exit 0
SH
  printf '#!/bin/sh\necho "desktop layout=${XKB_DEFAULT_LAYOUT-unset} variant=${XKB_DEFAULT_VARIANT-unset} options=${XKB_DEFAULT_OPTIONS-unset}"\n' > "$bin/session"; chmod +x "$bin"/*
  run env -u XKB_DEFAULT_OPTIONS PATH="$bin:$PATH" RONINOS_SESSION="$bin/session" RONINOS_CMDLINE="boot=live" RONINOS_DRI="$(card)" XDG_RUNTIME_DIR="$run_dir" \
    RONINOS_KEYBOARD_XKB="$BATS_TEST_DIRNAME/../packages/roninos-installer/data/roninos-keyboard-xkb" sh "$s"
  [ "${lines[0]}" = "cage 1 layout=us variant= options=" ]
  [ "${lines[1]}" = "cage 2 layout=us,ru variant=, options=grp:alt_shift_toggle" ]
  [ "${lines[2]}" = "desktop layout=us,ru variant=, options=grp:alt_shift_toggle" ]
}

@test "the installed system keeps English (US) beside a non-Latin keyboard: /etc/default/keyboard from the same rule (audit 18 Dec)" {
  b="$BATS_TEST_DIRNAME/../packages/roninos-installer/backend/roninos-install"
  k="$BATS_TEST_DIRNAME/../packages/roninos-installer/data/roninos-keyboard-xkb"
  # the install's own lines run (audit 18 Dec: this was a grep): the keyboard rule, then the file
  rule=$(sed -n '/^xkbout=\$(/,/^xkb_layout=/p' "$b")
  write=$(sed -n '/^cat > "\$T\/etc\/default\/keyboard" <<EOF$/,/^EOF$/p' "$b")
  [ "$(wc -l <<<"$rule")" -eq 2 ]
  [ "$(wc -l <<<"$write")" -eq 7 ]
  written() {  # LAYOUT VARIANT -> the /etc/default/keyboard the install writes
    T=$(mktemp -d); mkdir -p "$T/etc/default"
    kb=$1 kbv=$2 RONINOS_KEYBOARD_XKB="$k" T="$T" bash -c "fail() { echo FAIL; exit 1; }; $rule
$write"
    cat "$T/etc/default/keyboard"
  }
  [ "$(written ru "")" = "$(printf 'XKBMODEL="pc105"\nXKBLAYOUT="us,ru"\nXKBVARIANT=","\nXKBOPTIONS="grp:alt_shift_toggle"\nBACKSPACE="guess"')" ]
  [ "$(written es nodeadkeys)" = "$(printf 'XKBMODEL="pc105"\nXKBLAYOUT="es"\nXKBVARIANT="nodeadkeys"\nXKBOPTIONS=""\nBACKSPACE="guess"')" ]
  grep -q 'install -Dm755 data/roninos-keyboard-xkb $(D)/usr/lib/roninos-installer/roninos-keyboard-xkb' \
    "$BATS_TEST_DIRNAME/../packages/roninos-installer/debian/rules"
}

@test "with no graphics (safe graphics, or no driver for the card) the installer runs on the text console, never a black screen (audit 18 Dec)" {
  # Debian's kernel has no simpledrm: with nomodeset there is no /dev/dri, and cage waited forever
  # on a black screen. The installer is a terminal program: it runs on the console itself.
  s="$BATS_TEST_DIRNAME/../packages/roninos-installer/data/roninos-installer-session"
  bin=$(mktemp -d); run_dir=$(mktemp -d); dri=$(mktemp -d)
  printf '#!/bin/sh\necho cage ran\n' > "$bin/cage"
  cat > "$bin/roninos-installer" <<SH
#!/bin/sh
n=\$(cat "$bin/n" 2>/dev/null || echo 0); n=\$((n + 1)); echo \$n > "$bin/n"
echo "installer \$n TERM=\$TERM text=\${RONINOS_INSTALLER_TEXT-unset} layout=\${XKB_DEFAULT_LAYOUT-unset}"
[ \$n = 1 ] && printf 'ru\n\n' > "\$RONINOS_INSTALLER_RESTART_DIR/keyboard"
[ \$n = 3 ] && exit 0
exit 0
SH
  printf '#!/bin/sh\necho "keymap $*"\n' > "$bin/ckbcomp"
  printf '#!/bin/sh\n[ "$1" = -n ] && shift\ncase "$1" in tee) exec "$@" >/dev/null ;; esac\necho "sudo -n $*: $(cat)"\n' > "$bin/sudo"
  printf '#!/bin/sh\necho "desktop ran"\n' > "$bin/session"
  printf '#!/bin/sh\nexit 0\n' > "$bin/udevadm"; printf '#!/bin/sh\nexit 0\n' > "$bin/sleep"
  chmod +x "$bin"/*
  k="$BATS_TEST_DIRNAME/../packages/roninos-installer/data/roninos-keyboard-xkb"
  # the safe graphics entry asks for it on the kernel line
  run env PATH="$bin:$PATH" RONINOS_SESSION="$bin/session" RONINOS_CMDLINE="boot=live roninos.text" RONINOS_DRI="$dri" \
    RONINOS_KEYBOARD_XKB="$k" XDG_RUNTIME_DIR="$run_dir" RONINOS_KEYBOARD_FILE="$run_dir/kb" RONINOS_INSTALLER_TEXT_RUNS=2 sh "$s"
  echo "$output"
  # the kernel's messages would print over the installer (review 18 Dec): errors only
  [ "${lines[0]}" = "sudo -n dmesg -n 1: " ]
  # a font with Greek and Cyrillic letters (audit 18 Dec: "Русский" was not drawn)
  [ "${lines[1]}" = "sudo -n setfont Uni2-VGA16: " ]
  [ "${lines[2]}" = "installer 1 TERM=linux text=1 layout=us" ]
  # the keyboard chosen: the console types on it too (Russian with English beside it)
  [ "${lines[3]}" = "sudo -n loadkeys -q: keymap -layout us,ru -variant , -option grp:alt_shift_toggle" ]
  [ "${lines[4]}" = "installer 2 TERM=linux text=1 layout=us,ru" ]
  [[ $output != *"cage ran"* ]]
  [[ $output != *"desktop ran"* ]]
  # no graphics card driver at all (/dev/dri empty), on the normal entry: the same
  rm -f "$bin/n"
  run env PATH="$bin:$PATH" RONINOS_SESSION="$bin/session" RONINOS_CMDLINE="boot=live" RONINOS_DRI="$dri" \
    RONINOS_KEYBOARD_XKB="$k" XDG_RUNTIME_DIR="$run_dir" RONINOS_KEYBOARD_FILE="$run_dir/kb" RONINOS_INSTALLER_TEXT_RUNS=1 \
    RONINOS_DRI_WAIT=1 sh "$s"
  [ "${lines[2]}" = "installer 1 TERM=linux text=1 layout=us" ]
  [[ $output != *"cage ran"* ]]
  # a graphics driver that shows up a moment late (after udev settled): cage, not text (review 18 Dec)
  rm -f "$bin/n"
  printf '#!/bin/sh\n[ -e "%s/slept" ] && touch "%s/card0"; touch "%s/slept"\n' "$bin" "$dri" "$bin" > "$bin/sleep"
  run env PATH="$bin:$PATH" RONINOS_SESSION="$bin/session" RONINOS_CMDLINE="boot=live" RONINOS_DRI="$dri" \
    RONINOS_KEYBOARD_XKB="$k" XDG_RUNTIME_DIR="$run_dir" sh "$s"
  [ "${lines[0]}" = "cage ran" ]
  rm -f "$dri/card0" "$bin/slept"; printf '#!/bin/sh\nexit 0\n' > "$bin/sleep"
  # an installer that cannot start says so on the screen, instead of a blank screen restarting
  printf '#!/bin/sh\nexit 1\n' > "$bin/roninos-installer"
  run env PATH="$bin:$PATH" RONINOS_SESSION="$bin/session" RONINOS_CMDLINE="boot=live roninos.text" RONINOS_DRI="$dri" \
    RONINOS_KEYBOARD_XKB="$k" XDG_RUNTIME_DIR="$run_dir" RONINOS_INSTALLER_TEXT_RUNS=3 sh "$s"
  [[ $output == *"The installer could not start."* ]]
  # "Close" after a failed install, three times: not an installer that could not start (audit 18 Dec)
  printf '#!/bin/sh\nexit 3\n' > "$bin/roninos-installer"
  run env PATH="$bin:$PATH" RONINOS_SESSION="$bin/session" RONINOS_CMDLINE="boot=live roninos.text" RONINOS_DRI="$dri" \
    RONINOS_KEYBOARD_XKB="$k" XDG_RUNTIME_DIR="$run_dir" RONINOS_INSTALLER_TEXT_RUNS=4 sh "$s"
  [[ $output != *"could not start"* ]]
  # a graphics card: cage, as before
  touch "$dri/card0"; rm -f "$bin/n"
  run env PATH="$bin:$PATH" RONINOS_SESSION="$bin/session" RONINOS_CMDLINE="boot=live" RONINOS_DRI="$dri" \
    RONINOS_KEYBOARD_XKB="$k" XDG_RUNTIME_DIR="$run_dir" sh "$s"
  [ "${lines[0]}" = "cage ran" ]
}

# A real apt against a local batch site that publish-apt.sh fills: roninos-nvidia 1 in the first batch, a new
# batch (with the package's next version) published by the stand-in chroot just before a download, as main's
# "Publish packages" did while PR 76's ISO installed (21 Dec: 404 on the replaced roninos-nvidia_620.70.10+5).
# A batch carries what it replaces, so the race only 404s when carrying could not cover the file: CARRY=no
# publishes at a file limit that leaves no room to carry anything.
publish_race() {   # publish_race <once|always> [CARRY=no]: runs roninos-install-nvidia; leaves $WORK, $status, $output
  WORK=$(mktemp -d); export GNUPGHOME=$(mktemp -d)
  gpg --batch --quiet --pinentry-mode loopback --passphrase '' --quick-gen-key "RoninOS Test Key" ed25519 sign 1d
  export APT_SIGNING_KEY=$(gpg --batch --armor --export-secret-keys)
  gpg --batch --export > "$WORK/key.pgp"; chmod 755 "$WORK"; chmod 644 "$WORK/key.pgp"
  mkpkg() {   # mkpkg <version> <dir>
    local d; d=$(mktemp -d); mkdir -p "$d/DEBIAN"
    printf 'Package: roninos-nvidia\nVersion: %s\nArchitecture: all\nMaintainer: test <t@t>\nDescription: test\n' "$1" > "$d/DEBIAN/control"
    mkdir -p "$2"; dpkg-deb -b "$d" "$2/roninos-nvidia_$1_all.deb" >/dev/null; rm -rf "$d"
  }
  export SITE=$WORK/site PUBLISH="$PWD/tools/publish-apt.sh" MKDIR=$WORK; mkdir -p "$SITE"
  mkpkg 1 "$WORK/b1"; APT_PUBLISH="local:$SITE" tools/publish-apt.sh "$WORK/b1" batch-20261221-1 >/dev/null
  for n in 2 3 4; do mkpkg "$n" "$WORK/b$n"; done
  (cd "$SITE" && exec python3 -m http.server 8772 >/dev/null 2>&1 3>&-) & echo $! > "$WORK/http.pid"
  for _ in $(seq 50); do python3 -c 'import urllib.request; urllib.request.urlopen("http://127.0.0.1:8772/latest/Release")' 2>/dev/null && break; sleep 0.2; done
  echo "deb [signed-by=$WORK/key.pgp] http://127.0.0.1:8772/latest/ ./" > "$WORK/test.list"
  mkdir -p "$WORK/lists/partial" "$WORK/archives/partial"
  printf 'Dir::Etc::SourceList "%s";\nDir::Etc::SourceParts "/nonexistent";\nDir::State::Lists "%s";\nDir::Cache::Archives "%s";\n' \
    "$WORK/test.list" "$WORK/lists" "$WORK/archives" > "$WORK/apt.conf"
  T=$(mktemp -d); mkdir -p "$T/etc" "$T/lib/modules/7.3.4+deb13-amd64/updates/dkms"
  fake=$(mktemp -d); export CALLS="$WORK/calls" T RACE=$1 APT_CONFIG=$WORK/apt.conf MAXF=""
  [ "${2:-}" != CARRY=no ] || MAXF=1
  # chroot stand-in: apt's list reading and downloads are real (this container's apt, the test site); a
  # new batch goes out just before a download (each download with RACE=always); putting it in only logs
  cat > "$fake/chroot" <<'EOS'
#!/bin/bash
shift; while [ "${1#*=}" != "$1" ] || [ "$1" = env ]; do shift; done
echo "$*" >> "$CALLS"
case "$*" in
  "dpkg-query "*) echo bash; exit 0 ;;
  *" update") "$@" >> "$CALLS.update" 2>&1 ;;
  *" -d install "*)
    n=$(( $(ls -d "$SITE"/batch-* | wc -l) + 1 ))
    if [ "$RACE" = always ] || [ "$n" = 2 ]; then
      # python's server says "not modified" for a newer InRelease written within the same second
      sleep 1
      APT_PUBLISH="local:$SITE" APT_PUBLISH_MAX_FILES=${MAXF:-950} "$PUBLISH" "$MKDIR/b$n" "batch-20261221-$n" >/dev/null 2>&1 || exit 9
    fi
    exec "$@" ;;
  *" install "*) touch "$T/lib/modules/7.3.4+deb13-amd64/updates/dkms/nvidia.ko.xz"; exit 0 ;;
esac
exit 0
EOS
  chmod +x "$fake/chroot"
  run env PATH="$fake:$PATH" RONINOS_NVIDIA_OFFLINE=/nonexistent RONINOS_NVIDIA_FLAVOUR=nvidia RONINOS_LIVE_RESOLV=/dev/null \
    RONINOS_SECURE_BOOT=0 bash "$BATS_TEST_DIRNAME/../packages/roninos-installer/backend/roninos-install-nvidia" "$T"
  kill "$(cat "$WORK/http.pid")" 2>/dev/null || true
  echo "$output"; cat "$CALLS"; cat "$CALLS.update" 2>/dev/null
}

@test "a batch published between reading RoninOS's package list and the download: the replaced package is still there, carried (21 Dec)" {
  publish_race once
  [ "$status" -eq 0 ]
  [[ $output != *404* ]]
  [ "$(grep -c ' update$' "$CALLS")" -eq 1 ]
  [ "$(grep -c ' -d install ' "$CALLS")" -eq 1 ]
  ls "$WORK/archives/roninos-nvidia_1_all.deb"                             # the old list's package, from the new batch
  [ ! -e "$T/var/lib/roninos/nvidia-pending" ]
  rm -rf "$WORK" "$T" "$GNUPGHOME"
}

@test "a package a new batch no longer has, even carried: the list is read again and the download tried once more (21 Dec)" {
  publish_race once CARRY=no
  [ "$status" -eq 0 ]
  [[ $output == *404* ]]                                                   # the first download did hit the old batch
  [ "$(grep -c ' update$' "$CALLS")" -eq 2 ]
  [ "$(grep -c ' -d install ' "$CALLS")" -eq 2 ]
  ls "$WORK/archives/roninos-nvidia_2_all.deb"                             # the new batch's package
  [ ! -e "$T/var/lib/roninos/nvidia-pending" ]
  rm -rf "$WORK" "$T" "$GNUPGHOME"
}

@test "one retry only: a download that fails again leaves the driver pending (21 Dec)" {
  publish_race always CARRY=no
  [ "$status" -eq 1 ]
  [ "$(grep -c ' update$' "$CALLS")" -eq 2 ]
  [ "$(grep -c ' -d install ' "$CALLS")" -eq 2 ]
  ! grep -q -- '[^d] install -- roninos-nvidia$' <<<"$(grep -v -- ' -d ' "$CALLS")" || false
  [ "$(cat "$T/var/lib/roninos/nvidia-pending")" = nvidia ]
  rm -rf "$WORK" "$T" "$GNUPGHOME"
}
