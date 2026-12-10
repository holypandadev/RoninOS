#!/usr/bin/env bats
# roninos-session: the RoninOS desktop session (Hyprland + DMS) and its first-login defaults.
# Needs DEBS=<dir with built .debs>.

setup_file() { command -v jq >/dev/null || { apt-get update -qq && apt-get install -y -qq jq >/dev/null; }; }

setup() {
  [ -n "${DEBS:-}" ] || skip "set DEBS to a directory of built packages"
  x=$(mktemp -d); dpkg-deb -x "$DEBS"/roninos-session_*_all.deb "$x"
  home=$(mktemp -d)
}

setup_home() { HOME="$home" RONINOS_SESSION_DIR="$x/usr/share/roninos/session" "$x/usr/bin/roninos-session-setup"; }

@test "the login screen offers a RoninOS session that starts Hyprland" {
  grep -q '^Exec=roninos-session$' "$x/usr/share/wayland-sessions/roninos.desktop"
  grep -q '^Name=RoninOS$' "$x/usr/share/wayland-sessions/roninos.desktop"
  sh -n "$x/usr/bin/roninos-session"
  grep -q 'roninos-session-setup' "$x/usr/bin/roninos-session"
  grep -q 'start-hyprland\|Hyprland' "$x/usr/bin/roninos-session"
}

@test "a new user gets the owner's DMS look: Umbrella colours, Frame bar, compact dock, Katana" {
  setup_home
  s="$home/.config/dms/settings.json"
  [ "$(jq -r .customThemeFile "$s")" = /usr/share/roninos/dms/roninos-theme.json ]
  [ "$(jq -r .currentThemeName "$s")" = custom ]
  [ "$(jq -r .frameEnabled "$s")" = true ]
  [ "$(jq -r '.dockConfigs[0].mode' "$s")" = compact ]
  [ "$(jq -r '.dockConfigs[0].smartAutoHide' "$s")" = true ]
  [ "$(jq -r '.barConfigs[0].leftWidgets[0].launcherLogoMode' "$s")" = os ]
  [ "$(jq -r '.dark.primary' "$x/usr/share/roninos/dms/roninos-theme.json")" = "#b8101a" ]
  [ "$(jq -r .wallpaperPath "$home/.local/state/dms/session.json")" = /usr/share/backgrounds/roninos/RoninOS-Wallpaper-4K-Katana.png ]
  [ -f "$home/.config/dms/.changelog-2.1" ]
  ! grep -rq '/home/ronin' "$home/.config/dms" "$home/.local/state/dms"
}

@test "the dock starts with Helium, RoninHub, Terminal, Files and Settings pinned" {
  setup_home
  [ "$(jq -c .dockPins.dock "$home/.local/state/dms/session.json")" = '["helium","org.roninos.Hub","org.gnome.Terminal","org.gnome.Nautilus","dms_settings"]' ]
}

@test "setup never overwrites what the user already has" {
  mkdir -p "$home/.config/dms" "$home/.config/hypr"
  echo '{"mine":true}' > "$home/.config/dms/settings.json"
  echo '-- mine' > "$home/.config/hypr/hyprland.lua"
  setup_home
  [ "$(cat "$home/.config/dms/settings.json")" = '{"mine":true}' ]
  [ "$(cat "$home/.config/hypr/hyprland.lua")" = '-- mine' ]
  setup_home   # runs on every login
}

@test "Hyprland starts the session target that starts DMS, with Hatter icons and the Bibata cursor" {
  setup_home
  h="$home/.config/hypr/hyprland.lua"
  grep -q 'systemctl --user start hyprland-session.target' "$h"
  [ "$(readlink "$x/usr/lib/systemd/user/graphical-session.target.wants/dms.service")" = ../dms.service ]
  grep -q 'BindsTo=graphical-session.target' "$x/usr/lib/systemd/user/hyprland-session.target"
  grep -rq 'Bibata' "$home/.config/hypr"
  grep -rq 'Hatter' "$home/.config/hypr"
}

@test "title bars only on windows that do not draw their own (no double bars)" {
  setup_home
  t="$home/.config/hypr/roninos/titlebars.lua"
  [ -f "$t" ]
  for app in discord helium Nautilus Terminal quickshell; do
    grep -q "$app" "$t"
  done
}

@test "the whole Hyprland config runs: it calls nothing Hyprland's Lua does not have" {
  # 2026-12-10: a call to an undefined is_file_exists in titlebars.lua stopped the config with an
  # error banner. hyprland.lua requires every other file, so running it runs them all.
  setup_home
  command -v lua5.4 >/dev/null || { apt-get update -qq; DEBIAN_FRONTEND=noninteractive apt-get install -y -qq lua5.4 >/dev/null; }
  cd "$home/.config/hypr"
  run lua5.4 -e "package.path='./?.lua;'..package.path" "$BATS_TEST_DIRNAME/fixtures/hl-stub.lua" hyprland.lua
  echo "$output"
  [ "$status" -eq 0 ]
}

hyprdump() {
  command -v lua5.4 >/dev/null || { apt-get update -qq; DEBIAN_FRONTEND=noninteractive apt-get install -y -qq lua5.4 >/dev/null; }
  (cd "$home/.config/hypr" && lua5.4 -e "package.path='./?.lua;'..package.path" "$BATS_TEST_DIRNAME/fixtures/hl-dump.lua" hyprland.lua)
}

@test "windows have no border; the active one is opaque, the others slightly see-through" {
  setup_home
  out=$(hyprdump); echo "$out"
  grep -qx 'border_size=0' <<<"$out"
  grep -qx 'active_opacity=1.0' <<<"$out"
  grep -qx 'inactive_opacity=0.92' <<<"$out"
  # DMS regenerates dms/layout.lua from its own setting: that must say 0 too
  [ "$(jq .hyprlandLayoutBorderSize "$home/.config/dms/settings.json")" = 0 ]
}

@test "title bars look like KDE's Breeze: centred title, minimize, maximize and close icons" {
  setup_home
  out=$(hyprdump); echo "$out"
  grep -qx 'bar_text_align=center' <<<"$out"
  # added right to left: close, maximize, minimize
  grep -qx 'buttons=✕ ⌃ ⌄' <<<"$out"
}
