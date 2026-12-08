#!/usr/bin/env bats
# RoninDE as a system package: shell in /usr/share/roninde, user homes only hold links + own files.

sync=packages/roninde/files/roninde-sync-home

setup() {
  SYS=$(mktemp -d); export HOME=$(mktemp -d)
  mkdir -p "$SYS/home/.config/quickshell/ii/modules" "$SYS/home/.config/hypr/hyprland" "$SYS/home/.config/hypr/custom" "$SYS/home/.config/kitty"
  echo shell > "$SYS/home/.config/quickshell/ii/shell.qml"
  echo main > "$SYS/home/.config/hypr/hyprland.lua"
  echo user-default > "$SYS/home/.config/hypr/custom/general.lua"
  echo kitty-default > "$SYS/home/.config/kitty/kitty.conf"
  printf 'linkdir .config/quickshell/ii\nlink .config/hypr/hyprland\nlink .config/hypr/hyprland.lua\ncopy .config/hypr/custom\ncopy .config/kitty\n' > "$SYS/manifest"
  export RONINDE_SYSTEM_DIR=$SYS
}
teardown() { rm -rf "$SYS" "$HOME"; }

@test "a fresh home gets links to the system shell and copies of user-editable files" {
  run "$sync"; [ "$status" -eq 0 ]
  [ -d "$HOME/.config/quickshell/ii" ]
  [ ! -L "$HOME/.config/quickshell/ii" ]
  [ "$(readlink "$HOME/.config/quickshell/ii/shell.qml")" = "$SYS/home/.config/quickshell/ii/shell.qml" ]
  [ "$(readlink "$HOME/.config/quickshell/ii/modules")" = "$SYS/home/.config/quickshell/ii/modules" ]
  [ "$(readlink "$HOME/.config/hypr/hyprland.lua")" = "$SYS/home/.config/hypr/hyprland.lua" ]
  [ ! -L "$HOME/.config/kitty/kitty.conf" ]
  grep -q kitty-default "$HOME/.config/kitty/kitty.conf"
  [ ! -L "$HOME/.config/hypr/custom/general.lua" ]
}

@test "files the user wrote are never touched" {
  "$sync"
  echo mine > "$HOME/.config/kitty/kitty.conf"
  echo widget > "$HOME/.config/quickshell/ii/devices.json"
  echo custom > "$HOME/.config/hypr/custom/general.lua"
  echo kitty-new > "$SYS/home/.config/kitty/kitty.conf"
  run "$sync"; [ "$status" -eq 0 ]
  grep -qx mine "$HOME/.config/kitty/kitty.conf"
  grep -qx widget "$HOME/.config/quickshell/ii/devices.json"
  grep -qx custom "$HOME/.config/hypr/custom/general.lua"
}

@test "a real user file in place of a link is left alone" {
  mkdir -p "$HOME/.config/hypr"; echo mine > "$HOME/.config/hypr/hyprland.lua"
  run "$sync"; [ "$status" -eq 0 ]
  grep -qx mine "$HOME/.config/hypr/hyprland.lua"
}

@test "new system entries appear and removed ones disappear after an update" {
  "$sync"
  echo new > "$SYS/home/.config/quickshell/ii/new.qml"
  rm "$SYS/home/.config/quickshell/ii/shell.qml"
  "$sync"
  [ -L "$HOME/.config/quickshell/ii/new.qml" ]
  [ ! -e "$HOME/.config/quickshell/ii/shell.qml" ]
  [ ! -L "$HOME/.config/quickshell/ii/shell.qml" ]
}

@test "a copy rule inside a linkdir leaves a real, writable file the shell can rewrite" {
  mkdir -p "$SYS/home/.config/hypr/hyprlock"; echo default > "$SYS/home/.config/hypr/hyprlock/colors.conf"
  printf 'linkdir .config/hypr/hyprlock\ncopy .config/hypr/hyprlock/colors.conf\n' > "$SYS/manifest"
  "$sync"
  [ ! -L "$HOME/.config/hypr/hyprlock/colors.conf" ]
  grep -qx default "$HOME/.config/hypr/hyprlock/colors.conf"
  echo generated > "$HOME/.config/hypr/hyprlock/colors.conf"
  echo generated-other > "$HOME/.config/hypr/hyprlock/other.conf"
  run "$sync"; [ "$status" -eq 0 ]
  grep -qx generated "$HOME/.config/hypr/hyprlock/colors.conf"
  grep -qx default "$SYS/home/.config/hypr/hyprlock/colors.conf"
  grep -qx generated-other "$HOME/.config/hypr/hyprlock/other.conf"
}

@test "the manifest makes every directory the shell writes into a real directory" {
  t=$(mktemp -d)
  mkdir -p "$t/.config/quickshell/ii" "$t/.config/hypr/hyprland" "$t/.config/hypr/hyprlock" "$t/.config/hypr/custom" "$t/.local/share/icons"
  touch "$t/.config/hypr/hyprland.lua" "$t/.config/hypr/hyprlock.conf" "$t/.config/hypr/hyprlock/colors.conf"
  run packages/roninde/debian/make-manifest "$t"; rm -rf "$t"
  [ "$status" -eq 0 ]
  echo "$output" | grep -qx "linkdir .config/hypr/hyprland"
  echo "$output" | grep -qx "linkdir .config/hypr/hyprlock"
  echo "$output" | grep -qx "copy .config/hypr/hyprlock/colors.conf"
  echo "$output" | grep -qx "link .config/hypr/hyprland.lua"
  ! echo "$output" | grep -qx "link .config/hypr/hyprland"
}

@test "running twice changes nothing" {
  "$sync"; a=$(cd "$HOME" && find . -printf '%p %l\n' | sort)
  "$sync"; b=$(cd "$HOME" && find . -printf '%p %l\n' | sort)
  [ "$a" = "$b" ]
}

@test "the built package installs the shell system-wide and nothing in /home" {
  [ -n "${RONINDE_DEB:-}" ] || skip "set RONINDE_DEB to a built roninde .deb"
  run dpkg-deb -c "$RONINDE_DEB"; [ "$status" -eq 0 ]
  [[ "$output" == *"./usr/share/roninde/home/.config/quickshell/ii/shell.qml"* ]]
  [[ "$output" == *"./usr/share/roninde/home/.config/hypr/hyprland.lua"* ]]
  [[ "$output" == *"./usr/bin/roninde-session"* ]]
  [[ "$output" == *"./usr/share/wayland-sessions/roninde.desktop"* ]]
  [[ "$output" != *"./home/"* ]]
}

@test "the shell's Python environment imports what the shell needs" {
  [ -n "${RONINDE_DEB:-}" ] || skip "set RONINDE_DEB to a built roninde .deb"
  apt-get update -qq
  # roninde needs roninde-deps and the packages RoninOS builds for it: install from the same build
  d=$(dirname "$(readlink -f "$RONINDE_DEB")")
  debs=(); for f in "$d"/*.deb; do [[ $(basename "$f") == roninos-desktop_* ]] || debs+=("$f"); done
  apt-get install -y -qq --no-install-recommends -t trixie-backports "${debs[@]}" >/dev/null
  /usr/lib/roninde/venv/bin/python -c 'import materialyoucolor, PIL, cv2, gi, cairo, numpy, psutil, loguru, ytmusicapi'
  grep -q '/usr/lib/roninde/venv' /usr/share/roninde/home/.config/hypr/hyprland/env.lua
}
