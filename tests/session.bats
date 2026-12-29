#!/usr/bin/env bats
# roninos-session: the RoninOS desktop session (Hyprland + DMS) and its first-login defaults.
# Needs DEBS=<dir with built .debs>.

setup_file() {
  # jq, and a real dconf for the look each desktop keeps
  for p in jq pgrep dconf dbus-run-session; do command -v "$p" >/dev/null || missing=1; done
  [ -n "${missing:-}" ] || return 0
  apt-get update -qq && apt-get install -y -qq --no-install-recommends jq procps dconf-cli dconf-service dbus >/dev/null
}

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

@test "a new user gets the owner's DMS look: Umbrella colours, the Frame look (full bar, 3 px frame, dock), compact dock, Katana" {
  setup_home
  s="$home/.config/dms/settings.json"
  [ "$(jq -r .customThemeFile "$s")" = /usr/share/roninos/dms/roninos-theme.json ]
  [ "$(jq -r .currentThemeName "$s")" = custom ]
  [ "$(jq -r .frameEnabled "$s")" = true ]   # owner 23 Dec: Frame is the default, with a 3 px frame
  [ "$(jq -r .frameThickness "$s")" = 3 ]
  [ "$(jq -r '.barConfigs[] | select(.id == "default") | .island' "$s")" = null ]
  [ "$(jq -r '.dockConfigs[0].mode' "$s")" = compact ]
  [ "$(jq -r '.dockConfigs[0].smartAutoHide' "$s")" = true ]   # owner 2026-12-10: keep auto-hide; the edge brings it back
  [ "$(jq -r '.barConfigs[0].leftWidgets[0].launcherLogoMode' "$s")" = os ]
  [ "$(jq -r '.dark.primary' "$x/usr/share/roninos/dms/roninos-theme.json")" = "#cc1822" ]
  [ "$(jq -r .wallpaperPath "$home/.local/state/dms/session.json")" = /usr/share/backgrounds/roninos/RoninOS-Wallpaper-4K-Katana.png ]
  [ -f "$home/.config/dms/.changelog-2.1" ]
  ! grep -rq '/home/ronin' "$home/.config/dms" "$home/.local/state/dms" || false
}

@test "panels and pop-ups start at 80% opacity with a 48 px background blur; title bars stay as they are (owner 19 Dec)" {
  setup_home
  s="$home/.config/dms/settings.json"
  [ "$(jq -r .popupTransparency "$s")" = 0.8 ]   # Settings > Theme > Surfaces: opacity
  [ "$(jq -r .blurEnabled "$s")" = true ]          # ... Background blur
  [ "$(jq -r .blurStrength "$s")" = 48 ]
  # DMS's own windows (Settings), whose title bars broke see-through, stay opaque: they no longer
  # follow the surfaces (Settings > Floating windows > Override); their inner layers stay as before
  [ "$(jq -r .floatingWindowSyncGlobal "$s")" = false ]
  [ "$(jq -r .floatingWindowTransparency "$s")" = 1 ]
  [ "$(jq -r .floatingWindowForegroundTransparency "$s")" = 0.5 ]
  # the bar keeps following the surfaces' style (DMS compares it with the opacity only when migrating)
  [ "$(jq -r '.barConfigs[0].followInterfaceStyle' "$s")" = true ]
  # Hyprland's title bars keep their own solid colour: no opacity or blur rule touches them
  out=$(hyprdump); grep -qx 'bar_color=rgb(272c31) text=rgb(fcfcfc)' <<<"$out"
}

@test "the dock starts with Firefox, RoninHub, Terminal, Files and Settings pinned" {
  setup_home
  [ "$(jq -c .dockPins.dock "$home/.local/state/dms/session.json")" = '["firefox","org.roninos.Hub","org.gnome.Terminal","org.gnome.Nautilus","dms_settings"]' ]
}

@test "the power menu offers Hibernate, which DMS shows only when the kernel can hibernate" {
  # DMS's own list leaves Hibernate out; it shows it when /sys/power/state says "disk", which the
  # kernel says only with Secure Boot off (lockdown) and RoninOS only with a swap file to resume from
  setup_home
  [ "$(jq -c .powerMenuActions "$home/.config/dms/settings.json")" = '["reboot","logout","poweroff","lock","suspend","hibernate","restart"]' ]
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

@test "a default the user never changed follows RoninOS's updates; one they changed stays theirs" {
  # audit 2026-12-12: defaults were copied once, so a fix (the keyboard in hyprland.lua) never reached
  # existing accounts
  d=$(mktemp -d); cp -a "$x/usr/share/roninos/session/." "$d/"
  run_setup() { HOME="$home" RONINOS_SESSION_DIR="$d" "$x/usr/bin/roninos-session-setup"; }
  run_setup
  echo '-- my keys' >> "$home/.config/hypr/roninos/keys.lua"            # the user edits one file
  echo '-- RoninOS fix' >> "$d/home/.config/hypr/roninos/windows.lua"    # an update changes two defaults
  echo '-- RoninOS fix' >> "$d/home/.config/hypr/roninos/keys.lua"
  run_setup
  [ "$(tail -n 1 "$home/.config/hypr/roninos/windows.lua")" = '-- RoninOS fix' ]   # untouched: updated
  [ "$(tail -n 1 "$home/.config/hypr/roninos/keys.lua")" = '-- my keys' ]          # changed: kept
  # an account from before setup kept records (roninos-session < 0.1.7, audit 2026-12-13): a file
  # equal to a default RoninOS shipped then follows the update; any other file stays the user's
  old=$(sha256sum < "$d/home/.config/hypr/roninos/snap.lua" | cut -d' ' -f1)
  printf '# earlier defaults\n%s  .config/hypr/roninos/snap.lua\n' "$old" > "$d/past-defaults"
  echo '-- RoninOS fix 2' >> "$d/home/.config/hypr/roninos/snap.lua"
  echo '-- RoninOS fix 2' >> "$d/home/.config/hypr/roninos/titlebars.lua"
  echo '-- mine' >> "$home/.config/hypr/hyprland.lua"
  echo '-- RoninOS fix 2' >> "$d/home/.config/hypr/hyprland.lua"
  rm -f "$home/.local/state/roninos/session-defaults"
  run_setup
  [ "$(tail -n 1 "$home/.config/hypr/roninos/snap.lua")" = '-- RoninOS fix 2' ]        # shipped once: updated
  [ "$(tail -n 1 "$home/.config/hypr/roninos/titlebars.lua")" != '-- RoninOS fix 2' ]  # not known: left
  [ "$(tail -n 1 "$home/.config/hypr/hyprland.lua")" = '-- mine' ]
  # paths in the home (qt6ct) are filled in, and that copy still counts as unchanged
  sed -i '1i # RoninOS fix' "$d/home/.config/qt6ct/qt6ct.conf"
  rm -f "$home/.config/qt6ct/qt6ct.conf"; run_setup
  echo '# RoninOS fix 3' >> "$d/home/.config/qt6ct/qt6ct.conf"; run_setup
  tail -n 1 "$home/.config/qt6ct/qt6ct.conf" | grep -qx '# RoninOS fix 3'
  ! grep -q '@HOME@' "$home/.config/qt6ct/qt6ct.conf" || false
}

@test "the defaults earlier RoninOS versions shipped are known, so accounts from then get updates" {
  f="$x/usr/share/roninos/session/past-defaults"
  [ -s "$f" ]
  ! grep -v '^#' "$f" | grep -vE '^[0-9a-f]{64}  \.[a-z]' || false
  for p in .config/hypr/hyprland.lua .config/hypr/roninos/keys.lua .config/dms/settings.json .config/qt6ct/qt6ct.conf; do
    grep -q "  $p\$" "$f" || { echo "no earlier default of $p"; false; }
  done
}

# Any desktop starts graphical-session.target: in KDE or GNOME there would be two panels (owner 25 Dec: only in Hyprland).
@test "nothing of the shell is tied to other desktops' sessions" {
  [ ! -e "$x/usr/lib/systemd/user/graphical-session.target.wants" ]
  for u in dms roninos-first-login roninos-early-wallpaper roninos-power-key; do
    [ "$(readlink "$x/usr/lib/systemd/user/hyprland-session.target.wants/$u.service")" = "../$u.service" ] || { echo "$u"; return 1; }
  done
}

# Logged into KDE 3 s after RoninOS's session was cut, systemd had started the panel again and it came up there (25 Dec).
@test "what belongs to the session goes when its Hyprland goes, and is not started again without it" {
  p="$x/usr/libexec/roninos/hyprland-session"; r=$(mktemp -d); mkdir -p "$r/bin" "$r/hypr/one"
  printf '#!/bin/sh\n[ "$2" = show-environment ] && exec cat "%s/env"\necho "$@" >> "%s/log"\n[ "$3" != xdg-desktop-portal-gtk.service ] || [ "$(grep -c gtk "%s/log")" -gt 1 ]\n' "$r" "$r" "$r" >"$r/bin/systemctl"; chmod +x "$r/bin/systemctl"
  hs() { XDG_RUNTIME_DIR="$r" PATH="$r/bin:$PATH" HYPRLAND_INSTANCE_SIGNATURE="${sig-one}" "$p" "$@"; }
  printf 'PATH=/bin\nLANG=C\n' >"$r/roninos-environment"
  printf 'PATH=/bin\nLANG=C\nQT_QPA_PLATFORMTHEME=qt6ct\nHYPRLAND_INSTANCE_SIGNATURE=one\nSSH_AUTH_SOCK=/s\nMINE=$'"'"'a b'"'"'\n' >"$r/env"
  run hs alive; [ "$status" -eq 1 ]
  # a Hyprland: both sockets, and what it says is read
  perl -MIO::Socket::UNIX -e '$d=shift; @s=map { IO::Socket::UNIX->new(Local=>"$d/$_",Listen=>5) } ".socket.sock",".socket2.sock"; $SIG{PIPE}="IGNORE"; $c=$s[1]->accept; for (1..200) { syswrite $c,"x"x4096 } open F,">$d/read"; close F; sleep 60' "$r/hypr/one" 3>&- & h=$!
  for i in $(seq 50); do [ -S "$r/hypr/one/.socket2.sock" ] && break; sleep .1; done
  hs alive
  (sig='' hs alive)
  run env sig=gone XDG_RUNTIME_DIR="$r" HYPRLAND_INSTANCE_SIGNATURE=gone "$p" alive; [ "$status" -eq 1 ]
  hs end 3>&- & e=$!
  for i in $(seq 50); do [ -e "$r/hypr/one/read" ] && break; sleep .1; done
  [ -e "$r/hypr/one/read" ]
  [ ! -e "$r/log" ]
  kill -9 $h; wait $e
  run hs alive; [ "$status" -eq 1 ]
  grep -q '^--user --no-block .*stop hyprland-session.target' "$r/log"
  grep -q '^--user --no-block stop dms.service roninos-snap.service' "$r/log"
  grep -qx -- '--user unset-environment HYPRLAND_INSTANCE_SIGNATURE MINE QT_QPA_PLATFORMTHEME' "$r/log"
  # Hyprland drops whoever reads its events too slowly, and lives on: nothing is stopped until it is gone
  rm "$r/log" "$r"/hypr/one/.s* "$r/hypr/one/read"
  perl -MIO::Socket::UNIX -e '$d=shift; $a=IO::Socket::UNIX->new(Local=>"$d/.socket.sock",Listen=>50); $b=IO::Socket::UNIX->new(Local=>"$d/.socket2.sock",Listen=>5); for (1,2) { $c=$b->accept; close $c } unlink "$d/.socket2.sock"; close $b; open F,">$d/read"; close F; sleep 60' "$r/hypr/one" 3>&- & h=$!
  for i in $(seq 50); do [ -S "$r/hypr/one/.socket2.sock" ] && break; sleep .1; done
  hs end 3>&- & e=$!
  for i in $(seq 50); do [ -e "$r/hypr/one/read" ] && break; sleep .1; done
  [ -e "$r/hypr/one/read" ]
  sleep 1.5
  kill -0 $e
  [ ! -e "$r/log" ]
  kill -9 $h; wait $e
  grep -q 'stop hyprland-session.target' "$r/log"
  # after a crash start-hyprland starts another one: the session goes on, with the panel back and told about it
  rm "$r/log" "$r"/hypr/one/.s*; mkdir "$r/hypr/two"
  printf '#!/bin/sh\nsleep 60\n' >"$r/bin/start-hyprland"; chmod +x "$r/bin/start-hyprland"; "$r/bin/start-hyprland" 3>&- & w=$!
  sleep .5
  hs end 3>&- & e=$!
  sleep 1
  [ ! -e "$r/log" ]
  perl -MIO::Socket::UNIX -e '$d=shift; @s=map { IO::Socket::UNIX->new(Local=>"$d/$_",Listen=>50) } ".socket.sock",".socket2.sock"; sleep 60' "$r/hypr/two" 3>&- & h=$!
  # it answers before it has finished starting: its display is written last
  sleep 1
  [ ! -e "$r/log" ]
  printf '5\n' > "$r/hypr/two/hyprland.lock"; sleep .7
  [ ! -e "$r/log" ]
  printf '5\nwayland-7\n' > "$r/hypr/two/hyprland.lock"
  # GTK's portal fails while there is no display, and every app then waits two minutes for it (28 Dec): it is started
  # again, twice if the first one only joins a start that was already failing
  for i in $(seq 50); do [ "$(wc -l < "$r/log" 2>/dev/null)" = 4 ] && break; sleep .1; done
  sleep .5
  [ "$(cat "$r/log")" = "--user set-environment HYPRLAND_INSTANCE_SIGNATURE=two WAYLAND_DISPLAY=wayland-7
--user --no-block start dms.service roninos-snap.service roninos-power-key.service
--user start xdg-desktop-portal-gtk.service
--user start xdg-desktop-portal-gtk.service" ]
  sed -i 's/SIGNATURE=one/SIGNATURE=two/' "$r/env"
  kill -0 $e
  kill -9 $w $h; wait $e
  grep -q 'stop hyprland-session.target' "$r/log"
  sed -i 's/SIGNATURE=two/SIGNATURE=one/' "$r/env"
  # what the manager had is not known: only Hyprland's own are taken out
  rm "$r/log" "$r/roninos-environment"; hs end
  grep -qx -- '--user unset-environment HYPRLAND_INSTANCE_SIGNATURE' "$r/log"
  # another Hyprland is there already: its session is left alone
  rm "$r/log"; sed -i 's/SIGNATURE=one/SIGNATURE=two/' "$r/env"; hs end
  [ ! -e "$r/log" ]
  for u in dms roninos-snap; do grep -qx 'ExecCondition=/usr/libexec/roninos/hyprland-session alive' "$x/usr/lib/systemd/user/$u.service.d/05-roninos-session.conf"; done
  [ "$(readlink "$x/usr/lib/systemd/user/hyprland-session.target.wants/roninos-session-end.service")" = ../roninos-session-end.service ]
  grep -qx 'ExecStart=/usr/libexec/roninos/hyprland-session end' "$x/usr/lib/systemd/user/roninos-session-end.service"
  ! grep -q '^PartOf' "$x/usr/lib/systemd/user/roninos-session-end.service" || false
  # noted before Hyprland adds its own
  awk '/roninos-environment/ { a = NR } /^exec systemd-cat/ { b = NR } END { exit !(a && a < b) }' "$x/usr/bin/roninos-session"
}

# KDE and GNOME run under the same graphical-session.target: stopped with RoninOS's, the one open on another console
# closed, with what was not saved in it, and one signed into right after RoninOS fell back to the login screen (28 Dec).
@test "leaving RoninOS, and signing in to it, leaves another desktop of the same person running" {
  p="$x/usr/libexec/roninos/hyprland-session"; r=$(mktemp -d); mkdir -p "$r/bin" "$r/hypr/one"
  cat > "$r/bin/systemctl" <<EOL
#!/bin/sh
case "\$*" in
  *show-environment) exec cat "$r/env";;
  *list-jobs*) echo x >> "$r/jobs"; [ "\$(wc -l < "$r/jobs")" -gt "\${JOBS:-0}" ] || echo "12 graphical-session.target stop waiting";;
  *) echo "\$@" >> "$r/log";;
esac
EOL
  chmod +x "$r/bin/systemctl"
  hs() { : > "$r/log"; : > "$r/jobs"; env XDG_RUNTIME_DIR="$r" PATH="$r/bin:$PATH" HYPRLAND_INSTANCE_SIGNATURE=one WAYLAND_DISPLAY=wayland-1 XDG_CURRENT_DESKTOP=Hyprland QT_QPA_PLATFORMTHEME=qt6ct "$@"; cat "$r/log"; }
  # what it had before: a GNOME open on another console
  printf 'PATH=/bin\nWAYLAND_DISPLAY=wayland-0\nXDG_CURRENT_DESKTOP=GNOME\nNOTE=$'"'"'it\\'"'"'s a\\tb'"'"'\n' >"$r/roninos-environment"
  printf 'PATH=/bin\nHYPRLAND_INSTANCE_SIGNATURE=one\nWAYLAND_DISPLAY=wayland-1\nXDG_CURRENT_DESKTOP=Hyprland\nQT_QPA_PLATFORMTHEME=qt6ct\nMINE=1\nNOTE=2\n' >"$r/env"
  for step in end clear; do
    hs "$p" $step
    ! grep -q 'graphical-session.target' "$r/log" || false
    grep -q -- '--job-mode=ignore-dependencies stop hyprland-session.target$' "$r/log"
    # it does not stop while one of these that requires it runs; the portal and the apps opened here would stay with the other desktop
    for u in dms roninos-snap roninos-power-key roninos-first-login roninos-early-wallpaper xdg-desktop-portal-hyprland; do
      grep -q "stop .*\b$u.service" "$r/log" || { echo "$u"; false; }
    done
    grep -qx -- '--user --no-block stop roninos-app-\*.scope app-roninos-\*.scope' "$r/log"
  done
  # leaving does not wait; before the shell starts, or Plasma, what is on its way down is
  hs "$p" end; ! grep 'stop' "$r/log" | grep -v -- '--no-block' || false
  hs JOBS=3 "$p" clear; [ "$(wc -l < "$r/jobs")" -eq 4 ]
  # the variables go back to that GNOME's
  hs "$p" end
  grep -qx -- '--user unset-environment HYPRLAND_INSTANCE_SIGNATURE MINE QT_QPA_PLATFORMTHEME' "$r/log"
  grep -qx -- "--user set-environment NOTE=it's a	b WAYLAND_DISPLAY=wayland-0 XDG_CURRENT_DESKTOP=GNOME" "$r/log"
  # a desktop that started later put its own: they are left, and only what is still this session's goes
  sed -i 's/^WAYLAND_DISPLAY=.*/WAYLAND_DISPLAY=wayland-2/; s/^XDG_CURRENT_DESKTOP=.*/XDG_CURRENT_DESKTOP=KDE/' "$r/env"
  hs "$p" end
  grep -qx -- '--user unset-environment HYPRLAND_INSTANCE_SIGNATURE QT_QPA_PLATFORMTHEME' "$r/log"
  ! grep -q ' set-environment' "$r/log" || false
}

@test "Hyprland itself does not stop the desktop's target on its way out, and the shell starts all the same (28 Dec)" {
  # Hyprland 0.57 stops graphical-session.target as it exits, when it was the one to start ours: the GNOME open on
  # another console closed. Its own switch turns both off: hyprland.lua starts the target, hyprland-session stops it.
  bin=$(mktemp -d); mkdir -p "$bin/h/.config/hypr"
  printf '#!/bin/sh\necho "target=$HYPRLAND_NO_SD_TARGET"\n' > "$bin/start-hyprland"
  printf '#!/bin/sh\nshift 2; exec "$@"\n' > "$bin/systemd-cat"
  printf '#!/bin/sh\nexit 0\n' | tee "$bin/roninos-session-setup" > "$bin/systemctl"
  chmod +x "$bin"/*
  sed "s|/usr/bin/roninos-session-setup|$bin/roninos-session-setup|" "$x/usr/bin/roninos-session" > "$bin/session"
  enter() { env -u HYPRLAND_NO_SD_TARGET -u XDG_CONFIG_HOME HOME="$bin/h" XDG_RUNTIME_DIR="$bin" PATH="$bin:/usr/bin:/bin" RONINOS_IM_CONFIG=/nonexistent "$@" sh "$bin/session"; }
  # a hyprland.lua somebody changed and that is still the old one: there Hyprland has to start the target, or no shell
  setup_home
  cp "$home/.config/hypr/hyprland.lua" "$bin/new.lua"
  sed 's,/usr/libexec/roninos/hyprland-session clear,true,' "$bin/new.lua" > "$bin/h/.config/hypr/hyprland.lua"
  [ "$(enter)" = "target=" ]
  rm "$bin/h/.config/hypr/hyprland.lua"
  [ "$(enter)" = "target=" ]
  cp "$bin/new.lua" "$bin/h/.config/hypr/hyprland.lua"
  [ "$(enter)" = "target=1" ]
  # with it set, hyprland.lua still starts the target
  HOME="$home" HYPRLAND_NO_SD_TARGET=1 HL_RUN=hyprland.start hyprdump | grep -q 'systemctl --user start hyprland-session.target'
}

@test "Hyprland does not open a window of its own in the KDE of another console (28 Dec)" {
  # It draws on the graphics card and looks for a Wayland desktop to open in besides; with no name given libwayland tries
  # wayland-0, KDE's. A black window covered the document open there, and RoninOS had a screen too many.
  bin=$(mktemp -d)
  printf '#!/bin/sh\necho "display=${WAYLAND_DISPLAY-unset}"\n' > "$bin/start-hyprland"
  printf '#!/bin/sh\nshift 2; exec "$@"\n' > "$bin/systemd-cat"
  printf '#!/bin/sh\nexit 0\n' | tee "$bin/roninos-session-setup" > "$bin/systemctl"
  chmod +x "$bin"/*
  sed "s|/usr/bin/roninos-session-setup|$bin/roninos-session-setup|" "$x/usr/bin/roninos-session" > "$bin/session"
  enter() { env -u WAYLAND_DISPLAY HOME="$bin/h" XDG_RUNTIME_DIR="$bin" PATH="$bin:/usr/bin:/bin" RONINOS_IM_CONFIG=/nonexistent "$@" sh "$bin/session"; }
  [ "$(enter)" = "display=roninos-none" ]
  [ "$(enter WAYLAND_DISPLAY=wayland-0)" = "display=roninos-none" ]
}

# With Hyprland's switch only hyprland.lua starts the shell: one with a mistake in it, or safe mode after a crash before
# there was a desktop, which reads another file, left a screen with no panel, just when it is needed (28 Dec).
@test "a session whose hyprland.lua does not get to start the shell has its panel all the same" {
  p="$x/usr/libexec/roninos/hyprland-session"; r=$(mktemp -d); mkdir -p "$r/bin" "$r/hypr/other" "$r/hypr/one"
  cat > "$r/bin/systemctl" <<EOL
#!/bin/sh
case "\$*" in
  *list-jobs*) cat "$r/jobs";;
  *"is-active "*) cat "$r/target"; [ "\$(cat "$r/target")" = active ];;
  *) echo "\$@" >> "$r/log";;
esac
EOL
  printf '#!/bin/sh\necho "dbus $*" >> "%s/log"\n' "$r" > "$r/bin/dbus-update-activation-environment"; chmod +x "$r"/bin/*
  : > "$r/jobs"; : > "$r/log"; echo inactive > "$r/target"
  # the session, and its Hyprland under it; another person's desktop answers too, and it is not this session's
  bash -c 'perl -MIO::Socket::UNIX -e "\$d=shift; @s=map { IO::Socket::UNIX->new(Local=>\"\$d/\$_/.socket.sock\",Listen=>500) } qw(one other); sleep 90" "$0" & echo $! > "$0/pid"; wait' "$r/hypr" 3>&- & w=$!
  for i in $(seq 50); do [ -S "$r/hypr/other/.socket.sock" ] && break; sleep .1; done
  printf '1\nwayland-9\n' > "$r/hypr/other/hyprland.lock"
  ensure() { env -u WAYLAND_DISPLAY -u HYPRLAND_INSTANCE_SIGNATURE XDG_RUNTIME_DIR="$r" PATH="$r/bin:$PATH" RONINOS_SHELL_WAIT=2 "$p" ensure $w; }
  ensure 3>&- & e=$!
  sleep 4; [ ! -s "$r/log" ]
  printf '%s\nwayland-1\n' "$(cat "$r/hypr/pid")" > "$r/hypr/one/hyprland.lock"
  wait $e
  [ "$(cat "$r/log")" = "dbus --systemd HYPRLAND_INSTANCE_SIGNATURE=one WAYLAND_DISPLAY=wayland-1
--user --no-block start hyprland-session.target" ]
  # hyprland.lua started it, or is about to: nothing to do
  : > "$r/log"; echo active > "$r/target"; ensure; [ ! -s "$r/log" ]
  echo inactive > "$r/target"; echo '7 hyprland-session.target start waiting' > "$r/jobs"
  ensure 3>&- & e=$!
  sleep 4; [ ! -s "$r/log" ]
  # hyprland.lua's clear, still waiting for what the last desktop left
  flock "$r/roninos-clear.lock" sleep 60 3>&- & c=$!
  for i in $(seq 50); do flock -n "$r/roninos-clear.lock" true || break; sleep .1; done
  sleep 1; : > "$r/jobs"
  sleep 4; [ ! -s "$r/log" ]
  # the session ended before
  kill -9 "$(cat "$r/hypr/pid")" $w; wait $e; [ ! -s "$r/log" ]
  pkill -P $c || true; kill $c 2>/dev/null || true
  # the session has it watching from before Hyprland, only where Hyprland does not start the shell itself
  grep -A2 '^    export HYPRLAND_NO_SD_TARGET=1$' "$x/usr/bin/roninos-session" | grep -qx '    /usr/libexec/roninos/hyprland-session ensure $$ >/dev/null 2>&1 &'
}

@test "Hyprland starts the session target that starts DMS, with Hatter icons and the Bibata cursor" {
  setup_home
  h="$home/.config/hypr/hyprland.lua"
  grep -q 'systemctl --user start hyprland-session.target' "$h"
  [ "$(readlink "$x/usr/lib/systemd/user/hyprland-session.target.wants/dms.service")" = ../dms.service ]
  grep -q 'BindsTo=graphical-session.target' "$x/usr/lib/systemd/user/hyprland-session.target"
  grep -rq 'Bibata' "$home/.config/hypr"
  grep -rq 'Hatter' "$home/.config/hypr"
}

@test "who draws a window's title bar is asked, not listed: only windows that want none and don't say so are (owner 23 Dec)" {
  # VS Code, not listed under one of its names, showed two; Firefox set to use the system's had none
  setup_home
  nobar=$(hyprdump | sed -n 's/^no_bar=//p'); echo "$nobar"
  for app in quickshell duxlabs zenity roninos-dialog 'roninos.*Hub' steam; do
    grep -q "$app" <<<"$nobar"
  done
  ! grep -qiE 'firefox|chrom|code|discord|spotify|gnome|github' <<<"$nobar" || false
}

@test "Zed gets RoninOS's title bar; Steam keeps only its own, which drags it (owner 18 and 19 Dec)" {
  # Zed asks for server-side decorations and Hyprland gives them, so it draws no bar of its own.
  # Steam showed two bars on 19 Dec: its own header now moves it (Hyprland's X11 move patch), so
  # it gets none of RoninOS's
  setup_home
  out=$(hyprdump); echo "$out"
  nobar=$(sed -n 's/^no_bar=//p' <<<"$out")
  ! grep -qi 'zed' <<<"$nobar" || false
  grep -qF '^(steam|com\.valvesoftware\.Steam|steam_app_.+|gamescope)$' <<<"$nobar"   # every Steam window, not only its pop-ups
  grep -q 'zenity' <<<"$nobar"
}

@test "games get no title bar and open at the place and size they ask for (owner 19 Dec)" {
  # A game (steam_app_<id>) got RoninOS's bar inside its window and, asking for the whole screen,
  # was shrunk to 90% and centred: the mouse did not land where the game drew it (Super Battle Golf)
  setup_home
  out=$(hyprdump); echo "$out"
  grep -q 'steam_app_' <<<"$(sed -n 's/^no_bar=//p' <<<"$out")"
  grep -q 'steam_app_' <<<"$(sed -n 's/^no_center=//p' <<<"$out")"
  # Steam's own menus and dialogs open where Steam puts them, by the mouse, not centred
  grep -q '\^(steam' <<<"$(sed -n 's/^no_center=//p' <<<"$out")"
  screen="{ x = 0, y = 0, width = 2560, height = 1440, scale = 1, reserved = { top = 40, bottom = 0, left = 0, right = 0 } }"
  game=$(HL_RUN=window.open HL_ARG="{ class = 'steam_app_1422450', floating = true, monitor = $screen, size = { x = 2560, y = 1440 } }" hyprdump)
  ! grep -q '^dispatch' <<<"$game" || false
  # an ordinary window that big is still shrunk to fit
  app=$(HL_RUN=window.open HL_ARG="{ class = 'org.gnome.Nautilus', floating = true, monitor = $screen, size = { x = 2560, y = 1440 } }" hyprdump)
  grep -qx 'dispatch window.resize' <<<"$app"
}

@test "a game as big as the screen starts at its corner, not centred between the bar and the dock" {
  # Hyprland centres an X11 window that asks for 0,0: it was 3 pixels off (VM 23 Dec)
  setup_home
  screen="{ x = 315, y = 1440, width = 1920, height = 1080, scale = 1, reserved = { top = 33, bottom = 39, left = 3, right = 9 } }"
  f=$(HL_SHOW_ARGS=1 HL_RUN=window.open HL_ARG="{ class = 'steam_app_1422450', floating = true, fullscreen = 0, monitor = $screen, at = { x = 312, y = 1437 }, size = { x = 1920, y = 1080 } }" hyprdump); echo "$f"
  grep -qx 'move to 315 1440' <<<"$f"
  # a smaller one, and one already full screen, stay where they are
  f=$(HL_SHOW_ARGS=1 HL_RUN=window.open HL_ARG="{ class = 'steam_app_1422450', floating = true, fullscreen = 0, monitor = $screen, at = { x = 312, y = 1437 }, size = { x = 1280, y = 720 } }" hyprdump)
  ! grep -q '^dispatch' <<<"$f" || false
  f=$(HL_SHOW_ARGS=1 HL_RUN=window.open HL_ARG="{ class = 'steam_app_1422450', floating = true, fullscreen = 2, monitor = $screen, at = { x = 315, y = 1440 }, size = { x = 1920, y = 1080 } }" hyprdump)
  ! grep -q '^dispatch' <<<"$f" || false
}

@test "games from Lutris, Heroic and native ones are games too: no bar, not shrunk (audit 20 Dec)" {
  # only steam_app_<number> and gamescope were known: a game from Lutris or Heroic (Wine: class
  # <name>.exe; Proton through umu: steam_app_default or steam_app_umu-<id>) or a native one got a bar
  # and was shrunk when it asked for the whole screen
  setup_home
  out=$(hyprdump); echo "$out"
  # a window that says it is a game (Wayland content type, as SDL and others set it)
  grep -qx 'content:game' <<<"$(sed -n 's/^no_bar=//p' <<<"$out" | tr ' ' '\n')"
  grep -qx 'content:game' <<<"$(sed -n 's/^no_center=//p' <<<"$out" | tr ' ' '\n')"
  grep -qF 'steam_app_.+' <<<"$(sed -n 's/^no_bar=//p' <<<"$out")"
  screen="{ x = 0, y = 0, width = 2560, height = 1440, scale = 1, reserved = { top = 40, bottom = 0, left = 0, right = 0 } }"
  for w in "class = 'Celeste', content_type = 'game'" "class = 'steam_app_default'" "class = 'steam_app_umu-1245620'"; do
    g=$(HL_RUN=window.open HL_ARG="{ $w, floating = true, monitor = $screen, size = { x = 2560, y = 1440 } }" hyprdump)
    ! grep -q '^dispatch' <<<"$g" || false
  done
  # a Wine game asking for the whole screen fills it, without a bar; a Wine program in a window keeps its bar
  g=$(HL_RUN=window.open HL_ARG="{ class = 'eldenring.exe', xwayland = true, floating = true, monitor = $screen, size = { x = 2560, y = 1440 } }" hyprdump); echo "$g"
  grep -qx 'dispatch window.fullscreen' <<<"$g"
  ! grep -q 'window.resize' <<<"$g" || false
  g=$(HL_RUN=window.open HL_ARG="{ class = 'setup.exe', xwayland = true, floating = true, monitor = $screen, size = { x = 640, y = 480 } }" hyprdump); echo "$g"
  ! grep -q '^dispatch' <<<"$g" || false
}

@test "an X11 menu keeps the place and the size its app gave it (27 Dec: they opened in the middle of the screen)" {
  setup_home
  screen="{ x = 0, y = 0, width = 1920, height = 1080, scale = 1, reserved = { top = 40, bottom = 3, left = 3, right = 3 } }"
  tall="at = { x = 903, y = 40 }, size = { x = 199, y = 1080 }"      # taller than the screen
  fits="at = { x = 903, y = 43 }, size = { x = 190, y = 997 }"       # fits, its top under where a title bar would be
  for g in "$tall" "$fits"; do
    f=$(HL_RUN=window.open HL_ARG="{ class = 'app', xwayland = true, override_redirect = true, floating = true, monitor = $screen, $g }" hyprdump); echo "$f"
    grep -q '^resize_on_border=' <<<"$f"      # the configuration did load
    ! grep -q '^dispatch' <<<"$f" || false
    # a normal window is still made to fit, also with a Hyprland that does not say which one it is
    for o in "override_redirect = false," ""; do
      f=$(HL_RUN=window.open HL_ARG="{ class = 'app', xwayland = true, $o floating = true, monitor = $screen, $g }" hyprdump); echo "$f"
      grep -qx 'dispatch window.move' <<<"$f"
    done
  done
  # one of a game, asking for the whole screen, still goes to its corner
  f=$(HL_SHOW_ARGS=1 HL_RUN=window.open HL_ARG="{ class = 'steam_app_1', xwayland = true, override_redirect = true, floating = true, monitor = $screen, at = { x = 3, y = 20 }, size = { x = 1920, y = 1080 } }" hyprdump); echo "$f"
  grep -q 'move to 0 0$' <<<"$f"
}

@test "a window restored from maximized fits the free area (28 Dec: Edge, 50 pixels under the bottom)" {
  setup_home
  screen="{ x = 0, y = 0, width = 1920, height = 1080, scale = 1, reserved = { top = 40, bottom = 3, left = 3, right = 3 } }"   # free: 1914x1007
  back() { HL_SHOW_ARGS=1 HL_RUN=window.fullscreen HL_ARG="{ class = '${5:-app}', floating = true, fullscreen = 0, monitor = $screen, at = { x = $1, y = $2 }, size = { x = $3, y = $4 } }" hyprdump; }
  f=$(back 10 70 1900 1060); echo "$f"      # too tall: only its height changes
  grep -qx 'resize 1900 906' <<<"$f"
  grep -qx 'move to 10 120' <<<"$f"
  f=$(back 3 70 1920 500); echo "$f"        # too wide and low: only its width
  grep -qx 'resize 1722 500' <<<"$f"
  f=$(back 3 70 1914 1007); echo "$f"       # it fills the free area: 90% of both, as before
  grep -qx 'resize 1722 906' <<<"$f"
  for g in "3 70 957 1007" "300 200 900 600"; do    # half the screen, and an ordinary one: as they were
    f=$(back $g); echo "$f"
    grep -q '^resize_on_border=' <<<"$f"
    ! grep -q '^dispatch' <<<"$f" || false
  done
  f=$(back 3 70 1280 1060 steam_app_1); echo "$f"    # a game keeps the size it had
  grep -q '^resize_on_border=' <<<"$f"
  ! grep -q '^dispatch' <<<"$f" || false
}

@test "Firefox opens big, not at 296 pixels (owner 19 Dec: Firefox opens small)" {
  # Hyprland tells every app it is maximized (so GTK draws no borders of its own): Firefox believes it,
  # saves "maximized" and takes the size it is given, which for a floating window is its smallest
  setup_home
  out=$(hyprdump); echo "$out"
  # not by its title (audit 20 Dec: a private window, or Firefox in another language, has another one):
  # a main window (not a dialog) that opens that small gets 75% x 80% of the free area, centred
  ! grep -q '^size_rule=' <<<"$out" || false
  screen="{ x = 0, y = 0, width = 2560, height = 1440, scale = 1, reserved = { top = 40, bottom = 0, left = 0, right = 0 } }"
  for c in firefox org.mozilla.firefox; do
    f=$(HL_RUN=window.open HL_ARG="{ class = '$c', title = 'Navegación privada de Mozilla Firefox', floating = true, monitor = $screen, size = { x = 296, y = 400 } }" hyprdump); echo "$f"
    grep -qx 'dispatch window.resize' <<<"$f"
    grep -qx 'dispatch window.move' <<<"$f"
  done
  grep -q '^resize 1920 1096$' <<<"$(HL_RUN=window.open HL_ARG="{ class = 'firefox', floating = true, monitor = $screen, size = { x = 296, y = 400 } }" HL_SHOW_ARGS=1 hyprdump)"
  # wider than tall too: the smallest size depends on its toolbar (owner 23 Dec: 548x296, left as it was)
  for t in 'Mozilla Firefox' 'Navegación privada de Mozilla Firefox'; do
    grep -q '^resize 1920 1096$' <<<"$(HL_RUN=window.open HL_ARG="{ class = 'firefox', title = '$t', floating = true, monitor = $screen, size = { x = 524, y = 296 } }" HL_SHOW_ARGS=1 hyprdump)"
  done
  # its dialogs, and a window at a size of its own, are left as they are
  f=$(HL_RUN=window.open HL_ARG="{ class = 'firefox', suggests_float = true, floating = true, monitor = $screen, size = { x = 400, y = 300 } }" hyprdump)
  ! grep -q '^dispatch' <<<"$f" || false
  f=$(HL_RUN=window.open HL_ARG="{ class = 'firefox', floating = true, monitor = $screen, size = { x = 1400, y = 900 } }" hyprdump)
  ! grep -q '^dispatch' <<<"$f" || false
  # Picture-in-Picture (a window of its own, a quarter of the screen wide, video-shaped), in any
  # language, on a big screen and a small one (review 20 Dec: it was blown up to 75% x 80%)
  for pip in "x = 480, y = 270" "x = 640, y = 360" "x = 320, y = 180" "x = 300, y = 169"; do
    f=$(HL_RUN=window.open HL_ARG="{ class = 'firefox', title = 'Imagen en imagen', floating = true, monitor = $screen, size = { $pip } }" hyprdump)
    ! grep -q '^dispatch' <<<"$f" || false
  done
  # with dynamic tiling on, the layout sizes it
  mkdir -p "$home/.config/roninos"; touch "$home/.config/roninos/tiling.on"
  f=$(HOME="$home" HL_RUN=window.open HL_ARG="{ class = 'firefox', floating = false, monitor = $screen, size = { x = 296, y = 400 } }" hyprdump)
  ! grep -q '^dispatch' <<<"$f" || false
}

@test "X11 apps and games take the main screen as their primary one (owner 19 Dec)" {
  # Deadlock opened on the main screen but listed the second one's resolution (1920x1080 at 60 Hz):
  # Xwayland's primary output was the other screen, and Wine/Proton reads the primary one
  setup_home
  mons="{ { name = 'HDMI-A-1', width = 1920, height = 1080, refresh_rate = 60 }, { name = 'DP-1', width = 2560, height = 1440, refresh_rate = 144 },
          { name = 'HDMI-A-2', width = 3840, height = 2160, refresh_rate = 60 } }"
  out=$(HOME="$home" HL_MONITORS="$mons" HL_RUN=hyprland.start hyprdump); echo "$out"
  # the 144 Hz monitor, not the 4K TV at 60 Hz (owner 20 Dec)
  grep -q "^exec .*xrandr --output DP-1 --primary" <<<"$out"
  # chosen in Settings > Displays > Main screen
  mkdir -p "$home/.config/roninos"; echo HDMI-A-1 > "$home/.config/roninos/primary-screen"
  out=$(HOME="$home" HL_MONITORS="$mons" HL_RUN=hyprland.start hyprdump); echo "$out"
  grep -q "^exec .*xrandr --output HDMI-A-1 --primary" <<<"$out"
  # a screen plugged in later sets it again
  out=$(HOME="$home" HL_MONITORS="$mons" HL_RUN=monitor.added HL_ARG="{ name = 'DP-2' }" hyprdump); echo "$out"
  grep -q "^exec .*xrandr --output HDMI-A-1 --primary" <<<"$out"
  # Main screen changed in Settings (it reloads Hyprland): Xwayland follows (review 20 Dec)
  out=$(HOME="$home" HL_MONITORS="$mons" HL_RUN=config.reloaded hyprdump); echo "$out"
  grep -q "^exec .*xrandr --output HDMI-A-1 --primary" <<<"$out"
  # the main screen unplugged: the best one left takes over (audit 20 Dec: nothing handled it)
  gone="{ { name = 'DP-1', width = 2560, height = 1440, refresh_rate = 144 }, { name = 'HDMI-A-2', width = 3840, height = 2160, refresh_rate = 60 } }"
  out=$(HOME="$home" HL_MONITORS="$gone" HL_RUN=monitor.removed HL_ARG="{ name = 'HDMI-A-1' }" hyprdump); echo "$out"
  grep -q "^exec .*xrandr --output DP-1 --primary" <<<"$out"
  out=$(HOME="$home" HL_MONITORS="$gone" HL_RUN=hyprland.start hyprdump); echo "$out"
  grep -q "^exec .*xrandr --output DP-1 --primary" <<<"$out"
  # one try at a time: an older one, still waiting for Xwayland, stops when a newer one starts, so
  # the last screen asked for wins (review 20 Dec: two loops ran on and the older could win)
  a=$(HOME="$home" HL_MONITORS="$mons" HL_RUN=hyprland.start hyprdump | sed -n 's/^exec //p' | grep xrandr)
  rm "$home/.config/roninos/primary-screen"
  b=$(HOME="$home" HL_MONITORS="$mons" HL_RUN=hyprland.start hyprdump | sed -n 's/^exec //p' | grep xrandr)
  w=$(mktemp -d); mkdir "$w/bin"
  printf '#!/bin/sh\necho "$2" >> "%s/log"\nexit 1\n' "$w" > "$w/bin/xrandr"; chmod +x "$w/bin/xrandr"
  XDG_RUNTIME_DIR="$w" PATH="$w/bin:$PATH" bash -c "$a" & pa=$!
  sleep 0.7
  XDG_RUNTIME_DIR="$w" PATH="$w/bin:$PATH" bash -c "$b" & pb=$!
  sleep 1.5
  kill $pb 2>/dev/null || true
  wait $pa || true
  cat "$w/log"
  grep -qx HDMI-A-1 "$w/log"
  grep -qx DP-1 "$w/log"
  [ "$(tail -n 1 "$w/log")" = DP-1 ]
  [ "$(sed -n '/^DP-1$/,$p' "$w/log" | grep -cx HDMI-A-1)" = 0 ]
  grep -qw 'x11-xserver-utils' "$x/DEBIAN/control" 2>/dev/null || dpkg-deb -f "$DEBS"/roninos-session_*_all.deb Depends | grep -qw x11-xserver-utils
}

@test "X11 programs built on Chromium (Steam) get RoninOS's cursor, or the one picked in Settings (owner 23 Dec: the old arrow over Steam)" {
  setup_home
  c=$(HOME="$home" HL_RUN=hyprland.start hyprdump | sed -n 's/^exec //p' | grep xrdb)
  w=$(mktemp -d); mkdir "$w/bin"
  printf '#!/bin/sh\nfor f in "$@"; do :; done\ncase "$f" in -*) cat ;; *) cat "$f" ;; esac >> "%s/log"\n' "$w" > "$w/bin/xrdb"; chmod +x "$w/bin/xrdb"
  HOME="$w" XCURSOR_THEME=Bibata-Modern-Classic XCURSOR_SIZE=24 PATH="$w/bin:$PATH" sh -c "$c"
  cat "$w/log"
  [ "$(cat "$w/log")" = "$(printf 'Xcursor.theme: Bibata-Modern-Classic\nXcursor.size: 24')" ]
  printf 'Xcursor.theme: Adwaita\nXcursor.size: 32\n' > "$w/.Xresources"
  HOME="$w" XCURSOR_THEME=Bibata-Modern-Classic XCURSOR_SIZE=24 PATH="$w/bin:$PATH" sh -c "$c"
  [ "$(tail -n 2 "$w/log")" = "$(cat "$w/.Xresources")" ]
}

@test "signing in: the shell gets this session's Hyprland, not the one of a session that ended abruptly (found 23 Dec)" {
  setup_home
  c=$(HOME="$home" HL_RUN=hyprland.start hyprdump | sed -n 's/^exec //p' | grep dbus-update)
  w=$(mktemp -d); mkdir "$w/bin"
  for p in dbus-update-activation-environment systemctl; do printf '#!/bin/sh\necho "%s $*" >> "%s/log"\n' "$p" "$w" > "$w/bin/$p"; chmod +x "$w/bin/$p"; done
  # the step that stops what is left of the last session, run here with the package's own program
  grep -q ' /usr/libexec/roninos/hyprland-session clear;' <<<"$c"
  export XDG_RUNTIME_DIR="$w"
  PATH="$w/bin:$PATH" sh -c "${c//\/usr\/libexec/$x/usr/libexec}"; cat "$w/log"
  [ "$(sed -n 1p "$w/log")" = "dbus-update-activation-environment --systemd --all" ]
  sed 1d "$w/log" | grep -q '^systemctl --user stop dms.service'
  [ "$(tail -n 1 "$w/log")" = "systemctl --user start hyprland-session.target" ]
}

@test "a maximized window picked up by its title bar keeps the bar under the pointer (owner 23 Dec: RoninHub's went over the screen)" {
  setup_home
  hyprdump | grep -qx 'drag_center_window=false'
}

@test "Hyprland never shows its update news or donation window (owner 18 Dec: 'Hyprland updated' after a restart)" {
  setup_home
  out=$(hyprdump); echo "$out"
  grep -qx 'no_update_news=true' <<<"$out"
  grep -qx 'no_donation_nag=true' <<<"$out"
  # the login screen's Hyprland too
  g="$x/usr/share/roninos/greeter/hyprland.lua"; [ -f "$g" ] || g=$(grep -rl 'DMS_RUN_GREETER' "$x" | head -n 1)
  grep -q 'no_update_news = true' "$g"; grep -q 'no_donation_nag = true' "$g"
}

monitor_harness() {  # monitor_harness OUTPUTS_LUA: loads roninos/monitors.lua with a fake hl, prints what it sets
  cat > "$home/mon-test.lua" <<'EOL'
local rules, handlers, monitors = {}, {}, {}
hl = {
  monitor = function(r) rules[#rules + 1] = r end,
  on = function(ev, fn) handlers[ev] = fn end,
  get_monitors = function() return monitors end,
  workspace_rule = function(r) print(string.format("workspace %s on %s%s", r.workspace, r.monitor, r.default and " default" or "")) end,
  dsp = { focus = function(t) return "focus " .. t.monitor end },
  dispatch = function(d) print(d) end,
  exec_cmd = function() end,
}
local function show() for _, r in ipairs(rules) do print(string.format("%s %s %s %s", r.output, r.mode, r.position, tostring(r.scale))) end rules = {} end
dofile("roninos/monitors.lua")
show()
-- the owner's PC: 27" 1440p at 144 Hz, 15.6" 1080p pen display; a 14" 1080p laptop; a 13" 2560x1600 one; a TV with no size
local function modes(list) local t = {} for _, x in ipairs(list) do t[#t + 1] = { width = x[1], height = x[2], refresh_rate = x[3], preferred = x[4] or false } end return t end
local pc = {
  -- his HKC: 60 Hz is the preferred mode, 144 Hz is there; a 4K mode it only scales down is offered too
  { name = "DP-1", description = "HKC OVERSEA LIMITED 27E3", width = 2560, height = 1440, physical_width = 600, physical_height = 340,
    available_modes = modes({ { 2560, 1440, 59.95, true }, { 3840, 2160, 30 }, { 2560, 1440, 143.91 }, { 1920, 1080, 120 } }) },
  { name = "HDMI-A-1", description = "Huion Kamvas Pro 16", width = 1920, height = 1080, physical_width = 344, physical_height = 194,
    available_modes = modes({ { 1920, 1080, 60, true }, { 1280, 720, 60 } }) },
  { name = "eDP-1", description = "BOE laptop", width = 1920, height = 1080, physical_width = 309, physical_height = 174,
    available_modes = modes({ { 1920, 1080, 60.01, true }, { 1920, 1080, 165 } }) },
  { name = "eDP-2", description = "LG laptop", width = 2560, height = 1600, physical_width = 286, physical_height = 179,
    available_modes = modes({ { 2560, 1600, 120, true } }) },
  -- a 14" 2560x1600 laptop: 1.5 would give 1706.67 pixels, which Hyprland refuses with a red warning
  { name = "eDP-3", description = "AUO laptop", width = 2560, height = 1600, physical_width = 301, physical_height = 188,
    available_modes = modes({ { 2560, 1600, 165, true } }) },
  -- a TV with no size; and a virtual machine's screen, now at a huge mode it also offers
  { name = "HDMI-A-2", description = "Some TV", width = 3840, height = 2160, physical_width = 0, physical_height = 0,
    available_modes = modes({ { 4096, 2160, 60 }, { 3840, 2160, 60, true }, { 3840, 2160, 30 } }) },
  { name = "Virtual-1", description = "QEMU", width = 5120, height = 2160, physical_width = 480, physical_height = 270,
    available_modes = modes({ { 1920, 1080, 75, true }, { 5120, 2160, 50 }, { 3840, 2160, 60 } }) },
  -- a TV whose EDID gives its shape (16:9) for its size, 160x90 mm: not a 7" screen at 2 (review 20 Dec)
  { name = "HDMI-A-3", description = "Shape TV", width = 1920, height = 1080, physical_width = 160, physical_height = 90,
    available_modes = modes({ { 1920, 1080, 60, true } }) },
  -- a projector whose EDID gives its 4:3 shape in centimetres for its size (audit 20 Dec: scale 2)
  { name = "DP-3", description = "Shape projector", width = 1024, height = 768, physical_width = 40, physical_height = 30,
    available_modes = modes({ { 1024, 768, 60, true } }) },
}for _, m in ipairs(pc) do handlers["monitor.added"](m) end
show()
if handlers["hyprland.start"] then monitors = pc; handlers["hyprland.start"]() end
print("-- reload")
monitors = pc; rules = {}
dofile("roninos/monitors.lua")
show()
EOL
  (cd "$home/.config/hypr" && HOME="$home" lua5.4 "$home/mon-test.lua")
}

@test "each screen starts at its highest resolution and refresh rate, at a scale for its size (owner 18 Dec)" {
  # his 144 Hz monitor came up at 60 Hz (its preferred mode) and his 15.6" 1080p pen display at 1.5
  # (Hyprland's own guess turns 1.5 at 140 pixels per inch; that one has 141)
  setup_home
  command -v lua5.4 >/dev/null || { apt-get update -qq; DEBIAN_FRONTEND=noninteractive apt-get install -y -qq lua5.4 >/dev/null; }
  grep -q 'output = "", mode = "preferred", position = "auto"' "$home/.config/hypr/dms/outputs.lua"
  grep -q 'require("roninos.monitors")' "$home/.config/hypr/hyprland.lua"
  out=$(monitor_harness); echo "$out"
  # the screen's own resolution (its preferred mode), at the highest refresh rate it has there
  grep -qx 'DP-1 2560x1440@143.91 auto 1' <<<"$out"
  grep -qx 'HDMI-A-1 1920x1080@60.00 auto 1' <<<"$out"
  grep -qx 'eDP-1 1920x1080@165.00 auto 1.25' <<<"$out"
  grep -qx 'eDP-2 2560x1600@120.00 auto 2' <<<"$out"
  grep -qx 'eDP-3 2560x1600@165.00 auto 1.6' <<<"$out"   # whole pixels: 1600x1000 (audit 19 Dec)
  grep -qx 'HDMI-A-2 3840x2160@60.00 auto 1' <<<"$out"
  grep -qx 'Virtual-1 1920x1080@75.00 auto 1' <<<"$out"   # not 5120x2160 (seen in a VM, 19 Dec)
  grep -qx 'HDMI-A-3 1920x1080@60.00 auto 1' <<<"$out"
  grep -qx 'DP-3 1024x768@60.00 auto 1' <<<"$out"
  # a config reload keeps them (the rules made at "monitor.added" go with the old config)
  [ "$(sed -n '/^-- reload$/,$p' <<<"$out" | grep -c ' auto ')" = 9 ]
  # a screen set in Settings > Displays (DMS writes it into dms/outputs.lua) is left as it was set
  printf 'hl.monitor({ output = "desc:Huion Kamvas Pro 16", mode = "1920x1080@60", position = "0x1440", scale = 1.25 })\n' >> "$home/.config/hypr/dms/outputs.lua"
  out=$(monitor_harness); echo "$out"
  ! grep -q '^HDMI-A-1 ' <<<"$out" || false
  grep -qx 'DP-1 2560x1440@143.91 auto 1' <<<"$out"
}

@test "the mouse starts on the main screen too, also when that screen comes late, and no later one takes it (review 23 Dec)" {
  setup_home
  command -v lua5.4 >/dev/null || { apt-get update -qq; DEBIAN_FRONTEND=noninteractive apt-get install -y -qq lua5.4 >/dev/null; }
  mkdir -p "$home/.config/roninos"; echo DP-2 > "$home/.config/roninos/primary-screen"
  cat > "$home/mouse-test.lua" <<'EOL'
local handlers, mons, cur = {}, {}, { x = 0, y = 0 }
local a = { name = "DP-1", x = 0, y = 0, width = 2560, height = 1440, scale = 1, transform = 0, id = 0 }
local b = { name = "DP-2", x = 2560, y = 0, width = 3840, height = 2160, scale = 2, transform = 1, id = 1 }  -- on its side: 1080x1920
local age = 1
local real_open = io.open
io.open = function(p, ...)
  local text = p == "/proc/uptime" and "1000.00 5.00\n" or p == "/proc/self/stat" and ("7 (a (b) c) S" .. (" 0"):rep(18) .. " " .. math.floor((1000 - age) * 100) .. " 0\n")
  if text then return { read = function() return text end, close = function() end } end
  return real_open(p, ...)
end
hl = {
  monitor = function() end, on = function(ev, fn) handlers[ev] = fn end, get_monitors = function() return mons end,
  get_cursor_pos = function() return cur end, workspace_rule = function() end, exec_cmd = function() end,
  dsp = { focus = function(t) return function() end end, cursor = { move = function(p) return function() cur = p end end } },
  dispatch = function(f) f() end,
}
local function say(what) print(what .. " " .. cur.x .. "," .. cur.y) end
dofile("roninos/monitors.lua")
mons = { a }; cur = { x = 1280, y = 720 }; handlers["monitor.added"](a); handlers["hyprland.start"](); say("first screen")
mons = { a, b }; handlers["monitor.added"](b); say("main screen came")
cur = { x = 1280, y = 720 }; handlers["config.reloaded"](); say("Hyprland put it back")
cur = { x = 900, y = 300 }; handlers["config.reloaded"](); say("moved by hand")
age = 60; cur = { x = 1280, y = 720 }; handlers["monitor.added"](b); say("plugged in later")
EOL
  out=$(cd "$home/.config/hypr" && HOME="$home" lua5.4 "$home/mouse-test.lua"); echo "$out"
  grep -qx 'first screen 1280,720' <<<"$out"
  grep -qx 'main screen came 3100,960' <<<"$out"
  grep -qx 'Hyprland put it back 3100,960' <<<"$out"
  grep -qx 'moved by hand 900,300' <<<"$out"
  grep -qx 'plugged in later 1280,720' <<<"$out"
}

@test "the main screen chosen in Settings gets the first desktops and the focus, so apps open there (owner 18 Dec)" {
  setup_home
  command -v lua5.4 >/dev/null || { apt-get update -qq; DEBIAN_FRONTEND=noninteractive apt-get install -y -qq lua5.4 >/dev/null; }
  # none chosen: the best screen gets the focus at the start: the highest refresh rate, then the most
  # pixels (owner 20 Dec, the audit: a 4K TV at 60 Hz took the focus and the games from a 1440p
  # monitor at 144 Hz)
  out=$(monitor_harness); echo "$out"
  grep -qx 'focus eDP-3' <<<"$out"   # 165 Hz, as eDP-1, with more pixels; not the 4K TV at 60
  grep -qx 'workspace 1 on eDP-3 default' <<<"$out"
  # chosen but not plugged in: the best screen gets the focus, as with none (audit 20 Dec)
  mkdir -p "$home/.config/roninos"; echo HDMI-A-9 > "$home/.config/roninos/primary-screen"
  out=$(monitor_harness); echo "$out"
  grep -qx 'focus eDP-3' <<<"$out"
  # chosen: desktops 1-3 live there, 1 first, and the focus starts there
  mkdir -p "$home/.config/roninos"; echo HDMI-A-1 > "$home/.config/roninos/primary-screen"
  out=$(monitor_harness); echo "$out"
  grep -qx 'workspace 1 on HDMI-A-1 default' <<<"$out"
  grep -qx 'workspace 2 on HDMI-A-1' <<<"$out"
  grep -qx 'workspace 3 on HDMI-A-1' <<<"$out"
  grep -qx 'focus HDMI-A-1' <<<"$out"
}

@test "the login screen's Hyprland sets the screens up like the session: own resolution, best refresh, scale (owner 18 Dec)" {
  command -v lua5.4 >/dev/null || { apt-get update -qq; DEBIAN_FRONTEND=noninteractive apt-get install -y -qq lua5.4 >/dev/null; }
  g="$x/usr/share/roninos/greeter/hyprland.lua"
  m=$(sed -n 's/.*dofile[(,] *"\([^"]*monitors\.lua\)").*/\1/p' "$g")
  [ "$m" = /usr/share/roninos/session/home/.config/hypr/roninos/monitors.lua ]
  [ -f "$x$m" ]
  # it runs at the login screen too, in the greeter's own home (review 20 Dec: tested only with no
  # home at all): greeter-start writes the main screen there, and nothing else of an account is there
  cat > "$home/g.lua" <<'EOL'
local rules = {}
hl = { monitor = function(r) rules[#rules + 1] = r end, on = function() end, get_monitors = function() return {} end,
       workspace_rule = function(r) if r.monitor then print("workspace " .. r.workspace .. " on " .. r.monitor) end end }
dofile(arg[1])
print("ok")
EOL
  HOME=/nonexistent run lua5.4 "$home/g.lua" "$x$m"
  [ "$status" -eq 0 ]; [ "$output" = ok ]
  gh=$(mktemp -d)
  HOME="$gh" run lua5.4 "$home/g.lua" "$x$m"
  [ "$status" -eq 0 ]; [ "$output" = ok ]
  mkdir -p "$gh/.config/roninos"; echo DP-1 > "$gh/.config/roninos/primary-screen"
  HOME="$gh" run lua5.4 "$home/g.lua" "$x$m"
  [ "$status" -eq 0 ]
  grep -qx 'workspace 1 on DP-1' <<<"$output"
  [ "$(tail -n 1 <<<"$output")" = ok ]
}

@test "Zed does not update itself: RoninOS updates it with the system (a VM showed 'Failed to Update', 19 Dec)" {
  setup_home
  [ "$(jq -r .auto_update "$home/.config/zed/settings.json")" = false ]
}

@test "Zed asks about unsaved text when it closes" {
  # it closed without a word, and opened again by itself after its first use the text was gone (24 Dec)
  setup_home
  [ "$(jq -r .session.restore_unsaved_buffers "$home/.config/zed/settings.json")" = false ]
}

@test "the mouse pointer does not flicker on the basic Nvidia driver: software cursor on nouveau only (owner 18 Dec)" {
  setup_home
  command -v lua5.4 >/dev/null || { apt-get update -qq; DEBIAN_FRONTEND=noninteractive apt-get install -y -qq lua5.4 >/dev/null; }
  d=$(mktemp -d)
  gpu() { rm -rf "$d"/*; mkdir -p "$d/card0/device"; printf 'DRIVER=%s\nPCI_CLASS=30000\n' "$1" > "$d/card0/device/uevent"; }
  dump() { (cd "$home/.config/hypr" && RONINOS_DRM="$d" lua5.4 -e "package.path='./?.lua;'..package.path" "$BATS_TEST_DIRNAME/fixtures/hl-dump.lua" hyprland.lua) | grep '^no_hardware_cursors='; }
  gpu nouveau; [ "$(dump)" = "no_hardware_cursors=true" ]
  gpu nvidia; [ "$(dump)" = "no_hardware_cursors=nil" ]
  gpu amdgpu; [ "$(dump)" = "no_hardware_cursors=nil" ]
}

@test "turning dynamic tiling on or off also moves the windows already open, not only new ones (owner 18 Dec)" {
  # run for real (review 20 Dec: this was a grep), and a game or a full-screen window is left as it
  # is: tiled, a game asking for the whole screen was squeezed into half of it
  setup_home
  mkdir -p "$home/.config/roninos"; touch "$home/.config/roninos/tiling.on"
  wins="{ { class = 'org.gnome.Nautilus', floating = true }, { class = 'steam_app_1422450', floating = true },
          { class = 'mpv', floating = true, fullscreen = 2 }, { class = 'org.gnome.Calculator', floating = true },
          { class = 'org.gnome.TextEditor', floating = true, fullscreen = 1 },
          { class = 'org.gnome.FileRoller', floating = true, suggests_float = true } }"
  out=$(HOME="$home" HL_WINDOWS="$wins" HL_RUN=config.reloaded hyprdump); echo "$out"
  # a dialog (or a child or fixed-size window: Hyprland floats those itself when tiling) stays
  # floating (audit 20 Dec: the switch tiled the dialogs too)
  ! grep -q 'FileRoller' <<<"$(grep '^target ' <<<"$out")" || false
  grep -qx 'target window.float org.gnome.Nautilus' <<<"$out"
  # a maximized window (fullscreen 1, the title bar's button) is tiled like the rest (second review)
  grep -qx 'target window.float org.gnome.TextEditor' <<<"$out"
  [ "$(grep -c '^target ' <<<"$out")" = 2 ]
  [ "$(cat "$home/.cache/roninos/tiling.applied")" = on ]
  # a reload with the switch as it was (DMS reloads too): nothing moves
  out=$(HOME="$home" HL_WINDOWS="$wins" HL_RUN=config.reloaded hyprdump); echo "$out"
  ! grep -q '^target ' <<<"$out" || false
  # off: the tiled ones float again, centred; the game stays
  rm "$home/.config/roninos/tiling.on"
  wins="{ { class = 'org.gnome.Nautilus', floating = false }, { class = 'steam_app_1422450', floating = false } }"
  out=$(HOME="$home" HL_WINDOWS="$wins" HL_RUN=config.reloaded hyprdump); echo "$out"
  grep -qx 'target window.float org.gnome.Nautilus' <<<"$out"
  grep -qx 'target window.center org.gnome.Nautilus' <<<"$out"
  [ "$(grep -c '^target ' <<<"$out")" = 2 ]
}

@test "the Snap Assistant plugin loads when installed and Super+Z opens its layouts" {
  setup_home
  t="$home/.config/hypr/roninos/snap.lua"
  [ -f "$t" ]
  grep -q 'libroninos-snap.so' "$t"
  grep -q 'hl.plugin.load' "$t"
  grep -q '"SUPER + Z".*qs -p /usr/share/roninos/snap ipc call snap layouts' "$t"
  grep -q 'require("roninos.snap")' "$home/.config/hypr/hyprland.lua"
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

@test "the keyboard stays in the window that was clicked, wherever the mouse goes" {
  # between a tiled window and a floating one Hyprland gave it to the one under the mouse (24 Dec)
  setup_home
  out=$(cat "$home/.config/hypr/hyprland.lua")
  grep -qE '^[[:space:]]*follow_mouse = 0,' <<<"$out"
  grep -qE '^[[:space:]]*float_switch_override_focus = 0,' <<<"$out"
  # nothing loaded later sets it again
  [ "$(grep -rhE '^[^-]*(float_switch_override_focus|follow_mouse) *=' "$home/.config/hypr" | wc -l)" -eq 2 ]
}

@test "a clicked link brings the browser to the front, and only a browser may come by itself" {
  # Firefox, open behind the app with the link, stayed there (24 Dec)
  setup_home
  r=$(hyprdump | sed -n 's/^activate=//p'); echo "$r"
  [ "$(wc -l <<<"$r")" -eq 1 ]
  for c in firefox org.mozilla.firefox chromium google-chrome com.google.Chrome brave-browser com.brave.Browser vivaldi-stable microsoft-edge app.zen_browser.zen net.imput.helium; do
    grep -qP "$r" <<<"$c" || { echo "$c stays behind"; false; }
  done
  for c in steam com.valvesoftware.Steam discord com.discordapp.Discord steam_app_440 firefox-installer chrome-music.youtube.com__-Default org.gnome.Nautilus; do
    ! grep -qP "$r" <<<"$c" || { echo "$c would come to the front"; false; }
  done
  # the setting for every app stays off
  ! grep -rnE 'misc.*focus_on_activate *= *true' "$home/.config/hypr" || false
}

# runs roninos-leave with pretend apps: each window is a file "<pid> <class>" in $w. $l/asks has the classes that
# ask inside their window, $l/dialog those whose question is a window of its own (q<address>), $l/answer what the
# person presses on the notice, $l/fails how many times in a row Hyprland does not answer.
leave_setup() {
  command -v jq >/dev/null || { apt-get update -qq; apt-get install -y -qq jq >/dev/null; }
  l=$(mktemp -d); w=$l/w; mkdir -p "$w" "$l/bin" "$l/run"; : >"$l/asks"; : >"$l/dialog"; : >"$l/log"
  cat >"$l/bin/hyprctl" <<S
#!/bin/bash
if [ "\$1" = clients ]; then
  n=\$(cat $l/fails 2>/dev/null || echo 0)
  if [ "\$n" -gt 0 ]; then echo \$((n - 1)) >$l/fails; exit 1; fi
  for f in $w/*; do [ -f "\$f" ] && s=\$(stat -c %.9Y "\$f") && read -r p c <"\$f" && jq -n --arg a "\${f##*/}" --arg s "\$s" --argjson p "\$p" --arg c "\$c" '{address: \$a, stableId: \$s, focusHistoryID: (if (\$c | test("dialog")) then 0 else 1 end), pid: \$p, class: \$c, mapped: true}'; done | jq -s .
  exit
fi
echo "\$2" >>$l/log
a=\$(sed -n 's/.*window\.close.*address:\([a-z0-9]*\).*/\1/p' <<<"\$2")
[ -n "\$a" ] && [ -f "$w/\$a" ] || exit 0
read -r p c <"$w/\$a"
if grep -qx "\$c" $l/dialog; then echo "\$p \$c" >"$w/q\$a"
elif [ "\$c" = restore ]; then echo "\$p mousepad" >"$w/\$a"
elif [ "\$c" = returns ]; then sleep 0.01; echo "\$p \$c" >"$w/\$a"
elif [ "\$c" = respawns ]; then sleep 0.01; echo "\$((p + 1)) \$c" >"$w/\$a"
elif ! grep -qx "\$c" $l/asks; then unlink "$w/\$a"; fi
S
  cat >"$l/bin/notify-send" <<S
#!/bin/bash
printf '%s\n' "\$@" >>$l/notice
echo 7
[ -s $l/answer ] || exec sleep 30
sleep 0.2; cat $l/answer
S
  printf '#!/bin/bash\necho "$*" >>%s/closed\n' "$l" >"$l/bin/gdbus"
  chmod +x "$l"/bin/*
}
leave() {
  PATH="$l/bin:$PATH" XDG_RUNTIME_DIR="$l/run" HOME="$l" HYPRLAND_INSTANCE_SIGNATURE=x RONINOS_LEAVE_PATIENCE="${patience:-1}" RONINOS_LEAVE_GRACE=1 \
    RONINOS_LEAVE_LIMIT="${limit:-20}" RONINOS_LEAVE_MUTE="${mute:-10}" timeout 30 bash "$BATS_TEST_DIRNAME/../packages/roninos-session/files/leave" "$@"
}
closes() { grep -c "window.close.*address:$1\"" "$l/log" || true; }

@test "leaving closes the open apps first, and not the browser, the shell or RoninHub" {
  leave_setup
  echo "999991 org.gnome.Nautilus" >"$w/a1"
  echo "999991 org.gnome.Nautilus" >"$w/a6"
  echo "999992 firefox" >"$w/a2"
  echo "999993 dev.duxlabs.shell" >"$w/a3"
  echo "999994 org.roninos.Hub" >"$w/a4"
  run leave reboot --keep org.roninos.Hub
  [ "$status" -eq 0 ]
  [ "$(ls "$w" | tr '\n' ' ')" = "a2 a3 a4 " ]
  [ ! -e "$l/notice" ]
  # nothing open: at once
  unlink "$w/a2"; unlink "$w/a3"; unlink "$w/a4"
  run leave poweroff
  [ "$status" -eq 0 ]
}

@test "an app with something unsaved holds up leaving, is named, and the person decides" {
  leave_setup
  mkdir -p "$l/.local/share/applications"
  printf '[Desktop Entry]\nName=Writer\nName[es]=Escritor\n' >"$l/.local/share/applications/libreoffice-writer.desktop"
  printf '[Desktop Entry]\nName=Mousepad\n[Desktop Action p]\nName=Preferences\n' >"$l/.local/share/applications/org.xfce.mousepad.desktop"
  echo "999991 libreoffice-writer" >"$w/a1"
  echo "999995 org.gnome.Loupe" >"$w/a5"
  echo libreoffice-writer >"$l/asks"
  echo stay >"$l/answer"
  run leave reboot
  [ "$status" -eq 1 ]
  [ "$(ls "$w")" = a1 ]
  grep -qx 'Writer is still open' "$l/notice"
  grep -qx 'go=Restart anyway' "$l/notice"
  # its window is brought to the front
  grep -qF 'hl.dsp.focus({ window = "address:a1" })' "$l/log"
  grep -qF 'hl.dsp.window.alter_zorder({ mode = "top", window = "address:a1" })' "$l/log"
  # taken away without an answer: stays
  printf '\n' >"$l/answer"
  run leave logout
  [ "$status" -eq 1 ]
  echo go >"$l/answer"
  run leave poweroff
  [ "$status" -eq 0 ]
  grep -qx 'go=Power off anyway' "$l/notice"
  # an app whose window does not carry the whole name of its file
  echo "999991 mousepad" >"$w/a1"
  echo mousepad >"$l/asks"
  run leave poweroff --locked
  [ "$status" -eq 3 ]
  [ "$output" = Mousepad ]
}

@test "saved while leaving waits: the notice goes and leaving goes on by itself" {
  leave_setup
  echo "999991 mousepad" >"$w/a1"
  echo mousepad >"$l/asks"
  (sleep 3; unlink "$w/a1") &
  run leave reboot
  [ "$status" -eq 0 ]
  grep -qx 'mousepad is still open' "$l/notice"
  grep -q 'CloseNotification 7' "$l/closed"
}

@test "Hyprland not answering is not taken for nothing being open" {
  # review 24 Dec: one failed answer, at the start or later, and it left with the text unsaved
  leave_setup
  echo "999991 mousepad" >"$w/a1"
  echo mousepad >"$l/asks"
  echo stay >"$l/answer"
  echo 1 >"$l/fails"
  run leave reboot
  [ "$status" -eq 1 ]
  [ "$(ls "$w")" = a1 ]
  : >"$l/answer"
  (sleep 2; echo 1 >"$l/fails"; sleep 2; [ -e "$w/a1" ] && echo waits >"$l/still"; unlink "$w/a1") &
  run leave reboot
  [ "$status" -eq 0 ]
  [ "$(cat "$l/still")" = waits ]
  # it never answers: it says so, and the person decides
  echo 9999 >"$l/fails"; echo "999991 mousepad" >"$w/a1"
  echo stay >"$l/answer"
  run leave reboot
  [ "$status" -eq 1 ]
  grep -qx "RoninOS can't tell which apps are open" "$l/notice"
  run leave reboot --locked
  [ "$status" -eq 3 ]
  [ -n "$output" ]
}

@test "Cancel in the app is staying, and its question does not come back" {
  # review 24 Dec: a question in a window of its own was asked again each time it was answered
  leave_setup
  echo "999991 mousepad" >"$w/a1"
  echo mousepad >"$l/dialog"
  (sleep 2; unlink "$w/qa1") &
  run leave reboot
  [ "$status" -eq 1 ]
  [ "$(closes a1)" -eq 1 ]
  [ "$(ls "$w")" = a1 ]
  grep -q 'CloseNotification 7' "$l/closed"
}

@test "Cancel is staying also when the question's window has the address of one already closed" {
  # Hyprland gives a new window the address of a closed one (seen 24 Dec): the second question was taken for the first document
  leave_setup
  echo "999991 mousepad" >"$w/a1"
  echo "999991 mousepad" >"$w/a2"
  echo mousepad >"$l/dialog"
  (sleep 2; unlink "$w/qa1"; unlink "$w/a1"; sleep 1; mv "$w/qa2" "$w/a1"; sleep 2; unlink "$w/a1") &
  run leave reboot
  [ "$status" -eq 1 ]
  [ "$(ls "$w")" = a2 ]
  [ "$(closes a2)" -eq 1 ]
  # and with no moment between the two: the new window is asked too
  leave_setup
  echo "999991 restore" >"$w/a1"
  echo mousepad >"$l/dialog"
  echo stay >"$l/answer"
  run leave reboot
  [ "$status" -eq 1 ]
  [ "$(closes a1)" -eq 2 ]
  [ "$(closes qa1)" -eq 0 ]
}

@test "saving a new document: the window where its name is chosen is left alone" {
  leave_setup
  echo "999991 mousepad" >"$w/a1"
  echo mousepad >"$l/dialog"
  # Save, then the file window of the app (or of the portal, another program), then it closes
  (sleep 1; unlink "$w/qa1"; sleep 0.3; echo "999997 xdg-desktop-portal-gtk" >"$w/f1"; sleep 3; [ -e "$w/f1" ] && echo there >"$l/still"; unlink "$w/f1"; sleep 0.3; unlink "$w/a1") &
  run leave reboot
  [ "$status" -eq 0 ]
  [ "$(cat "$l/still")" = there ]
  [ "$(closes a1)" -eq 1 ]
  [ "$(closes f1)" -eq 0 ]
  [ "$(closes qa1)" -eq 0 ]
}

@test "two unsaved documents of one app are asked about one after the other" {
  leave_setup
  echo "999991 mousepad" >"$w/a1"
  echo "999991 mousepad" >"$w/a2"
  echo mousepad >"$l/dialog"
  (sleep 2; closes a2 >"$l/second"; unlink "$w/qa1"; unlink "$w/a1"; sleep 2; unlink "$w/qa2"; unlink "$w/a2") &
  run leave reboot
  [ "$status" -eq 0 ]
  [ "$(cat "$l/second")" = 0 ]
  # each one is brought to the front before its question comes: the first was seen over the second's text
  [ "$(grep -n 'alter_zorder.*address:a2"' "$l/log" | head -n 1 | cut -d: -f1)" -lt "$(grep -n 'close.*address:a2"' "$l/log" | cut -d: -f1)" ]
  grep -qF 'hl.dsp.focus({ window = "address:qa1" })' "$l/log"
  # its own window has the keyboard before its question does: with "Cancel" it went to the app used before
  [ "$(grep -n 'focus.*address:a1"' "$l/log" | head -n 1 | cut -d: -f1)" -lt "$(grep -n 'focus.*address:qa1"' "$l/log" | head -n 1 | cut -d: -f1)" ]
  grep -qF 'hl.dsp.focus({ window = "address:qa2" })' "$l/log"
  [ "$(closes a1)" -eq 1 ]
  [ "$(closes a2)" -eq 1 ]
}

@test "a dialog that was already open is closed before its window, and is not named as another app" {
  leave_setup
  mkdir -p "$l/.local/share/applications"
  printf '[Desktop Entry]\nName=Writer\n' >"$l/.local/share/applications/writer.desktop"
  echo "999991 writer" >"$w/a1"
  echo "999991 sodialog" >"$w/a2"
  printf '%s\n' writer sodialog >"$l/asks"
  echo stay >"$l/answer"
  run leave reboot
  [ "$status" -eq 1 ]
  [ "$(closes a2)" -eq 1 ]
  [ "$(closes a1)" -eq 0 ]
  [ "$(grep -o 'hl.dsp.focus.*' "$l/log" | tail -n 1)" = 'hl.dsp.focus({ window = "address:a2" })' ]
  grep -qx 'Writer is still open' "$l/notice"
}

@test "an app opened while leaving waits is asked too" {
  leave_setup
  echo "999991 mousepad" >"$w/a1"
  printf '%s\n' mousepad writer >"$l/asks"
  (sleep 2; echo "999998 writer" >"$w/b1"; sleep 1; unlink "$w/a1"; sleep 2; [ -e "$w/b1" ] && echo waits >"$l/still"; unlink "$w/b1") &
  run leave reboot
  [ "$status" -eq 0 ]
  [ "$(cat "$l/still")" = waits ]
  [ "$(closes b1)" -eq 1 ]
}

@test "from the lock screen the apps still open are said there, also with another way out waiting" {
  leave_setup
  echo "999991 mousepad" >"$w/a1"
  echo mousepad >"$l/asks"
  run leave poweroff --locked
  [ "$status" -eq 3 ]
  [ "$output" = mousepad ]
  [ ! -e "$l/notice" ]
  # review 24 Dec: with RoninHub's restart waiting, powering off did nothing and said nothing
  (r=0; leave reboot || r=$?; echo "$r" >"$l/first") 3>&- &
  sleep 2
  run leave poweroff --locked
  [ "$status" -eq 3 ]
  [ "$output" = mousepad ]
  wait
  [ "$(cat "$l/first")" = 1 ]
}

@test "an app that opens its window again each time is said too, and does not hold it for ever" {
  # review 24 Dec: each window asked put the notice and the limit off
  for c in returns respawns; do
    leave_setup
    echo "999991 $c" >"$w/a1"
    echo stay >"$l/answer"
    run leave reboot
    [ "$status" -eq 1 ]
    grep -qx "$c is still open" "$l/notice"
    : >"$l/answer"
    limit=4 run leave reboot
    [ "$status" -eq 1 ]
  done
}

@test "a leaving that cannot say anything waits, and asked again it leaves; it does not wait for ever" {
  leave_setup
  echo "999991 mousepad" >"$w/a1"
  echo mousepad >"$l/asks"
  limit=3 run leave reboot
  [ "$status" -eq 1 ]
  grep -q 'CloseNotification 7' "$l/closed"
  # the shell gone (it fails at once) or hung (no answer): it left with the text unsaved
  for n in 'exit 1' 'exec sleep 30'; do
    printf '#!/bin/bash\n%s\n' "$n" >"$l/bin/notify-send"
    limit=4 run leave poweroff
    [ "$status" -eq 1 ]
    : >"$l/log"
    (r=0; leave poweroff || r=$?; echo "$r" >"$l/first") 3>&- &
    sleep 2.5
    # again at once is not having read it, however many times: the one before goes on, and asks nothing twice
    for _ in 1 2; do
      mute=3 run leave poweroff
      [ "$status" -eq 1 ]
    done
    [ "$(closes a1)" = 1 ]
    # it counts from the first time it could not be shown, not from the last
    sleep 2.5
    mute=3 run leave poweroff
    [ "$status" -eq 0 ]
    unlink "$w/a1"
    wait
    [ "$(cat "$l/first")" = 0 ]
    echo "999991 mousepad" >"$w/a1"
  done
}

@test "with the shell slow, leaving asked twice waits for the notice, and the person decides" {
  # review 24 Dec: the second time left, with nobody having seen it
  leave_setup
  echo mousepad >"$l/asks"
  sed -i 's/^echo 7$/sleep 3; echo 7/' "$l/bin/notify-send"
  for a in stay go; do
    echo "999991 mousepad" >"$w/a1"
    echo "$a" >"$l/answer"
    (r=0; leave poweroff || r=$?; echo "$r" >"$l/first") 3>&- &
    sleep 2
    run leave poweroff
    [ "$status" -eq 1 ]
    run leave poweroff
    [ "$status" -eq 1 ]
    wait
    [ "$(cat "$l/first")" = "$([ "$a" = go ]; echo $?)" ]
  done
  # what one that was killed left behind does not count
  : >"$l/answer"
  echo 1 >"$l/run/roninos-leave.mute"
  (r=0; leave poweroff || r=$?; echo "$r" >"$l/first") 3>&- &
  sleep 2
  run leave poweroff
  [ "$status" -eq 1 ]
  unlink "$w/a1"
  wait
}

@test "the power button asks the open apps also when the shell does not answer" {
  # review 24 Dec: with the shell slow or stopped it turned the PC off at once
  c=$(sed -n 's/^hl.bind("XF86PowerOff", hl.dsp.exec_cmd("\(.*\)"), { locked = true })$/\1/p' "$BATS_TEST_DIRNAME/../packages/roninos-session/files/home/.config/hypr/hyprland.lua")
  [ -n "$c" ]
  d=$(mktemp -d)
  printf '#!/bin/sh\necho off >>%s/did\n' "$d" >"$d/systemctl"
  printf '#!/bin/sh\necho "$@" >>%s/did\nexit $(cat %s/rc)\n' "$d" "$d" >"$d/leave"
  printf '#!/bin/sh\nexec sleep $(cat %s/slow)\n' "$d" >"$d/dms"
  chmod +x "$d"/{systemctl,leave,dms}
  c=${c//\/usr\/libexec\/roninos\//$d/}
  # it answers: the menu, and nothing else
  echo 0 >"$d/slow"; echo 0 >"$d/rc"
  PATH="$d:$PATH" sh -c "$c"
  [ ! -e "$d/did" ]
  # it does not: the apps are asked, and it turns off only when they let it
  echo 9 >"$d/slow"; echo 1 >"$d/rc"
  run env PATH="$d:$PATH" sh -c "$c"
  [ "$(cat "$d/did")" = poweroff ]
  echo 0 >"$d/rc"
  PATH="$d:$PATH" sh -c "$c"
  [ "$(tail -n 1 "$d/did")" = off ]
}

@test "the power button opens the power menu, only where Hyprland answers it" {
  setup_home
  hyprdump | grep -q 'XF86PowerOff'
  u="$BATS_TEST_DIRNAME/../packages/roninos-session/files/roninos-power-key.service"
  # run as systemd runs it: it took the quotes inside away, the check failed and the PC turned off (24 Dec)
  c=$(sed -n "s/^ExecCondition=\/bin\/sh -c '\(.*\)'\$/\1/p" "$u")
  [ -n "$c" ]
  [[ $c != *[\"\\%\$]* ]]
  d=$(mktemp -d)
  printf '#!/bin/sh\nprintf "bindl\\n\\tkey: XF86PowerOff\\n"\n' >"$d/hyprctl"
  chmod +x "$d/hyprctl"
  PATH="$d:$PATH" sh -c "$c"
  printf '#!/bin/sh\nprintf "bind\\n\\tkey: X\\n"\n' >"$d/hyprctl"
  run env PATH="$d:$PATH" sh -c "$c"
  [ "$status" -ne 0 ]
  grep -q '^ExecStart=/usr/bin/systemd-inhibit --what=handle-power-key --mode=block ' "$u"
  grep -qx 'PartOf=graphical-session.target' "$u"
}

@test "the browsers leaving does not ask are those of the window rule" {
  a=$(sed -n "s/^browsers='\(.*\)'$/\1/p" "$BATS_TEST_DIRNAME/../packages/roninos-session/files/leave")
  setup_home
  b=$(hyprdump | sed -n 's/^activate=(?i)^(\(.*\))\$$/\1/p')
  [ -n "$a" ]
  [ "$a" = "$b" ]
}

@test "three desktops are always there, as in KDE, even with no windows on them" {
  # owner 2026-12-14: "siempre hay solo uno ... en kubuntu siempre tengo 3"
  setup_home
  out=$(hyprdump); echo "$out"
  grep -qx 'persistent=1 2 3' <<<"$out"
}

@test "the next and previous desktop are those of the same screen: a window never jumps to another one (owner 23 Dec)" {
  # "e+1" counts every screen's: from the main one's third desktop a game went to the other screen
  setup_home; f="$home/.config/hypr/dms/binds.lua"
  ! grep -n 'workspace = "e[+-]' "$f" || false
  grep -qF 'hl.bind("SUPER + CTRL + down", hl.dsp.window.move({ workspace = "m+1" }))' "$f"
  grep -qF 'hl.bind("SUPER + Page_Down", hl.dsp.focus({ workspace = "m+1" }))' "$f"
}

@test "the mouse stays where it is when a window is focused from the dock or the keyboard (owner 23 Dec: it jumped to the app)" {
  setup_home; hyprdump | grep -qx 'no_warps=true'
}

@test "every screen has three desktops of its own, the main one 1 to 3, and an unplugged screen's go (owner 23 Dec)" {
  setup_home; command -v lua5.4 >/dev/null || { apt-get update -qq; DEBIAN_FRONTEND=noninteractive apt-get install -y -qq lua5.4 >/dev/null; }
  cat > "$home/ws.lua" <<'EOL'
local handlers, kept = {}, {}
local screens = { { id = 0, name = "HDMI-A-1", width = 1920, height = 1080, refresh_rate = 60 }, { id = 1, name = "DP-1", width = 2560, height = 1440, refresh_rate = 144 } }
hl = { monitor = function() end, on = function(ev, fn) handlers[ev] = fn end, get_monitors = function() return screens end,
  dsp = { focus = function() end }, dispatch = function() end, exec_cmd = function() end,
  workspace_rule = function(r) kept[tonumber(r.workspace)] = r.persistent and r.monitor .. (r.default and "*" or "") or nil end }
local function show(what) local s = {} for i = 1, 12 do if kept[i] then s[#s + 1] = i .. "=" .. kept[i] end end print(what .. ": " .. table.concat(s, " ")) end
dofile("roninos/monitors.lua"); show("start")
handlers["monitor.removed"](screens[2]); show("main unplugged")   -- still listed while the event runs
screens = { screens[1] }; handlers["monitor.added"]({ name = "HDMI-A-1" }); show("one")
screens[2] = { id = 2, name = "DP-1", width = 2560, height = 1440, refresh_rate = 144 }
screens[3] = { id = 3, name = "DP-2", width = 1920, height = 1080, refresh_rate = 60 }
handlers["monitor.added"](screens[2]); show("three")
-- another main screen chosen: Hyprland left an empty desktop 10 on the one that lost 1-3
hl.dsp.focus = function(t) return "focus " .. (t.workspace or t.monitor) end; hl.dispatch = print
hl.timer = function(fn, o) assert(o.type == "oneshot"); fn() end   -- the desktops move after the event
screens[2].focused = true; screens[1].active_workspace = { id = 10, windows = 0 }; screens[2].active_workspace = { id = 1, windows = 0 }
handlers["config.reloaded"]()
screens[1].active_workspace.windows = 1; print("-- in use"); handlers["config.reloaded"]()
EOL
  out=$(cd "$home/.config/hypr" && HOME="$home" lua5.4 "$home/ws.lua"); echo "$out"
  grep -qxF 'start: 1=DP-1* 2=DP-1 3=DP-1 4=HDMI-A-1* 5=HDMI-A-1 6=HDMI-A-1' <<<"$out"
  grep -qxF 'main unplugged: 1=HDMI-A-1* 2=HDMI-A-1 3=HDMI-A-1' <<<"$out"
  grep -qxF 'one: 1=HDMI-A-1* 2=HDMI-A-1 3=HDMI-A-1' <<<"$out"
  grep -qxF 'three: 1=DP-1* 2=DP-1 3=DP-1 4=HDMI-A-1* 5=HDMI-A-1 6=HDMI-A-1 7=DP-2* 8=DP-2 9=DP-2' <<<"$out"
  [ "$(sed -n '/^focus/p' <<<"$out" | tr '\n' ' ')" = "focus 4 focus DP-1 " ]   # back to its first, and the focus stays; not when it has windows
  # the one chosen in Settings comes first
  mkdir -p "$home/.config/roninos"; echo HDMI-A-1 > "$home/.config/roninos/primary-screen"
  out=$(cd "$home/.config/hypr" && HOME="$home" lua5.4 "$home/ws.lua"); echo "$out"
  grep -qxF 'start: 1=HDMI-A-1* 2=HDMI-A-1 3=HDMI-A-1 4=DP-1* 5=DP-1 6=DP-1' <<<"$out"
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

@test "title bars look like KDE's Breeze: centred title, clean minimize, maximize and close icons" {
  # 2026-12-10: DejaVu's ⌄ ⌃ ✕ came out small and off-centre (owner: "se ven mal"). The icons are
  # Material Symbols glyphs (expand_more, expand_less, close), the font DMS ships, found through fontconfig.
  setup_home
  out=$(hyprdump); echo "$out"
  grep -qx 'bar_text_align=center' <<<"$out"
  grep -q '^bar_text_font=.*Material Symbols Rounded' <<<"$out"
  # added right to left: close, maximize, minimize
  [ "$(grep '^button=' <<<"$out" | cut -c8-10)" = $'\n\n' ]
}

# light apps had a dark bar (owner 26 Dec: "que el color de la barra dependa de si RoninOS está en modo oscuro o modo blanco")
@test "title bars are light in light mode and dark in dark mode, their buttons too" {
  setup_home
  # nothing behind the icons: the bar's own colour there was a lighter circle on a see-through window without focus
  light='rgb(232629) on rgba(00000000)'; dark='rgb(fcfcfc) on rgba(00000000)'
  bar() { hyprdump | grep -E '^(bar_color|button_colors)='; }
  is_light() { grep -qx 'bar_color=rgb(e3e5e7) text=rgb(232629)' <<<"$1" && grep -qxF "button_colors=$light, $light, $light" <<<"$1"; }
  is_dark() { grep -qx 'bar_color=rgb(272c31) text=rgb(fcfcfc)' <<<"$1" && grep -qxF "button_colors=$dark, $dark, $dark" <<<"$1"; }
  s="$home/.local/state/dms/session.json"
  export HOME="$home"; unset XDG_STATE_HOME
  out=$(bar); echo "a new account: $out"; is_dark "$out"
  sed -i 's/"isLightMode": false/"isLightMode": true/' "$s"; grep -q '"isLightMode": true' "$s"
  out=$(bar); echo "light: $out"; is_light "$out"
  echo '{"isLightMode":true,"x":1}' > "$s"; out=$(bar); echo "written in one line: $out"; is_light "$out"
  mkdir -p "$home/st/dms"; echo '{"isLightMode": false}' > "$home/st/dms/session.json"
  out=$(XDG_STATE_HOME="$home/st" bar); echo "the state kept elsewhere: $out"; is_dark "$out"
  echo '{' > "$s"; out=$(bar); echo "a broken file: $out"; is_dark "$out"
  rm "$s"; out=$(bar); echo "no file: $out"; is_dark "$out"
}

@test "the title bar is part of the window, so a panel or frame cannot cover it" {
  # 2026-12-10: with DMS background blur on, the bar of a maximized window was squashed under the top panel.
  setup_home
  out=$(hyprdump); echo "$out"
  grep -qx 'bar_part_of_window=true' <<<"$out"
}

@test "what the blur behind a panel leaves on the graphics card does not cut a title bar (28 Dec)" {
  # Hyprland leaves the stencil's write mask at 0 after a blur: the bar has to open it before it clears the
  # stencil, or it is cut by what was there (12 px at y=80; all of it with the Modern and Island looks)
  p=$(mktemp -d); dpkg-deb -x "$DEBS"/hyprland-plugin-hyprbars_*_amd64.deb "$p"
  calls=$(objdump -d --no-show-raw-insn --demangle "$p/usr/lib/x86_64-linux-gnu/hyprland/plugins/libhyprbars.so" \
    | awk '/^[0-9a-f]+ </ {p = /CHyprBar::renderPass/} p && /call/ && /<gl(StencilMask|Clear)@plt>/ {print $NF}')
  echo "$calls"
  [ "$(head -n 1 <<<"$calls")" = '<glStencilMask@plt>' ]
  grep -qx '<glClear@plt>' <<<"$calls"
}

@test "a title bar takes no input while the session is locked" {
  p=$(mktemp -d); dpkg-deb -x "$DEBS"/hyprland-plugin-hyprbars_*_amd64.deb "$p"
  calls=$(objdump -d --no-show-raw-insn --demangle "$p/usr/lib/x86_64-linux-gnu/hyprland/plugins/libhyprbars.so" \
    | awk '/^[0-9a-f]+ </ {p = /<CHyprBar::handleDownEvent\(/} p && /call/ {print}')
  head -n 3 <<<"$calls"
  # asked before anything else is done with the press
  [[ "$(head -n 1 <<<"$calls")" == *'<CSessionLockManager::isSessionLocked()'* ]]
}

@test "windows float like KDE: every window opens floating and centred, none is forced to tile" {
  setup_home
  out=$(hyprdump); echo "$out"
  grep -qx 'float=.*\.\*.*' <<<"$out"
  grep -qx 'tile=' <<<"$out"
}

@test "dynamic tiling is off by default and RoninHub turns it on with a file, read when Hyprland loads its config" {
  # owner 2026-12-11: a Desktop switch in RoninHub, off by default
  setup_home
  out=$(HOME="$home" hyprdump); grep -qx 'float=.*\.\*.*' <<<"$out"
  mkdir -p "$home/.config/roninos"; touch "$home/.config/roninos/tiling.on"
  out=$(HOME="$home" hyprdump); echo "$out"
  run grep -qx 'float=.*\.\*.*' <<<"$out"; [ "$status" -ne 0 ]
  # the apps that always float still do; the rest split the screen (dwindle)
  grep -q '^float=.*gnome-calculator' <<<"$out"
  grep -q 'layout = "dwindle"' "$home/.config/hypr/hyprland.lua"
}

@test "minimize hides a window, from its own button, its title bar or the dock, and the dock brings it back" {
  setup_home
  out=$(hyprdump); echo "$out"
  grep -q 'button=.*special:minimized' <<<"$out"
  # what the events do, run (audit 20 Dec: this test only looked for their names)
  w="{ class = 'org.gnome.Nautilus', workspace = { name = '1' } }"
  hidden="{ class = 'org.gnome.Nautilus', workspace = { name = 'special:minimized' } }"
  f=$(HL_SHOW_ARGS=1 HL_RUN=window.minimize HL_ARG="$w" HL_ARG2=true hyprdump); echo "$f"
  grep -qx 'move special:minimized follow=false' <<<"$f"
  # Hyprland's question about an app that hung stays in sight
  f=$(HL_SHOW_ARGS=1 HL_RUN=window.minimize HL_ARG="${w/org.gnome.Nautilus/roninos-dialog}" HL_ARG2=true hyprdump); echo "$f"
  ! grep -q '^move ' <<<"$f" || false
  # the app asks to be shown again, or the dock focuses it: back on the desktop on screen
  for ev in window.minimize window.active; do
    f=$(HL_SHOW_ARGS=1 HL_RUN=$ev HL_ARG="$hidden" HL_ARG2=false hyprdump); echo "$f"
    grep -qx 'move active follow=true' <<<"$f"
    grep -qx 'dispatch focus' <<<"$f"
  done
  # a window on screen that is focused, or un-minimized, stays where it is
  for ev in window.minimize window.active; do
    f=$(HL_SHOW_ARGS=1 HL_RUN=$ev HL_ARG="$w" HL_ARG2=false hyprdump)
    ! grep -q '^move \|^dispatch ' <<<"$f" || false
  done
}

@test "apps that ask for a terminal (fish, Python) open in GNOME Terminal" {
  # DMS runs Terminal=true apps in $TERMINAL, else xterm, which RoninOS does not have.
  setup_home
  out=$(hyprdump); echo "$out"
  grep -qx 'env TERMINAL=x-terminal-emulator' <<<"$out"
  # DMS can start before the session environment reaches systemd, so its own setting says it too
  [ "$(jq -r .terminalOverride "$home/.local/state/dms/session.json")" = x-terminal-emulator ]
}

@test "a window bigger than the screen opens shrunk to fit, title bar on screen" {
  setup_home
  # run (audit 20 Dec: this test only looked for the event's name). A 2560x1600 window on a
  # 1920x1080 screen with a 40 px bar on top: shrunk inside the free area, moved below the bar
  screen="{ x = 0, y = 0, width = 1920, height = 1080, scale = 1, reserved = { top = 40, bottom = 0, left = 0, right = 0 } }"
  f=$(HL_SHOW_ARGS=1 HL_RUN=window.open HL_ARG="{ class = 'org.gnome.Nautilus', floating = true, monitor = $screen, at = { x = 0, y = 0 }, size = { x = 2560, y = 1600 } }" hyprdump); echo "$f"
  read -r _ w h <<<"$(grep '^resize ' <<<"$f" | head -n 1)"
  [ "$w" -le 1920 ]
  [ "$h" -le 1040 ]
  grep -qx 'dispatch window.move' <<<"$f"
  # one that fits is left as it is
  f=$(HL_SHOW_ARGS=1 HL_RUN=window.open HL_ARG="{ class = 'org.gnome.Nautilus', floating = true, monitor = $screen, at = { x = 100, y = 100 }, size = { x = 800, y = 600 } }" hyprdump)
  ! grep -q '^resize \|^dispatch ' <<<"$f" || false
}

@test "a window as tall as the free area opens with its title bar below the top bar" {
  setup_home
  # an app that remembers its maximized size (Spotify, VM 25 Dec): it fits, so Hyprland only centred it, 15 px
  # too high for the bar above it, and its buttons were under the panel. Free area here: 1920x1010
  screen="{ x = 0, y = 0, width = 1920, height = 1080, scale = 1, reserved = { top = 40, bottom = 0, left = 0, right = 0 } }"
  one() { HL_SHOW_ARGS=1 HL_RUN=window.open HL_ARG="{ class = '${3:-spotify}', floating = ${4:-true}, monitor = $screen, at = { x = $1 }, size = { x = $2 } }" hyprdump; }
  # as big as the free area: 90% of it, centred, as one restored from maximized
  f=$(one '0, y = 55' '1920, y = 1010'); echo "$f"
  grep -qx 'resize 1728 909' <<<"$f"
  grep -qx 'move to 96 120' <<<"$f"
  # only tall: it keeps its size and goes down
  f=$(one '460, y = 60' '1000, y = 1000'); echo "$f"
  ! grep -q '^resize ' <<<"$f" || false
  grep -qx 'move to 460 70' <<<"$f"
  # its bar shows already: nothing moves
  f=$(one '460, y = 70' '1000, y = 980')
  ! grep -q '^resize \|^dispatch ' <<<"$f" || false
  # one that opens maximized (1) or full screen (2) already has its place
  f=$(one '0, y = 70' '1920, y = 1010' spotify 'true, fullscreen = 1')
  ! grep -q '^resize \|^dispatch ' <<<"$f" || false
  f=$(one '0, y = 0' '1920, y = 1080' mpv 'true, fullscreen = 2')
  ! grep -q '^resize \|^dispatch ' <<<"$f" || false
  # a scaled screen: its free area has decimals (1706.67 x 890), a window has none
  scaled="{ x = 0, y = 0, width = 2560, height = 1440, scale = 1.5, reserved = { top = 40, bottom = 0, left = 0, right = 0 } }"
  f=$(HL_SHOW_ARGS=1 HL_RUN=window.open HL_ARG="{ class = 'spotify', floating = true, monitor = $scaled, at = { x = 0, y = 55 }, size = { x = 1706, y = 890 } }" hyprdump); echo "$f"
  grep -qx 'resize 1535 801' <<<"$f"
  # a small one placed by its app (a menu of Steam's) stays by the mouse, a game and a tiled one too
  f=$(one '900, y = 42' '300, y = 400' steam)
  ! grep -q '^resize \|^dispatch ' <<<"$f" || false
  f=$(one '0, y = 55' '1000, y = 1000' steam_app_10)
  ! grep -q '^resize \|^dispatch ' <<<"$f" || false
  f=$(one '0, y = 55' '1000, y = 1000' spotify false)
  ! grep -q '^resize \|^dispatch ' <<<"$f" || false
}

@test "the screen behind the desktop is black, not Hyprland's grey" {
  setup_home
  out=$(hyprdump); echo "$out"
  grep -qx 'background_color=rgb(000000)' <<<"$out"
}

@test "the dock sits close to the bottom edge and hides when a window covers it" {
  # owner 2026-12-10: keep smart auto-hide; the bottom edge brings it back (dms.bats).
  # owner 23 Dec: Frame, 2 px from the frame it joins.
  setup_home
  c=$(jq -c '.dockConfigs // {} | .. | objects | select(has("smartAutoHide"))' "$home/.config/dms/settings.json" | head -1)
  [ -n "$c" ]
  [ "$(jq .smartAutoHide <<<"$c")" = true ]
  [ "$(jq .margin <<<"$c")" -le 8 ]
  [ "$(jq .useOverlayLayer <<<"$c")" = false ]
}

@test "the Windows key on its own opens the app launcher, as the dock's launcher button does" {
  # owner 2026-12-11: no Overview (fewer parts that can break); the Windows key opens the launcher
  setup_home
  out=$(hyprdump); echo "$out"
  grep -qx 'bind SUPER + Super_L release' <<<"$out"
  grep -qx 'bind SUPER + Super_R release' <<<"$out"
  grep -q 'hl.dsp.exec_cmd("dms ipc call spotlight toggle")' "$home/.config/hypr/roninos/keys.lua"
  ! grep -rqi 'overview' "$home/.config/hypr" || false
  [ "$(jq '[.dockConfigs[].openOnOverview] | any' "$home/.config/dms/settings.json")" = false ]
}

@test "windows resize by dragging their edges" {
  setup_home
  out=$(hyprdump); echo "$out"
  grep -qx 'resize_on_border=true' <<<"$out"
}

@test "a window restored from maximized is put back below the top bar" {
  setup_home
  out=$(hyprdump); echo "$out"
  grep -q '^events=.*window\.fullscreen' <<<"$out"
}

@test "GTK 3 apps use the shell's greys; GTK 4 apps (Files) keep GNOME's and follow light mode at once (owner 19 Dec)" {
  # GTK 4 reads gtk.css once: Files' background process kept the dark greys after a switch to light
  setup_home
  # and GTK 3 at each app's start: the colours go in the shell's copy of the theme, not in this file,
  # which only has to name dank-colors.css for the shell to do it (tests/dms.bats)
  ! grep -q '^@import' "$home/.config/gtk-3.0/gtk.css" || false
  grep -q 'dank-colors\.css' "$home/.config/gtk-3.0/gtk.css"
  ! grep -q 'dank-colors' "$home/.config/gtk-4.0/gtk.css" || false
}

@test "the top bar has the battery (DMS shows it only on laptops)" {
  setup_home
  jq -e '.barConfigs[0].rightWidgets | map(if type == "object" then .id else . end) | index("battery")' "$home/.config/dms/settings.json"
}

@test "the top bar has no clipboard, keep-awake or DMS updater button: the user adds them in settings" {
  # owner 2026-12-14. Updates are RoninHub's: it notifies them, and DMS's updater would run apt
  # around RoninHub's restart-time system updates.
  setup_home
  ids=$(jq -r '.barConfigs[0] | (.leftWidgets + .centerWidgets + .rightWidgets)[] | if type == "object" then .id else . end' "$home/.config/dms/settings.json")
  echo "$ids"
  for w in clipboard idleInhibitor systemUpdate; do ! grep -qx "$w" <<<"$ids" || false; done
  for w in notificationButton controlCenterButton powerMenuButton battery workspaceSwitcher clock; do grep -qx "$w" <<<"$ids"; done
}

@test "the bar's music widget is off by default in every look, and stays in the bar's list to turn on in Settings (owner 23 Dec)" {
  for f in packages/roninos-session/files/home/.config/dms/settings.json packages/roninhub/data/looks/*/look.json; do
    [ "$(jq -c '[.. | objects | select(.id? == "music") | .enabled]' "$f")" = '[false]' ] || { echo "$f"; false; }
  done
}

@test "RoninHub's looks with a top bar (Frame, Focus, Modern) have the same buttons as the default bar" {
  # owner 2026-12-14: applying a look must not bring back the buttons taken off the bar
  ids() { jq -c "$1 | [(.leftWidgets + .centerWidgets + .rightWidgets)[] | if type == \"object\" then .id else . end]" "$2"; }
  want=$(ids '.barConfigs[0]' packages/roninos-session/files/home/.config/dms/settings.json)
  for l in frame focus modern; do
    got=$(ids '.keys["barConfigs/default"]' "packages/roninhub/data/looks/$l/look.json")
    [ "$got" = "$want" ] || { echo "$l: $got"; echo "want: $want"; false; }
  done
}

@test "a new user's desktop is RoninHub's first look, key by key: its card shows as the one in use, and applying it changes nothing" {
  # 23 Dec: the look set the pop-ups' opacity to 100% where a new desktop has the owner's 80%
  first=$(for f in packages/roninhub/data/looks/*/look.json; do echo "$(jq .order "$f") $f"; done | sort -n | head -n 1 | cut -d' ' -f2)
  [ "$first" = packages/roninhub/data/looks/frame/look.json ]
  run python3 -I - packages/roninos-session/files/home/.config/dms/settings.json "$first" <<'PY'
import json, sys
s, keys = json.load(open(sys.argv[1])), json.load(open(sys.argv[2]))["keys"]
bad = []
for path, want in keys.items():
    top, _, i = path.partition("/")
    have = s.get(top)
    if i:
        have = next((e for e in have or [] if e["id"] == i), None)
    if have != want:
        bad.append(path)
print(bad)
sys.exit(1 if bad else 0)
PY
  echo "$output"; [ "$status" -eq 0 ]
  # every look sets the same keys, or switching would leave some of the look before; none the opacity
  for f in packages/roninhub/data/looks/*/look.json; do
    [ "$(jq -c '.keys | keys' "$f")" = "$(jq -c '.keys | keys' "$first")" ] || { echo "$f sets other keys"; false; }
    [ "$(jq '.keys | has("popupTransparency")' "$f")" = false ]
  done
}

@test "DMS leaves every look as it is written, so RoninHub shows which one is in use" {
  # 23 Dec: DMS renamed one battery setting when it started, and no card showed as the one in use
  s=$(mktemp -d); dpkg-deb -x "$(ls "$DEBS"/dms_*_amd64.deb)" "$s"
  command -v node >/dev/null || { apt-get update -qq && apt-get install -y -qq nodejs >/dev/null; }
  t="$BATS_TEST_DIRNAME/fixtures/looks-migration-test.js"
  c="$s/usr/share/quickshell/dms/Common"
  d=packages/roninos-session/files/home/.config/dms/settings.json
  run node "$t" "$c" "$d" packages/roninhub/data/looks/*/look.json
  echo "$output"; [ "$status" -eq 0 ]
  # and it sees one that DMS would change
  sed 's/"lowcharging"/"theme"/' packages/roninhub/data/looks/frame/look.json > "$s/look.json"
  run node "$t" "$c" "$d" "$s/look.json"
  [ "$status" -eq 1 ]
  grep -q batteryColorMode <<<"$output"
}

@test "a new account has its bin from the start, so the dock sees it fill and empty (owner 23 Dec)" {
  setup_home
  [ "$(stat -c %a "$home/.local/share/Trash" "$home/.local/share/Trash/files" "$home/.local/share/Trash/info" | sort -u)" = 700 ]
}

@test "the dock's trash is last, after the apps, by default and in every look" {
  # owner 2026-12-16: the trash had moved beside the app launcher (looks rework of 2026-12-12); it
  # goes back to the end, right of Settings
  # right after the apps; a look's own widgets after them (a clock, buttons) stay where they are
  # in the order the dock draws: the saved order first, then the widgets it doesn't name
  after() { jq -r "$1"' | (.widgets | map({(.id): .widgetId}) | add) as $w | (.widgets | map(.id)) as $ids
    | [.order[]? | select($w[.])] | . + ($ids - .) | map($w[.]) | index("dockTrash") - index("appsDock")' "$2"; }
  got=$(after '.dockConfigs[0]' packages/roninos-session/files/home/.config/dms/settings.json)
  [ "$got" = 1 ] || { echo "default: $got"; false; }
  for f in packages/roninhub/data/looks/*/look.json; do
    got=$(after '.keys["dockConfigs/dock"]' "$f")
    [ "$got" = 1 ] || { echo "$f: $got"; false; }
  done
}

@test "RoninHub's Hyprland settings (~/.config/hypr/roninos/user.lua) load last and win" {
  setup_home
  printf 'hl.config({ decoration = { inactive_opacity = 1.0 } })\n' > "$home/.config/hypr/roninos/user.lua"
  out=$(hyprdump); echo "$out"
  grep -qx 'inactive_opacity=1.0' <<<"$out"
  # a broken file never stops the session's own config
  printf 'this is not lua\n' > "$home/.config/hypr/roninos/user.lua"
  out=$(hyprdump); echo "$out"
  grep -qx 'inactive_opacity=0.92' <<<"$out"
  grep -qx 'resize_on_border=true' <<<"$out"
}

@test "the session starts the apps set to open at login (XDG autostart)" {
  grep -qx 'Wants=xdg-desktop-autostart.target' "$x/usr/lib/systemd/user/hyprland-session.target"
}

@test "the wallpaper shows while the shell starts, and goes once the shell is up (owner 24 Dec: black after the password)" {
  setup_home
  [ -L "$x/usr/lib/systemd/user/hyprland-session.target.wants/roninos-early-wallpaper.service" ]
  dpkg-deb -f "$DEBS"/roninos-session_*_all.deb Depends | grep -qw swaybg
  mkdir "$x/bin"
  printf '#!/bin/sh\nprintf "%%s\\n" "$*" > "$OUT"\nexec sleep 30\n' > "$x/bin/swaybg"
  printf '#!/bin/sh\n[ -e "$OUT" ]\n' > "$x/bin/systemctl"
  chmod 755 "$x/bin/"*
  early() { rm -f "$x/out"; env PATH="$x/bin:$PATH" OUT="$x/out" HOME="$home" XDG_STATE_HOME= XDG_CONFIG_HOME= RONINOS_EARLY_WALLPAPER_STEP=0.1 RONINOS_EARLY_WALLPAPER_REST=0.3 timeout 10 "$x/usr/libexec/roninos/early-wallpaper"; }
  s="$home/.local/state/dms/session.json"
  # RoninOS's own, as a new account has it, if it is there; the program ends by itself
  pic="$x/a picture.png"; : > "$pic"
  jq --arg p "$pic" '.wallpaperPath = $p' "$s" > "$x/s"; cp "$x/s" "$s"
  early
  [ "$(cat "$x/out")" = "-o * -c #000000 -m fill -i $pic" ]
  # one for each screen, a plain colour among them
  jq '.perMonitorWallpaper = true | .monitorWallpapers = {"DP-2": "#102030"}' "$x/s" > "$s"
  early
  [ "$(cat "$x/out")" = "-o * -c #000000 -m fill -i $pic -o DP-2 -c #102030" ]
  # what it can't show, or isn't there, is left alone
  for w in /nowhere.png /a/video.mp4 "" we:123; do
    jq --arg p "$w" '.wallpaperPath = $p' "$x/s" > "$s"
    early
    [ ! -e "$x/out" ]
  done
  rm "$s"
  early
  [ ! -e "$x/out" ]
}

@test "Super+T and Super+Return open the default terminal (xdg-terminal-exec)" {
  setup_home
  grep -qx 'hl.bind("SUPER + T", hl.dsp.exec_cmd("xdg-terminal-exec"))' "$home/.config/hypr/dms/binds.lua"
  grep -qx 'hl.bind("SUPER + Return", hl.dsp.exec_cmd("xdg-terminal-exec"))' "$home/.config/hypr/dms/binds.lua"
}

@test "Rust works at the first cargo: rustup's default is stable, downloaded on first use" {
  setup_home
  grep -qx 'default_toolchain = "stable"' "$home/.rustup/settings.toml"
  grep -qx 'version = "12"' "$home/.rustup/settings.toml"
}

@test "the app menu finds Flathub apps, the first one included (owner 18 Dec: Steam missing from it)" {
  # the session's XDG_DATA_DIRS has Flatpak's two export folders, once each
  e=$(mktemp -d); b=$(mktemp -d)
  printf '#!/bin/sh\nshift 2; exec "$@"\n' > "$b/systemd-cat"
  printf '#!/bin/sh\necho "$XDG_DATA_DIRS"\n' > "$b/start-hyprland"
  printf '#!/bin/sh\nexit 0\n' > "$b/roninos-session-setup"
  chmod +x "$b"/*
  sed "s|/usr/bin/roninos-session-setup|$b/roninos-session-setup|" "$x/usr/bin/roninos-session" > "$b/session"
  run env -u XDG_DATA_DIRS HOME="$home" PATH="$b:/usr/bin:/bin" RONINOS_SESSION_ENV_DIR="$e" sh "$b/session"
  [ "$output" = "$home/.local/share/flatpak/exports/share:/var/lib/flatpak/exports/share:/usr/local/share:/usr/share:$home/.local/share/roninos/steam" ]
  run env XDG_DATA_DIRS=/var/lib/flatpak/exports/share:/usr/share HOME="$home" PATH="$b:/usr/bin:/bin" RONINOS_SESSION_ENV_DIR="$e" sh "$b/session"
  [ "$output" = "$home/.local/share/flatpak/exports/share:/var/lib/flatpak/exports/share:/usr/share:$home/.local/share/roninos/steam" ]
  # A game's dock icon was a letter (owner 19 Dec): Steam from Flathub keeps the games' icons
  # (steam_icon_<id>, the name the dock looks for) in its own folder. Only its icons are seen, not
  # its launchers, whose "steam" command exists only inside Steam's sandbox
  # The dock (Qt) looks for the icon folders when it starts and never again: they are there from the
  # start, with a link per size (owner 23 Dec: still a letter, in the session Steam was installed in)
  [ ! -L "$home/.local/share/roninos/steam/icons" ]
  [ "$(readlink "$home/.local/share/roninos/steam/icons/hicolor/256x256")" = "$home/.var/app/com.valvesoftware.Steam/.local/share/icons/hicolor/256x256" ]
  [ -d "$home/.local/share/icons/hicolor" ]
  # an account from roninos-session < 0.1.21, where icons was a link
  rm -rf "$home/.local/share/roninos/steam/icons"; mkdir -p "$home/.var/app/com.valvesoftware.Steam/.local/share/icons/hicolor/64x64"
  ln -s "$home/.var/app/com.valvesoftware.Steam/.local/share/icons" "$home/.local/share/roninos/steam/icons"
  run env HOME="$home" PATH="$b:/usr/bin:/bin" RONINOS_SESSION_ENV_DIR="$e" sh "$b/session"
  [ -L "$home/.local/share/roninos/steam/icons/hicolor/64x64" ]
  [ -d "$home/.var/app/com.valvesoftware.Steam/.local/share/icons/hicolor/64x64" ]
  [ ! -e "$home/.local/share/roninos/steam/applications" ]
  # the folders exist before the first app is installed: the menu does not see a folder made later
  grep -qx 'd /var/lib/flatpak/exports/share/applications 0755 root root -' "$x/usr/lib/tmpfiles.d/roninos-flatpak-exports.conf"
  setup_home
  [ -d "$home/.local/share/flatpak/exports/share/applications" ]
}

@test "the shell finds dank-colors.css from the first login (it writes the colours later)" {
  setup_home
  [ -f "$home/.config/gtk-3.0/dank-colors.css" ]
}

@test "the lock screen clock is where Settings shows it: top centre, no automatic placement (owner 18 Dec)" {
  setup_home
  s="$home/.config/dms/settings.json"
  [ "$(jq -r '.lockScreenWidgetInstances[] | select(.widgetType == "desktopClock") | .config.autoPosition' "$s")" = false ]
  [ "$(jq -r '[.lockScreenWidgetInstances[].widgetType] | join(" ")' "$s")" = "desktopClock lockDate lockAuth lockNotifications lockStatus lockPower" ]
}

@test "the session reads drop-in environment files first (the Nvidia driver puts its variables there)" {
  e=$(mktemp -d); b=$(mktemp -d)
  printf 'export RONINOS_TEST_A=1\n' > "$e/50-a.sh"; printf 'RONINOS_TEST_B="$RONINOS_TEST_A"2\n' > "$e/60-b.sh"
  printf '#!/bin/sh\nshift 2; exec "$@"\n' > "$b/systemd-cat"
  printf '#!/bin/sh\necho "A=$RONINOS_TEST_A B=$RONINOS_TEST_B"\n' > "$b/start-hyprland"
  printf '#!/bin/sh\nexit 0\n' > "$b/roninos-session-setup"
  chmod +x "$b"/*
  sed "s|/usr/bin/roninos-session-setup|$b/roninos-session-setup|" "$x/usr/bin/roninos-session" > "$b/session"
  run env PATH="$b:/usr/bin:/bin" RONINOS_SESSION_ENV_DIR="$e" sh "$b/session"
  [ "$status" -eq 0 ]; [ "$output" = "A=1 B=12" ]
  # no drop-ins: the session still starts
  run env PATH="$b:/usr/bin:/bin" RONINOS_SESSION_ENV_DIR="$e/none" sh "$b/session"
  [ "$status" -eq 0 ]; [ "$output" = "A= B=" ]
}

@test "RoninHub opens by itself at the first login after installing, and never again" {
  # owner 2026-12-11: RoninHub is the first app people see, without starting it at every login
  u="$x/usr/lib/systemd/user/roninos-first-login.service"
  [ "$(readlink "$x/usr/lib/systemd/user/hyprland-session.target.wants/roninos-first-login.service")" = ../roninos-first-login.service ]
  grep -qx 'ExecStart=/usr/libexec/roninos/first-login' "$u"
  f="$x/usr/libexec/roninos/first-login"
  b=$(mktemp -d); printf '#!/bin/sh\necho opened >> "%s/opened"\n' "$b" > "$b/roninhub"; chmod +x "$b/roninhub"
  run() { HOME="$home" XDG_STATE_HOME="$home/.local/state" PATH="$b:$PATH" RONINOS_CMDLINE="$1" "$f"; }
  # the live ISO is not an installed system: nothing opens there
  run "BOOT_IMAGE=/live/vmlinuz boot=live components quiet"
  [ ! -e "$b/opened" ]
  # first login of an installed system: RoninHub opens
  run "BOOT_IMAGE=/boot/vmlinuz root=UUID=1 ro quiet splash"
  [ "$(cat "$b/opened")" = opened ]
  # later logins: it does not open again
  run "BOOT_IMAGE=/boot/vmlinuz root=UUID=1 ro quiet splash"
  [ "$(wc -l < "$b/opened")" -eq 1 ]
}

@test "RoninOS colours are readable: accents and borders stand out 3:1 from every surface (WCAG, UI parts)" {
  python3 - "$x/usr/share/roninos/dms/roninos-theme.json" <<'PY'
import json, sys
def lum(h):
    c = [int(h[i:i + 2], 16) / 255 for i in (1, 3, 5)]
    c = [v / 12.92 if v <= 0.03928 else ((v + 0.055) / 1.055) ** 2.4 for v in c]
    return 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2]
def ratio(a, b):
    hi, lo = sorted((lum(a), lum(b)), reverse=True)
    return (hi + 0.05) / (lo + 0.05)
bad = []
for mode, t in json.load(open(sys.argv[1])).items():
    for fg in ("primary", "outline"):
        for bg in ("surface", "background", "surfaceContainer"):
            r = ratio(t[fg], t[bg])
            if r < 3: bad.append(f"{mode} {fg} {t[fg]} on {bg} {t[bg]}: {r:.2f}")
    r = ratio(t["primaryText"], t["primary"])          # text on red buttons: 4.5:1
    if r < 4.5: bad.append(f"{mode} primaryText on primary: {r:.2f}")
print("\n".join(bad)); sys.exit(1 if bad else 0)
PY
}

@test "Qt apps (the screen-share picker among them) use DMS's colours, so they are dark in dark mode" {
  setup_home
  c="$home/.config/qt6ct/qt6ct.conf"
  grep -qx 'custom_palette=true' "$c"
  grep -qx "color_scheme_path=$home/.config/qt6ct/colors/matugen.conf" "$c"
  ! grep -q '@HOME@' "$c" || false
}

@test "Qt 5 apps use DMS's colours too: Qt 6's theme is not theirs, and they were light in dark mode" {
  # 28 Dec: with QT_QPA_PLATFORMTHEME=qt6ct and no theme of that name for Qt 5, Qt 5 takes its own colours, which are light
  dpkg-deb -f "$DEBS"/roninos-session_*_all.deb Depends | tr ',' '\n' | tr -d ' ' > "$BATS_TEST_TMPDIR/needs"
  grep -qx qt5ct "$BATS_TEST_TMPDIR/needs"
  # without it they go through Xwayland, which Hyprland stretches on a scaled screen: letters came out broken at 1.25, 1.5 and 2
  grep -qx qtwayland5 "$BATS_TEST_TMPDIR/needs"
  grep -qx qttranslations5-l10n "$BATS_TEST_TMPDIR/needs"   # Open, Cancel... in the person's language
  setup_home
  c="$home/.config/qt5ct/qt5ct.conf"
  grep -qx "color_scheme_path=$home/.config/qt5ct/colors/matugen.conf" "$c"
  grep -qx 'style=Fusion' "$c"   # Darkly is built for Qt 6 only
  python3 -c 'import PyQt5.QtWidgets' 2>/dev/null && [ -e /usr/bin/qt5ct ] \
    || { apt-get update -qq && apt-get install -y -qq --no-install-recommends python3-pyqt5 qt5ct >/dev/null; }
  theme=$(sed -n 's/^hl.env("QT_QPA_PLATFORMTHEME", "\(.*\)")$/\1/p' "$home/.config/hypr/roninos/env.lua"); [ -n "$theme" ]
  # Qt goes to Wayland by itself. Told to, SMPlayer cannot choose X11, the only place it can show a video in its window
  ! grep -q '"QT_QPA_PLATFORM"' "$home/.config/hypr/roninos/env.lua" || false
  mkdir -p "$home/.config/qt5ct/colors" "$home/run"; chmod 700 "$home/run"
  app() {   # the colours DMS writes, 21 each: the text's, and a window's in the 11th place
    l=$(python3 -c 'import sys; f, b = sys.argv[1:]; print(", ".join([f] + [b] * 5 + [f] * 3 + [b] * 3 + [f] * 2 + [b] * 5 + [f] * 2))' "$1" "$2")
    printf '[ColorScheme]\nactive_colors=%s\ndisabled_colors=%s\ninactive_colors=%s\n' "$l" "$l" "$l" > "$home/.config/qt5ct/colors/matugen.conf"
    env -u XDG_CONFIG_HOME HOME="$home" XDG_RUNTIME_DIR="$home/run" XDG_CURRENT_DESKTOP=Hyprland QT_QPA_PLATFORM=offscreen QT_QPA_PLATFORMTHEME="$theme" python3 - <<'PY'
from PyQt5.QtWidgets import QApplication, QWidget
from PyQt5.QtGui import QPalette
a = QApplication(["app"]); w = QWidget(); w.show(); a.processEvents(); p = w.palette()
print(p.color(QPalette.WindowText).name(), p.color(QPalette.Window).name(), a.style().objectName(), a.font().family(), a.font().pointSize())
PY
  }
  run app '#ececee' '#070708'; echo "$output"
  [ "${lines[-1]}" = '#ececee #070708 qt5ct-style Sans Serif 9' ]   # with no font given it takes its own, a third bigger
  run app '#18181a' '#e8e8ea'; echo "$output"
  [ "${lines[-1]}" = '#18181a #e8e8ea qt5ct-style Sans Serif 9' ]
}

@test "qt5ct is RoninOS's only: it does not stay on in another desktop's X11 session" {
  # Debian's 99qt5ct, as its package has it, among RoninOS's two
  d="$BATS_TEST_TMPDIR/d"; mkdir "$d"; cp "$x"/etc/X11/Xsession.d/*roninos-qt5ct "$d/"
  cat > "$d/99qt5ct" <<'SH'
if [ -z "$QT_QPA_PLATFORMTHEME" ] && [ "$XDG_CURRENT_DESKTOP" != "KDE" ]
then
        export QT_QPA_PLATFORMTHEME=qt5ct
fi
SH
  [ "$(run-parts --list "$d" | xargs -n1 basename | tr '\n' ' ')" = "99a-roninos-qt5ct 99qt5ct 99roninos-qt5ct " ]
  sed -i "s|/usr/bin/roninos-session|$d/session|" "$d/99roninos-qt5ct"
  after() { env -u QT_QPA_PLATFORMTHEME "$@" sh -ec 'for f in $(run-parts --list "$0"); do . "$f"; done; echo "${QT_QPA_PLATFORMTHEME-none} ${roninos_qt_theme-none}"' "$d"; }
  [ "$(after XDG_CURRENT_DESKTOP=GNOME)" = "qt5ct none" ]   # roninos-session removed, its /etc still there
  touch "$d/session"; chmod 755 "$d/session"
  [ "$(after XDG_CURRENT_DESKTOP=GNOME)" = "none none" ]
  [ "$(after XDG_CURRENT_DESKTOP=KDE)" = "none none" ]
  [ "$(after XDG_CURRENT_DESKTOP=GNOME QT_QPA_PLATFORMTHEME=qt5ct)" = "qt5ct none" ]   # the person's
  [ "$(after XDG_CURRENT_DESKTOP=GNOME QT_QPA_PLATFORMTHEME=gtk3)" = "gtk3 none" ]
}

@test "the desktop types in the keyboard chosen when installing (/etc/default/keyboard)" {
  bin=$(mktemp -d)
  printf '#!/bin/sh\necho "layout=$XKB_DEFAULT_LAYOUT variant=$XKB_DEFAULT_VARIANT"\n' > "$bin/start-hyprland"
  printf '#!/bin/sh\nexec "$@"\n' > "$bin/systemd-cat-shim"; printf '#!/bin/sh\nshift 2; exec "$@"\n' > "$bin/systemd-cat"
  printf '#!/bin/sh\nexit 0\n' > "$bin/roninos-session-setup"
  chmod +x "$bin"/*
  kb=$(mktemp); printf 'XKBMODEL="pc105"\nXKBLAYOUT="es"\nXKBVARIANT="deadtilde"\n' > "$kb"
  sed "s|/usr/bin/roninos-session-setup|$bin/roninos-session-setup|" "$x/usr/bin/roninos-session" > "$bin/session"
  run env PATH="$bin:$PATH" RONINOS_KEYBOARD_FILE="$kb" sh "$bin/session"
  [ "$output" = "layout=es variant=deadtilde" ]
  # a layout set some other way wins
  run env PATH="$bin:$PATH" RONINOS_KEYBOARD_FILE="$kb" XKB_DEFAULT_LAYOUT=fr sh "$bin/session"
  [ "$output" = "layout=fr variant=deadtilde" ] || [ "$output" = "layout=fr variant=" ]
}

@test "Hyprland takes the keyboard the session found: an empty kb_layout gave US (2026-12-12, VM round)" {
  setup_home
  out=$(XKB_DEFAULT_LAYOUT=es XKB_DEFAULT_VARIANT=deadtilde hyprdump)
  grep -qx 'kb_layout=es' <<<"$out"
  grep -qx 'kb_variant=deadtilde' <<<"$out"
  unset XKB_DEFAULT_LAYOUT XKB_DEFAULT_VARIANT
  out=$(hyprdump)
  grep -qx 'kb_layout=us' <<<"$out"
}

@test "the desktop runs in the language chosen when installing: greetd's PAM does not read /etc/default/locale" {
  bin=$(mktemp -d)
  printf '#!/bin/sh\necho "lang=$LANG"\n' > "$bin/start-hyprland"
  printf '#!/bin/sh\nshift 2; exec "$@"\n' > "$bin/systemd-cat"
  printf '#!/bin/sh\nexit 0\n' > "$bin/roninos-session-setup"
  chmod +x "$bin"/*
  loc=$(mktemp); printf '# set by the installer\nLANG=es_ES.UTF-8\n' > "$loc"
  sed "s|/usr/bin/roninos-session-setup|$bin/roninos-session-setup|" "$x/usr/bin/roninos-session" > "$bin/session"
  run env -u LANG PATH="$bin:$PATH" RONINOS_LOCALE_FILE="$loc" RONINOS_KEYBOARD_FILE=/nonexistent sh "$bin/session"
  [ "$output" = "lang=es_ES.UTF-8" ]
  # a language set some other way wins
  run env LANG=fr_FR.UTF-8 PATH="$bin:$PATH" RONINOS_LOCALE_FILE="$loc" RONINOS_KEYBOARD_FILE=/nonexistent sh "$bin/session"
  [ "$output" = "lang=fr_FR.UTF-8" ]
}

@test "GNOME's IBus runs in RoninOS only for who types with it: those languages, an engine or a choice (26 Dec)" {
  bin=$(mktemp -d); mkdir "$bin/h"
  printf '#!/bin/sh\necho "gtk=$GTK_IM_MODULE qt=$QT_IM_MODULE x=$XMODIFIERS phase=$IM_CONFIG_PHASE"\n' > "$bin/start-hyprland"
  printf '#!/bin/sh\nshift 2; exec "$@"\n' > "$bin/systemd-cat"
  printf '#!/bin/sh\nexit 0\n' > "$bin/roninos-session-setup"
  printf '#!/bin/sh\necho "$*" >> "%s/calls"\n' "$bin" > "$bin/systemctl"
  chmod +x "$bin"/*
  # what im-config's /etc/profile.d file leaves: greetd read it already, GDM did not
  printf 'export GTK_IM_MODULE=ibus QT_IM_MODULE=ibus XMODIFIERS=@im=ibus IM_CONFIG_PHASE=1\n' > "$bin/im.sh"
  sed "s|/usr/bin/roninos-session-setup|$bin/roninos-session-setup|" "$x/usr/bin/roninos-session" > "$bin/session"
  enter() { env -u LC_ALL -u LC_CTYPE HOME="$bin/h" XDG_RUNTIME_DIR="$bin" PATH="$bin:/usr/bin:/bin" RONINOS_IM_CONFIG="$bin/im.sh" RONINOS_IBUS_ENGINES="$bin/engines" \
    RONINOS_LOCALE_FILE=/nonexistent RONINOS_KEYBOARD_FILE=/nonexistent "$@" sh "$bin/session"; }
  mkdir "$bin/engines"; touch "$bin/engines"/{dconf,gtkextension,gtkpanel,memconf,simple}.xml   # ibus-data's own
  greetd="GTK_IM_MODULE=ibus QT_IM_MODULE=ibus XMODIFIERS=@im=ibus IM_CONFIG_PHASE=1"
  on="gtk=ibus qt=ibus x=@im=ibus phase=1"; off="gtk= qt= x= phase="
  # shellcheck disable=SC2086 # one argument per variable
  [ "$(enter LANG=es_ES.UTF-8 $greetd)" = "$off" ]
  grep -q '^--user unset-environment .*IM_CONFIG_PHASE.*GTK_IM_MODULE' "$bin/calls"
  [ "$(enter LANG=es_ES.UTF-8)" = "$off" ]
  for l in ja_JP zh_CN zh_TW ko_KR vi_VN; do
    # shellcheck disable=SC2086
    [ "$(enter LANG=$l.UTF-8 $greetd)" = "$on" ]
    [ "$(enter LANG=$l.UTF-8)" = "$on" ]
  done
  [ "$(enter LANG=es_ES.UTF-8 LC_CTYPE=ja_JP.UTF-8)" = "$on" ]
  # an engine installed is a choice too, with the system in any language
  touch "$bin/engines/anthy.xml"
  # shellcheck disable=SC2086
  [ "$(enter LANG=es_ES.UTF-8 $greetd)" = "$on" ]
  [ "$(enter LANG=es_ES.UTF-8)" = "$on" ]
  rm "$bin/engines/anthy.xml"
  # Fcitx is there because somebody installed it
  printf 'export GTK_IM_MODULE=fcitx QT_IM_MODULE=fcitx XMODIFIERS=@im=fcitx IM_CONFIG_PHASE=1\n' > "$bin/im.sh"
  fcitx="gtk=fcitx qt=fcitx x=@im=fcitx phase=1"
  [ "$(enter LANG=es_ES.UTF-8 GTK_IM_MODULE=fcitx QT_IM_MODULE=fcitx XMODIFIERS=@im=fcitx IM_CONFIG_PHASE=1)" = "$fcitx" ]
  [ "$(enter LANG=es_ES.UTF-8)" = "$fcitx" ]
  # variables the user set, not im-config, are the user's (im-config leaves them too)
  echo '[ -n "$GTK_IM_MODULE" ] || export GTK_IM_MODULE=ibus' > "$bin/im.sh"
  [ "$(enter LANG=es_ES.UTF-8 GTK_IM_MODULE=ibus XMODIFIERS=@im=ibus)" = "gtk=ibus qt= x=@im=ibus phase=" ]
  # a broken im-config never stops the login
  echo '. /nonexistent/xinputrc.common' > "$bin/im.sh"
  [ "$(enter LANG=ja_JP.UTF-8 | tail -n 1)" = "$off" ]
  printf 'export GTK_IM_MODULE=ibus QT_IM_MODULE=ibus XMODIFIERS=@im=ibus IM_CONFIG_PHASE=1\n' > "$bin/im.sh"
  touch "$bin/h/.xinputrc"
  # shellcheck disable=SC2086
  [ "$(enter LANG=es_ES.UTF-8 $greetd)" = "$on" ]
  [ "$(enter LANG=es_ES.UTF-8)" = "$on" ]
}

@test "Electron apps find the keyring in RoninOS, which still says it is Hyprland (27 Dec)" {
  bin=$(mktemp -d); mkdir "$bin/h"
  printf '#!/bin/sh\necho "gnome=$GNOME_DESKTOP_SESSION_ID desktop=$XDG_CURRENT_DESKTOP session=$DESKTOP_SESSION"\n' > "$bin/start-hyprland"
  printf '#!/bin/sh\nshift 2; exec "$@"\n' > "$bin/systemd-cat"
  printf '#!/bin/sh\nexit 0\n' | tee "$bin/roninos-session-setup" > "$bin/systemctl"
  chmod +x "$bin"/*
  sed "s|/usr/bin/roninos-session-setup|$bin/roninos-session-setup|" "$x/usr/bin/roninos-session" > "$bin/session"
  enter() { env -u GNOME_DESKTOP_SESSION_ID HOME="$bin/h" XDG_RUNTIME_DIR="$bin" PATH="$bin:/usr/bin:/bin" RONINOS_IM_CONFIG=/nonexistent \
    XDG_CURRENT_DESKTOP=Hyprland DESKTOP_SESSION=roninos "$@" sh "$bin/session"; }
  [ "$(enter)" = "gnome=this-is-deprecated desktop=Hyprland session=roninos" ]
  # one that somebody set stays
  [ "$(enter GNOME_DESKTOP_SESSION_ID=mine)" = "gnome=mine desktop=Hyprland session=roninos" ]
}

@test "Japanese (Fcitx 5) sleeps but for who writes in it; then apps are told of it as on Omarchy, not as im-config does (29 Dec)" {
  bin=$(mktemp -d); mkdir -p "$bin/h/.config/roninos" "$bin/im"; touch "$bin/im/mozc.conf"
  printf '#!/bin/sh\necho "gtk=$GTK_IM_MODULE qt=$QT_IM_MODULE sdl=$SDL_IM_MODULE clutter=$CLUTTER_IM_MODULE x=$XMODIFIERS phase=$IM_CONFIG_PHASE"\n' > "$bin/start-hyprland"
  printf '#!/bin/sh\nshift 2; exec "$@"\n' > "$bin/systemd-cat"
  printf '#!/bin/sh\nexit 0\n' > "$bin/roninos-session-setup"
  printf '#!/bin/sh\necho "$*" >> "%s/calls"\n' "$bin" > "$bin/systemctl"
  chmod +x "$bin"/{start-hyprland,systemd-cat,roninos-session-setup,systemctl}
  sed "s|/usr/bin/roninos-session-setup|$bin/roninos-session-setup|" "$x/usr/bin/roninos-session" > "$bin/session"
  enter() { env -u LC_ALL -u LC_CTYPE -u XDG_CONFIG_HOME LANG=es_ES.UTF-8 HOME="$bin/h" XDG_RUNTIME_DIR="$bin" PATH="$bin:/usr/bin:/bin" RONINOS_IM_CONFIG="$bin/im.sh" \
    RONINOS_IBUS_ENGINES="$bin/engines" RONINOS_FCITX=/bin/sh RONINOS_FCITX5_DATA="$bin/im" RONINOS_LOCALE_FILE=/nonexistent RONINOS_KEYBOARD_FILE=/nonexistent "$@" sh "$bin/session"; }
  on="gtk= qt=fcitx sdl=fcitx clutter= x=@im=fcitx phase="; off="gtk= qt= sdl= clutter= x= phase="
  # as every RoninOS has it: nothing for who does not write in Japanese
  [ "$(enter)" = "$off" ]
  [ "$(enter LANG=en_US.UTF-8)" = "$off" ]
  for l in ja_JP zh_CN zh_TW ko_KR vi_VN; do [ "$(enter LANG=$l.UTF-8)" = "$on" ]; done
  [ "$(enter LC_CTYPE=ja_JP.UTF-8)" = "$on" ]
  # turned on in the app menu, and off with the system in Japanese
  touch "$bin/h/.config/roninos/japanese.on"; [ "$(enter)" = "$on" ]; rm "$bin/h/.config/roninos/japanese.on"
  touch "$bin/h/.config/roninos/japanese.off"; [ "$(enter LANG=ja_JP.UTF-8)" = "$off" ]; rm "$bin/h/.config/roninos/japanese.off"
  # something else to write with, installed
  touch "$bin/im/hangul.conf"; [ "$(enter)" = "$on" ]; rm "$bin/im/hangul.conf"
  # not installed: an X11 app told of an input method that isn't there loses its accents
  [ "$(enter LANG=ja_JP.UTF-8 RONINOS_FCITX=/none)" = "$off" ]
  # im-config, which GNOME brings, picks it for everybody, sends GTK apps round it (a warning at each login) and starts a second one
  printf 'export GTK_IM_MODULE=fcitx QT_IM_MODULE=fcitx SDL_IM_MODULE=fcitx CLUTTER_IM_MODULE=xim XMODIFIERS=@im=fcitx IM_CONFIG_PHASE=1\n' > "$bin/im.sh"
  greetd="GTK_IM_MODULE=fcitx QT_IM_MODULE=fcitx CLUTTER_IM_MODULE=xim XMODIFIERS=@im=fcitx IM_CONFIG_PHASE=1"
  [ "$(enter)" = "$off" ]
  [ "$(enter LANG=ja_JP.UTF-8)" = "$on" ]
  # shellcheck disable=SC2086 # one argument per variable
  { [ "$(enter $greetd)" = "$off" ]; [ "$(enter LANG=ja_JP.UTF-8 $greetd)" = "$on" ]; }
  grep -q '^--user unset-environment IM_CONFIG_PHASE GTK_IM_MODULE ' "$bin/calls"
  touch "$bin/h/.xinputrc"; [ "$(enter)" = "$on" ]; rm "$bin/h/.xinputrc"   # Fcitx chosen in it
  # GNOME's IBus: Fcitx for who writes in Japanese, unless IBus was chosen or somebody installed an engine for it
  printf 'export GTK_IM_MODULE=ibus QT_IM_MODULE=ibus XMODIFIERS=@im=ibus IM_CONFIG_PHASE=1\n' > "$bin/im.sh"
  ibus="gtk=ibus qt=ibus sdl= clutter= x=@im=ibus phase=1"
  [ "$(enter)" = "$off" ]
  [ "$(enter LANG=ja_JP.UTF-8)" = "$on" ]
  mkdir "$bin/engines"; touch "$bin/engines/anthy.xml"; [ "$(enter)" = "$ibus" ]; rm -r "$bin/engines"
  touch "$bin/h/.xinputrc"; [ "$(enter LANG=ja_JP.UTF-8)" = "$ibus" ]
  # none, chosen in im-config
  printf 'export IM_CONFIG_PHASE=1\n' > "$bin/im.sh"
  [ "$(enter LANG=ja_JP.UTF-8)" = "gtk= qt= sdl= clutter= x= phase=1" ]
  # the user's own variables
  rm "$bin/im.sh" "$bin/h/.xinputrc"
  [ "$(enter LANG=ja_JP.UTF-8 XMODIFIERS=@im=fcitx GTK_IM_MODULE=fcitx)" = "gtk=fcitx qt= sdl= clutter= x=@im=fcitx phase=" ]
  [ "$(enter LANG=ja_JP.UTF-8 XMODIFIERS=@im=uim)" = "gtk= qt= sdl= clutter= x=@im=uim phase=" ]
}

@test "the app menu has Japanese Keyboard, which turns it on and off for good, instead of Fcitx's own two entries (29 Dec)" {
  bin=$(mktemp -d); mkdir "$bin/h"
  printf '#!/bin/sh\necho "$*" >> "%s/calls"\ncase "$*" in *is-active*) [ -e "%s/runs" ] ;; *" start "*) touch "%s/runs" ;; *" stop "*) rm "%s/runs" ;; esac\n' "$bin" "$bin" "$bin" "$bin" > "$bin/systemctl"
  printf '#!/bin/sh\necho "$*" >> "%s/said"\n' "$bin" > "$bin/notify-send"; chmod +x "$bin"/{systemctl,notify-send}
  go() { env -u XDG_CONFIG_HOME HOME="$bin/h" PATH="$bin:/usr/bin:/bin" "$x/usr/libexec/roninos/japanese"; }
  go; [ "$(ls "$bin/h/.config/roninos")" = japanese.on ]; [ -e "$bin/runs" ]
  grep -qx -- '--user set-environment XMODIFIERS=@im=fcitx QT_IM_MODULE=fcitx SDL_IM_MODULE=fcitx' "$bin/calls"
  grep -q 'Japanese keyboard on Ctrl+Shift+Space changes the language' "$bin/said"
  go; [ "$(ls "$bin/h/.config/roninos")" = japanese.off ]; [ ! -e "$bin/runs" ]; grep -q 'Japanese keyboard off' "$bin/said"
  m="$x/usr/share/roninos/fcitx5-menu/applications"
  grep -qx 'Name=Japanese Keyboard' "$m/org.fcitx.Fcitx5.desktop"; grep -qx 'Exec=/usr/libexec/roninos/japanese' "$m/org.fcitx.Fcitx5.desktop"
  grep -qx 'NoDisplay=true' "$m/fcitx5-configtool.desktop"
  # looked at before the system's folder, and only with Fcitx there
  printf '#!/bin/sh\necho "$XDG_DATA_DIRS"\n' > "$bin/start-hyprland"; printf '#!/bin/sh\nshift 2; exec "$@"\n' > "$bin/systemd-cat"; printf '#!/bin/sh\n' > "$bin/roninos-session-setup"; chmod +x "$bin"/*
  sed "s|/usr/bin/roninos-session-setup|$bin/roninos-session-setup|" "$x/usr/bin/roninos-session" > "$bin/session"
  dirs() { env -u XDG_DATA_DIRS HOME="$bin/h" PATH="$bin:/usr/bin:/bin" RONINOS_FCITX=$1 sh "$bin/session"; }
  [[ "$(dirs /bin/sh)" == /usr/share/roninos/fcitx5-menu:*:/usr/share:* ]]
  [[ "$(dirs /none)" != *fcitx5-menu* ]]
}

@test "Fcitx 5 starts once, only in RoninOS and when it was chosen; Ctrl+Shift+Space changes the language, and its list follows dark mode (29 Dec)" {
  u="$x/usr/lib/systemd/user/roninos-fcitx5.service"
  [ "$(readlink "$x/usr/lib/systemd/user/hyprland-session.target.wants/roninos-fcitx5.service")" = ../roninos-fcitx5.service ]
  grep -qx 'ConditionPathExists=/usr/bin/fcitx5' "$u"
  grep -qx 'ConditionEnvironment=XMODIFIERS=@im=fcitx' "$u"
  grep -qx 'ExecCondition=/usr/libexec/roninos/hyprland-session alive' "$u"
  grep -qx 'ExecStart=/usr/bin/fcitx5 -r' "$u"
  grep -qx 'ExecStartPre=-/usr/libexec/roninos/fcitx5-languages' "$u"
  c="$x/etc/xdg/fcitx5/config"
  [ "$(sed -n '/^\[Hotkey\/TriggerKeys\]$/,$p' "$c" | grep -v '^\[')" = $'0=Control+Shift+space\n1=Zenkaku_Hankaku\n2=Hangul' ]
  # Super+Space is the launcher's, and the left Shift alone changed the language in the middle of a word
  for k in AltTriggerKeys EnumerateGroupForwardKeys EnumerateGroupBackwardKeys TogglePreedit; do grep -qx "$k=" "$c"; done
  grep -qx 'UseDarkTheme=True' "$x/etc/xdg/fcitx5/conf/classicui.conf"
  # as Omarchy: it put the installation's keyboard back in X11 apps each time it started, over the one chosen in Settings
  grep -qx 'Allow Overriding System XKB Settings=False' "$x/etc/xdg/fcitx5/conf/xcb.conf"
  # the password of a locked screen never goes through it: with Japanese on, the screen did not open (Hyprland)
  grep -qx '+    if (g_pSessionLockManager->isSessionLocked())' packages/hyprland/patches/lock-no-input-method.patch
  # nor does it keep the keyboard of an app that closed: in an X11 app each key arrived twice, and the text was lost (Hyprland)
  grep -qx '+        m_inputMethod->done();' packages/hyprland/patches/input-method-done.patch
}

@test "Fcitx 5's languages: the keyboard chosen when installing, and each thing installed to write with, once (29 Dec)" {
  im="$home/im"; mkdir "$im"; p="$home/.config/fcitx5/profile"
  go() { env -u XDG_CONFIG_HOME -u XDG_STATE_HOME HOME="$home" RONINOS_FCITX5_DATA="$im" XKB_DEFAULT_LAYOUT=es "$@" "$x/usr/libexec/roninos/fcitx5-languages"; }
  names() { sed -n '/^\[Groups\/0\/Items/,/^$/s/^Name=//p' "$p" | paste -sd' '; }
  key() { sed -n 's/^DefaultIM=//p' "$p"; }
  go; [ "$(names)" = keyboard-es ]; grep -qx 'Default Layout=es' "$p"
  # Mozc installed later
  touch "$im"/{mozc,anthy}.conf; go; [ "$(names)" = "keyboard-es mozc" ]; [ "$(key)" = mozc ]
  before=$(cat "$p"); go; [ "$(cat "$p")" = "$before" ]
  touch "$im/hangul.conf"; go; [ "$(names)" = "keyboard-es mozc hangul" ]; [ "$(key)" = mozc ]
  # taken off in Settings, it stays off
  printf '[Groups/0]\nName=Default\nDefault Layout=es\nDefaultIM=mozc\n\n[Groups/0/Items/0]\nName=keyboard-es\nLayout=\n\n[Groups/0/Items/1]\nName=mozc\nLayout=\n\n[GroupOrder]\n0=Default\n' > "$p"
  before=$(cat "$p"); go; [ "$(cat "$p")" = "$before" ]
  # a list made before this, with two groups, stays as it is; one that Fcitx made by itself, an English keyboard alone, does not
  rm -r "$home/.local"
  printf '[Groups/0]\n# Group Name\nName=Mine\nDefault Layout=us\nDefaultIM=anthy\n\n[Groups/0/Items/0]\n# Name\nName=keyboard-us\nLayout=\n\n[Groups/0/Items/1]\n# Name\nName=anthy\nLayout=\n\n[Groups/1]\nName=Other\nDefault Layout=es\nDefaultIM=\n\n[Groups/1/Items/0]\nName=keyboard-es\nLayout=\n\n[GroupOrder]\n0=Mine\n1=Other\n' > "$p"
  before=$(cat "$p"); go; [ "$(cat "$p")" = "$before" ]; go; [ "$(cat "$p")" = "$before" ]
  rm -r "$home/.local"
  printf '[Groups/0]\n# Group Name\nName=Default\n# Layout\nDefault Layout=us\n# Default Input Method\nDefaultIM=keyboard-us\n\n[Groups/0/Items/0]\n# Name\nName=keyboard-us\n# Layout\nLayout=\n\n[GroupOrder]\n0=Default\n' > "$p"
  go; [ "$(names)" = "keyboard-us mozc hangul" ]; [ "$(key)" = mozc ]
  # French; and a variant, whose name Fcitx puts together (each one is in xkb's own list)
  fresh() { rm -rf "$home/.local" "$home/.config"; go "$@"; }
  fresh XKB_DEFAULT_LAYOUT=fr; [ "$(names)" = "keyboard-fr mozc hangul" ]; grep -qx 'Default Layout=fr' "$p"
  fresh XKB_DEFAULT_LAYOUT=us XKB_DEFAULT_VARIANT=intl; [ "$(names)" = "keyboard-us-intl mozc hangul" ]; grep -qx 'Default Layout=us-intl' "$p"
  fresh XKB_DEFAULT_LAYOUT=jp; [ "$(names)" = "keyboard-jp mozc hangul" ]
  # two keyboards at once (Alt+Shift, which Hyprland does): the first one is Fcitx's
  fresh XKB_DEFAULT_LAYOUT=us,es; [ "$(names)" = "keyboard-us mozc hangul" ]; grep -qx 'Default Layout=us' "$p"
  fresh XKB_DEFAULT_LAYOUT=us,ru XKB_DEFAULT_VARIANT=,phonetic; [ "$(names)" = "keyboard-us mozc hangul" ]
  fresh XKB_DEFAULT_LAYOUT=es XKB_DEFAULT_VARIANT=cat; [ "$(names)" = "keyboard-es-cat mozc hangul" ]
}

@test "KDE's video bridge does not start by itself in RoninOS: it was a white square (26 Dec)" {
  grep -qx 'ConditionEnvironment=!XDG_CURRENT_DESKTOP=Hyprland' "$x/usr/lib/systemd/user/app-org.kde.xwaylandvideobridge@autostart.service.d/05-roninos-session.conf"
}

@test "an idle PC locks after 10 minutes, turns the screen off, and locks before it sleeps" {
  # DMS's own defaults are all 0: never lock, never turn the screen off (audit 2026-12-12)
  setup_home
  s="$home/.config/dms/settings.json"
  [ "$(jq .acLockTimeout "$s")" = 600 ]
  [ "$(jq .batteryLockTimeout "$s")" = 600 ]        # RoninHub's "Lock after" sets both alike
  [ "$(jq .acMonitorTimeout "$s")" = 600 ]
  [ "$(jq .batteryMonitorTimeout "$s")" = 300 ]
  [ "$(jq .acPostLockMonitorTimeout "$s")" = 60 ]
  [ "$(jq .batteryPostLockMonitorTimeout "$s")" = 60 ]
  [ "$(jq .lockBeforeSuspend "$s")" = true ]
  [ "$(jq .acSuspendTimeout "$s")" = 0 ]             # a desktop never sleeps on its own: downloads, games
  [ "$(jq .batterySuspendTimeout "$s")" = 1800 ]
}

@test "the USB stick's live session never locks: its password is told to nobody" {
  # audit 2026-12-13: the live account (ronin) took the 10-minute lock too
  echo 'BOOT_IMAGE=/live/vmlinuz boot=live components quiet' > "$BATS_TEST_TMPDIR/cmdline"
  HOME="$home" RONINOS_CMDLINE="$BATS_TEST_TMPDIR/cmdline" RONINOS_SESSION_DIR="$x/usr/share/roninos/session" "$x/usr/bin/roninos-session-setup"
  s="$home/.config/dms/settings.json"
  [ "$(jq .acLockTimeout "$s")" = 0 ]
  [ "$(jq .batteryLockTimeout "$s")" = 0 ]
  [ "$(jq .lockBeforeSuspend "$s")" = false ]
  [ "$(jq .acMonitorTimeout "$s")" = 600 ]          # the screen still turns off
  # an installed system (no boot=live) keeps the lock
  rm -rf "$home"; home=$(mktemp -d)
  echo 'BOOT_IMAGE=/vmlinuz root=UUID=x rootflags=subvol=@ quiet' > "$BATS_TEST_TMPDIR/cmdline"
  HOME="$home" RONINOS_CMDLINE="$BATS_TEST_TMPDIR/cmdline" RONINOS_SESSION_DIR="$x/usr/share/roninos/session" "$x/usr/bin/roninos-session-setup"
  [ "$(jq .acLockTimeout "$home/.config/dms/settings.json")" = 600 ]
}

@test "the screen stays black until the login screen draws: no grey, no phrase of Hyprland's (captures of 23 Dec)" {
  g="$x/usr/share/roninos/greeter/hyprland.lua"
  [ -f "$g" ]
  command -v lua5.4 >/dev/null || { apt-get update -qq && apt-get install -y -qq lua5.4 >/dev/null; }
  stub='hl = {env = function() end, config = function(c) print(c.misc.disable_splash_rendering, c.misc.background_color) end}'
  run lua5.4 -e "$stub" "$g"
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf 'true\trgb(000000)')" ]
}

@test "the login screen types on the keyboard chosen when installing (Hyprland ignores XKB_DEFAULT_*: VM 17 Dec)" {
  # dms-greeter runs this file (-C) before its own start-up; it reads /etc/default/keyboard
  g="$x/usr/share/roninos/greeter/hyprland.lua"
  [ -f "$g" ]
  command -v lua5.4 >/dev/null || { apt-get update -qq && apt-get install -y -qq lua5.4 >/dev/null; }
  stub='hl = {env = function(k, v) print("env " .. k .. "=" .. v) end,
              config = function(c) print("kb " .. c.input.kb_layout .. "/" .. c.input.kb_variant
                                         .. " logo " .. tostring(c.misc.disable_hyprland_logo)) end}'
  printf 'XKBMODEL="pc105"\nXKBLAYOUT="es"\nXKBVARIANT="nodeadkeys"\nXKBOPTIONS=""\n' > "$home/kb"
  run env RONINOS_LOCALE_FILE=/nonexistent RONINOS_KEYBOARD_FILE="$home/kb" lua5.4 -e "$stub" "$g"
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf 'env DMS_RUN_GREETER=1\nkb es/nodeadkeys logo true')" ]
  # unquoted values, as setupcon writes them too
  printf 'XKBLAYOUT=de\nXKBVARIANT=\n' > "$home/kb"
  run env RONINOS_LOCALE_FILE=/nonexistent RONINOS_KEYBOARD_FILE="$home/kb" lua5.4 -e "$stub" "$g"
  [ "${lines[1]}" = "kb de/ logo true" ]
  # no keyboard file: US, as before
  run env RONINOS_LOCALE_FILE=/nonexistent RONINOS_KEYBOARD_FILE="$home/none" lua5.4 -e "$stub" "$g"
  [ "${lines[1]}" = "kb us/ logo true" ]
}

@test "the login screen speaks the language chosen when installing (greetd gives it no LANG: VM 18 Dec)" {
  # it said "Password..." on a Spanish install while the lock screen said "Contrasena..."
  g="$x/usr/share/roninos/greeter/hyprland.lua"
  command -v lua5.4 >/dev/null || { apt-get update -qq && apt-get install -y -qq lua5.4 >/dev/null; }
  stub='hl = {env = function(k, v) print("env " .. k .. "=" .. v) end, config = function(c) end}'
  printf '# set by the installer\nLANG=es_ES.UTF-8\n' > "$home/loc"
  run env RONINOS_LOCALE_FILE="$home/loc" RONINOS_KEYBOARD_FILE=/nonexistent lua5.4 -e "$stub" "$g"
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf 'env LANG=es_ES.UTF-8\nenv DMS_RUN_GREETER=1')" ]
  # quoted, as update-locale writes it
  printf 'LANG="de_DE.UTF-8"\n' > "$home/loc"
  run env RONINOS_LOCALE_FILE="$home/loc" RONINOS_KEYBOARD_FILE=/nonexistent lua5.4 -e "$stub" "$g"
  [ "${lines[0]}" = "env LANG=de_DE.UTF-8" ]
  # no locale file, or no LANG in it: nothing set (English)
  printf 'LC_TIME=es_ES.UTF-8\n' > "$home/loc"
  for f in "$home/loc" "$home/none"; do
    run env RONINOS_LOCALE_FILE="$f" RONINOS_KEYBOARD_FILE=/nonexistent lua5.4 -e "$stub" "$g"
    [ "$output" = "env DMS_RUN_GREETER=1" ]
  done
}

@test "a non-Latin keyboard keeps English (US) beside it on the desktop and the login screen, Alt+Shift to switch (audit 18 Dec)" {
  # /etc/default/keyboard as the installer writes it for Russian
  kbf=$(mktemp); printf 'XKBMODEL="pc105"\nXKBLAYOUT="us,ru"\nXKBVARIANT=","\nXKBOPTIONS="grp:alt_shift_toggle"\n' > "$kbf"
  bin=$(mktemp -d)
  printf '#!/bin/sh\necho "layout=$XKB_DEFAULT_LAYOUT variant=$XKB_DEFAULT_VARIANT options=$XKB_DEFAULT_OPTIONS"\n' > "$bin/start-hyprland"
  printf '#!/bin/sh\nshift 2; exec "$@"\n' > "$bin/systemd-cat"
  printf '#!/bin/sh\nexit 0\n' > "$bin/roninos-session-setup"
  chmod +x "$bin"/*
  sed "s|/usr/bin/roninos-session-setup|$bin/roninos-session-setup|" "$x/usr/bin/roninos-session" > "$bin/session"
  run env -u XKB_DEFAULT_LAYOUT -u XKB_DEFAULT_VARIANT -u XKB_DEFAULT_OPTIONS PATH="$bin:$PATH" RONINOS_KEYBOARD_FILE="$kbf" sh "$bin/session"
  [ "$output" = "layout=us,ru variant=, options=grp:alt_shift_toggle" ]
  # Hyprland takes the options too
  setup_home
  out=$(XKB_DEFAULT_LAYOUT=us,ru XKB_DEFAULT_VARIANT=, XKB_DEFAULT_OPTIONS=grp:alt_shift_toggle hyprdump)
  grep -qx 'kb_layout=us,ru' <<<"$out"
  grep -qx 'kb_options=grp:alt_shift_toggle' <<<"$out"
  out=$(unset XKB_DEFAULT_OPTIONS; XKB_DEFAULT_LAYOUT=es hyprdump)
  grep -qx 'kb_options=' <<<"$out"
  # the login screen
  g="$x/usr/share/roninos/greeter/hyprland.lua"
  command -v lua5.4 >/dev/null || { apt-get update -qq && apt-get install -y -qq lua5.4 >/dev/null; }
  stub='hl = {env = function(k, v) end,
              config = function(c) print("kb " .. c.input.kb_layout .. "/" .. c.input.kb_variant .. "/" .. c.input.kb_options) end}'
  run env RONINOS_LOCALE_FILE=/nonexistent RONINOS_KEYBOARD_FILE="$kbf" lua5.4 -e "$stub" "$g"
  [ "$status" -eq 0 ]
  [ "$output" = "kb us,ru/,/grp:alt_shift_toggle" ]
}

@test "NumLock is on at the login screen as on the desktop: a PIN-like password on the number pad types (audit 18 Dec)" {
  g="$x/usr/share/roninos/greeter/hyprland.lua"
  command -v lua5.4 >/dev/null || { apt-get update -qq && apt-get install -y -qq lua5.4 >/dev/null; }
  stub='hl = {env = function() end, config = function(c) if c.input then print("numlock " .. tostring(c.input.numlock_by_default)) end end}'
  run env RONINOS_LOCALE_FILE=/nonexistent RONINOS_KEYBOARD_FILE=/nonexistent lua5.4 -e "$stub" "$g"
  [ "$status" -eq 0 ]
  [ "$output" = "numlock true" ]
}

@test "with no graphics driver (safe graphics, or none for the card) the login is a text one that says how to fix it, not a black screen (audit 18 Dec)" {
  s="$x/usr/lib/roninos/greeter-start"
  [ -x "$s" ]
  bin=$(mktemp -d); dri=$(mktemp -d)
  printf '#!/bin/sh\necho "dms-greeter $*"\n' > "$bin/dms-greeter"
  printf '#!/bin/sh\necho "agreety $*"\n' > "$bin/agreety"
  printf '#!/bin/sh\nexit 0\n' > "$bin/udevadm"; printf '#!/bin/sh\nexit 0\n' > "$bin/sleep"
  chmod +x "$bin"/*
  run env PATH="$bin:$PATH" RONINOS_DRI="$dri" RONINOS_AGREETY="$bin/agreety" RONINOS_DMS_GREETER="$bin/dms-greeter" "$s"
  [ "$output" = "agreety --cmd /usr/lib/roninos/text-session" ]
  touch "$dri/card0"
  run env PATH="$bin:$PATH" RONINOS_DRI="$dri" RONINOS_AGREETY="$bin/agreety" RONINOS_DMS_GREETER="$bin/dms-greeter" "$s"
  [ "$output" = "dms-greeter --command hyprland -C /usr/share/roninos/greeter/hyprland.lua --cache-dir /var/cache/dms-greeter" ]
  # the text session says what happened and how to get the driver, then gives a shell
  t="$x/usr/lib/roninos/text-session"
  run env SHELL=/bin/true sh "$t" </dev/null
  [[ $output == *"The desktop could not start"* ]]
  # as RoninHub installs it: the drivers are tried without what they only recommend
  grep -qxE ' *sudo apt install --no-install-recommends roninos-nvidia' <<<"$output"
  grep -qxE ' *sudo apt install --no-install-recommends roninos-nvidia-legacy' <<<"$output"
  [ "$(grep -c 'apt install' <<<"$output")" = 2 ]
  [[ $output == *"nmtui"* ]]
}

@test "the login box goes to the main screen: the others start a moment later, so it is the first screen the greeter sees (audit 20 Dec)" {
  # dms-greeter draws the password box on the first screen Qt lists, the first output Hyprland
  # announced: it never read the screen chosen in Settings. The other screens are turned off until
  # Hyprland has started and then on again, so the main one comes first.
  command -v lua5.4 >/dev/null || { apt-get update -qq; DEBIAN_FRONTEND=noninteractive apt-get install -y -qq lua5.4 >/dev/null; }
  g="$x/usr/share/roninos/greeter/hyprland.lua"
  gh=$(mktemp -d)
  # hl.monitor as Hyprland 0.57's: a rule for an output already ruled is merged into it, so a field
  # left out keeps its value (review 20 Dec: the screens turned off never came back)
  cat > "$gh/g.lua" <<'EOL'
local handlers, mons, rules = {}, {}, {}
hl = { monitor = function(r)
         local cur = rules[r.output] or {}
         for k, v in pairs(r) do cur[k] = v end
         rules[r.output] = cur
         print("monitor " .. r.output .. (cur.disabled and " off" or " on"))
       end,
       on = function(ev, fn) handlers[ev] = handlers[ev] or {}; table.insert(handlers[ev], fn) end,
       get_monitors = function() return mons end, env = function() end, config = function() end,
       workspace_rule = function() end, exec_cmd = function() end, dispatch = function() end,
       dsp = { focus = function() return "focus" end } }
local real = dofile
dofile = function(p) return real((p:gsub("^/usr", os.getenv("X") .. "/usr"))) end
dofile(arg[1])
local function fire(ev, a) for _, f in ipairs(handlers[ev] or {}) do f(a) end end
for n in (os.getenv("SCREENS") or "DP-1 HDMI-A-1"):gmatch("%S+") do
  local m = { name = n, width = 1920, height = 1080, refresh_rate = 60 }
  mons[#mons + 1] = m; print("-- added " .. n); fire("monitor.added", m)
end
print("-- start"); fire("hyprland.start")
for _, m in ipairs(mons) do print("final " .. m.name .. ((rules[m.name] or {}).disabled and " off" or " on")) end
EOL
  greet() { (cd "$gh" && HOME="$gh" X="$x" RONINOS_KEYBOARD_FILE=/dev/null RONINOS_LOCALE_FILE=/dev/null lua5.4 g.lua "$g"); }
  mkdir -p "$gh/.config/roninos"
  # the main screen announced second: the first goes off once the main one is there, on again at the start
  echo HDMI-A-1 > "$gh/.config/roninos/primary-screen"
  out=$(greet); echo "$out"
  [ "$(sed -n '/^-- added HDMI-A-1$/,/^-- start$/p' <<<"$out" | grep -c '^monitor DP-1 off$')" -ge 1 ]
  ! grep -q '^monitor HDMI-A-1 off' <<<"$out" || false
  [ "$(grep '^final' <<<"$out" | tr '\n' ' ')" = "final DP-1 on final HDMI-A-1 on " ]
  # announced first: the others go off as they come, and on again
  echo DP-1 > "$gh/.config/roninos/primary-screen"
  out=$(SCREENS="DP-1 HDMI-A-1 DP-2" greet); echo "$out"
  [ "$(sed -n '/^-- added HDMI-A-1$/,/^-- added DP-2$/p' <<<"$out" | grep -c '^monitor HDMI-A-1 off$')" -ge 1 ]
  [ "$(sed -n '/^-- added DP-2$/,/^-- start$/p' <<<"$out" | grep -c '^monitor DP-2 off$')" -ge 1 ]
  [ "$(grep '^final' <<<"$out" | tr '\n' ' ')" = "final DP-1 on final HDMI-A-1 on final DP-2 on " ]
  # the chosen one not plugged in, or none chosen: no screen is ever turned off
  echo HDMI-A-9 > "$gh/.config/roninos/primary-screen"
  out=$(greet); echo "$out"
  ! grep -q ' off$' <<<"$out" || false
  rm "$gh/.config/roninos/primary-screen"
  out=$(greet); echo "$out"
  ! grep -q ' off$' <<<"$out" || false
}

@test "the login screen shows on the main screen chosen in Settings > Displays (owner 18 Dec)" {
  s="$x/usr/lib/roninos/greeter-start"
  bin=$(mktemp -d); dri=$(mktemp -d); cfg=$(mktemp -d); gh=$(mktemp -d); touch "$dri/card0"
  printf '#!/bin/sh\necho started\n' > "$bin/dms-greeter"; chmod +x "$bin/dms-greeter"
  printf '{"currentThemeName":"red","screenPreferences":{"notifications":["all"]}}\n' > "$cfg/settings.json"
  start() { env HOME="$gh" RONINOS_DRI="$dri" RONINOS_DMS_GREETER="$bin/dms-greeter" RONINOS_LOGIN_SCREEN="$home/login-screen" RONINOS_GREETER_CFG="$cfg" "$s"; }
  # chosen: the login box there, Hyprland's focus and desktops there (roninos/monitors.lua)
  printf 'DP-1\n' > "$home/login-screen"
  run start; [ "$output" = started ]
  [ "$(jq -c .screenPreferences "$cfg/settings.json")" = '{"notifications":["all"],"lockScreen":["DP-1"]}' ]
  [ "$(jq -r .currentThemeName "$cfg/settings.json")" = red ]
  [ "$(cat "$gh/.config/roninos/primary-screen")" = DP-1 ]
  # "All screens" again: no choice left behind
  : > "$home/login-screen"
  run start; [ "$output" = started ]
  [ "$(jq -c .screenPreferences "$cfg/settings.json")" = '{"notifications":["all"]}' ]
  [ ! -e "$gh/.config/roninos/primary-screen" ]
  # the account writes that file: only a screen's name is taken from it, and a broken one never stops the login
  printf 'DP-1"; rm -rf /\n' > "$home/login-screen"
  run start; [ "$output" = started ]
  [ "$(jq -c .screenPreferences.lockScreen "$cfg/settings.json")" = '["DP-1rm-rf"]' ]
  printf 'not json' > "$cfg/settings.json"; printf 'HDMI-A-1\n' > "$home/login-screen"
  run start; [ "$output" = started ]
  # the installer gives that file to the account; Main screen writes it
  grep -q 'install -m 644 -o "$user" /dev/null /var/lib/roninos/login-screen' "$BATS_TEST_DIRNAME/../packages/roninos-installer/backend/roninos-install"
  grep -q '/var/lib/roninos/login-screen' "$x/usr/share/quickshell/dms/Modules/Settings/RoninPrimaryScreenRow.qml" 2>/dev/null ||
    grep -q '/var/lib/roninos/login-screen' "$BATS_TEST_DIRNAME/../packages/dms/debian/roninos-PrimaryScreenRow.qml"
}

@test "the installed boot menu's recovery entries are safe graphics ones, which start to a login (audit 18 Dec)" {
  # Debian's recovery mode went to a root shell that refuses (root is locked): a dead end
  c="$BATS_TEST_DIRNAME/../packages/roninos-branding/files/grub/roninos.cfg"
  run sh -c ". '$c'; echo \"\$GRUB_CMDLINE_LINUX_RECOVERY|\$GRUB_RECOVERY_TITLE\""
  [ "$output" = "nomodeset|safe graphics" ]
}

# With RAM full the desktop's memory is kept (roninos-tuning's desktop-memory): what it keeps is only for the
# desktop while the apps are in groups of their own (owner 23 Dec, from Omarchy 4.6.2).
@test "every app goes to a group of its own, and opens even when that can't be done" {
  r="$x/usr/lib/roninos/run-app"; b=$(mktemp -d)
  # the app keeps the arguments, the environment and the process it was given
  cat > "$b/app" <<'S'
#!/bin/sh
printf '%s|' "$PPID_WAS" "$$" "$@"
S
  # a user manager that answers: the process is named in the call, and is moved
  cat > "$b/busctl" <<S
#!/bin/sh
echo "\$*" > "$b/call"
for a in "\$@"; do case \$a in roninos-app-*.scope | app-roninos-*.scope) echo "0::/user.slice/app-graphical.slice/\$a" > "$b/cgroup" ;; esac; done
S
  chmod +x "$b/app" "$b/busctl"; echo 0::/session-1.scope > "$b/cgroup"
  out=$(PATH="$b:$PATH" RONINOS_CGROUP_FILE="$b/cgroup" PPID_WAS=env "$r" "$b/app" 'a b' "c'd")
  pid=$(cut -d'|' -f2 <<<"$out")
  [ "$out" = "env|$pid|a b|c'd|" ]
  grep -q "PIDs au 1 $pid Slice s app-graphical.slice" "$b/call"
  # GNOME stops graphical-session.target as it ends, on another console too: hyprland-session stops these by name
  grep -q ' fail 5 ' "$b/call"
  ! grep -q 'PartOf' "$b/call" || false
  grep -qE " roninos-app-$pid-[0-9]+\.scope " "$b/call"
  # one of the menu's or the dock's carries its name, as the portal reads it, and doesn't pass it on to what it opens
  printf '#!/bin/sh\necho "$$|${RONINOS_APP_ID-none}"\n' > "$b/id"; chmod +x "$b/id"
  out=$(PATH="$b:$PATH" RONINOS_CGROUP_FILE="$b/cgroup" RONINOS_APP_ID=org.some-app.App "$r" "$b/id")
  [ "${out#*|}" = none ]
  grep -qE " app-roninos-org\.some\\\\x2dapp\.App-${out%|*}x[0-9]+\.scope " "$b/call"
  # one that refuses, and none at all
  printf '#!/bin/sh\nexit 1\n' > "$b/busctl"
  [[ "$(PATH="$b:$PATH" "$r" "$b/app" one)" == *'|one|' ]]
  rm "$b/busctl"
  [[ "$(DBUS_SESSION_BUS_ADDRESS=unix:path=/nowhere XDG_RUNTIME_DIR=/nowhere "$r" "$b/app" two)" == *'|two|' ]]
  # one that says yes and never moves it: half a second, not for ever
  printf '#!/bin/sh\nexit 0\n' > "$b/busctl"; chmod +x "$b/busctl"
  [[ "$(PATH="$b:$PATH" RONINOS_CGROUP_FILE=/dev/null timeout 5 "$r" "$b/app" three)" == *'|three|' ]]
  # an app from Flathub takes KDE's theme, the one there is inside: with qt6ct those of Qt 5 were light in dark mode (29 Dec)
  rm "$b/busctl"; printf '#!/bin/sh\necho "$QT_QPA_PLATFORMTHEME$PLASMA_INTEGRATION_USE_PORTAL"\n' | tee "$b/flatpak" > "$b/other"; chmod +x "$b/flatpak" "$b/other"
  theme() { env PATH="$b:$PATH" DBUS_SESSION_BUS_ADDRESS=unix:path=/nowhere XDG_RUNTIME_DIR=/nowhere QT_QPA_PLATFORMTHEME="$@"; }
  [ "$(theme qt6ct "$r" "$b/flatpak" run --branch=stable org.app)" = kde1 ]   # 1: its files, by the portal
  [ "$(theme qt6ct "$r" sh -c "$b/flatpak run org.app 'a b'")" = kde1 ]
  [ "$(theme qt6ct "$r" "$b/other" run)" = qt6ct ]
  [ "$(theme gtk3 "$r" "$b/flatpak" run org.app)" = gtk3 ]   # the person's
}

@test "the menu, the dock and the keys open apps through run-app; the desktop's own commands don't" {
  d="$x/usr/lib/systemd/user/dms.service.d/10-roninos-apps.conf"
  grep -qx 'Slice=session.slice' "$d"
  [ -x "$x$(sed -n 's/^Environment=RONINOS_LAUNCH_PREFIX=//p' "$d")" ]
  # dms writes this one over: set here, it did nothing (29 Dec: apps from Flathub opened light from the menu)
  ! grep -q '^Environment=DMS_DEFAULT_LAUNCH_PREFIX' "$d" || false
  setup_home
  cat > "$home/keys.lua" <<'S'
local there = arg[2] == "there"
local real = io.open
io.open = function(p, ...) if p == "/usr/lib/roninos/run-app" then return there and real(arg[0], ...) or nil end return real(p, ...) end
hl = { env = function() end, dsp = { exec_cmd = function(c, r) return tostring(c) .. (r and " +rules" or "") end } }
dofile(arg[1])
print(hl.dsp.exec_cmd("xdg-terminal-exec"))
print(hl.dsp.exec_cmd("sh -c 'a b'", {}))
print(hl.dsp.exec_cmd("dms ipc call spotlight toggle"))
S
  run lua5.4 "$home/keys.lua" "$home/.config/hypr/roninos/env.lua" there
  [ "${lines[0]}" = "/usr/lib/roninos/run-app sh -c 'xdg-terminal-exec'" ]
  [ "${lines[1]}" = "/usr/lib/roninos/run-app sh -c 'sh -c '\\''a b'\\''' +rules" ]
  [ "${lines[2]}" = "dms ipc call spotlight toggle" ]
  # without it, the keys work as before
  run lua5.4 "$home/keys.lua" "$home/.config/hypr/roninos/env.lua" gone
  [ "${lines[0]}" = xdg-terminal-exec ]
}

@test "the first account starts with the shell's code already compiled (24 Dec: 1.7 s of its first login)" {
  T=$(mktemp -d)
  mkdir -p "$T/share/home" "$T/share/shell-cache/abc"; echo x > "$T/share/home/a"; echo compiled > "$T/share/shell-cache/abc/qmlcache.pack"
  go() { env -u XDG_CACHE_HOME -u XDG_STATE_HOME -u XDG_DATA_HOME RONINOS_SESSION_DIR="$T/share" HOME="$T/$1" XDG_RUNTIME_DIR="$2" "$x/usr/bin/roninos-session-setup"; }
  p=.cache/quickshell/by-shell/abc/qmlcache.pack
  mkdir "$T/first" "$T/second" "$T/none"
  go first /run/user/1000
  [ "$(cat "$T/first/$p")" = compiled ]
  # the one its shell writes later is never replaced
  echo newer > "$T/first/$p"
  go first /run/user/1000
  [ "$(cat "$T/first/$p")" = newer ]
  # another account's paths are not in it: it would be 11 MB for nothing
  go second /run/user/1001
  [ ! -e "$T/second/.cache/quickshell" ]
  # and a system without it starts all the same
  rm -r "$T/share/shell-cache"
  go none /run/user/1000
  [ -e "$T/none/a" ]
  rm -r "$T"
}

# The PC sleeps only once the lock screen covers the desktop. A fake shell: $T/status-1, -2... are what "lock status"
# answers in turn (the last one stays), $T/wanted what the setting says; no file, no answer.
sleeper() {
  T=$BATS_TEST_TMPDIR; L="${LOCKER:-$BATS_TEST_DIRNAME/../packages/roninos-session/files/lock-before-sleep}"; mkdir -p "$T/bin" "$T/home/.config/dms"
  echo '{"lockBeforeSuspend": true}' > "$T/home/.config/dms/settings.json"; echo true > "$T/wanted"
  cat > "$T/bin/setpriv" <<'F'
#!/bin/bash
while [ "$1" != env ]; do shift; done; exec "$@"
F
  cat > "$T/bin/getent" <<F
#!/bin/bash
echo "tester:x:1000:1000::$T/home:/bin/bash"
F
  # what it answers was copied from a VM (25 Dec): Debian 13's prints this table whatever --output says
  FX="${FIXTURES:-$BATS_TEST_DIRNAME/fixtures}"; echo loginctl-desktop > "$T/sessions"
  cat > "$T/bin/loginctl" <<F
#!/bin/bash
row() { awk -v s="\$1" '\$1 == s' "$FX/\$(cat "$T/sessions").txt"; }
case "\$1 \$4" in
  "list-sessions "*)
    if [ "\$2" = --no-legend ]; then sed '1d;/^\$/,\$d' "$FX/\$(cat "$T/sessions").txt"; else cat "$FX/\$(cat "$T/sessions").txt"; fi ;;
  "show-session Class") row "\$2" | grep -oE 'manager-early|manager|greeter|user' | tail -n 1 ;;
  "show-session "*)
    f="$T/\$(tr A-Z a-z <<<"\$4")"
    if [ -e "\$f" ]; then cat "\$f"; else sed -n "s/^\$4=//p" "$FX/loginctl-session.txt"; fi ;;
  *) echo "loginctl \$*" >> "$T/asked" ;;
esac
F
  printf '#!/bin/sh\n[ -e "%s/hyprland" ]\n' "$T" > "$T/bin/pgrep"
  cat > "$T/bin/systemd-run" <<F
#!/bin/bash
echo "systemd-run \$*" >> "$T/asked"
F
  cat > "$T/bin/dms" <<F
#!/bin/bash
case "\$3 \$4" in
  "lock status") n=\$((\$(cat "$T/n" 2>/dev/null || echo 0) + 1)); echo \$n > "$T/n"
    while [ \$n -gt 1 ] && [ ! -e "$T/status-\$n" ]; do n=\$((n - 1)); done; cat "$T/status-\$n" 2>/dev/null || exit 1 ;;
  "settings get") cat "$T/wanted" 2>/dev/null || exit 1 ;;
  "lock lock") echo "lock" >> "$T/asked" ;;
esac
F
  chmod +x "$T"/bin/*; : > "$T/asked"
}
state() { # state <n> <key=true>...: everything else is false
  local n=$1; shift; printf '%s\n' "$@" | jq -Rn '{shouldLock:false,releasing:false,sessionLockSecure:false,pendingLock:false,customLocker:false,customLockerSpawned:false} + ([inputs | select(. != "") | {(.): true}] | add // {})' > "$T/status-$n"
}
sleeps() { SECONDS=0; run env PATH="$T/bin:$PATH" RONINOS_LOCK_LIMIT="${LIMIT:-10}" bash "$L" "$@"; }
asked() { grep -c "^$1" "$T/asked" || true; }

@test "sleeping waits for the lock screen, and asks for it when nobody has" {
  sleeper; state 1; state 2 shouldLock; state 3 shouldLock; state 4 shouldLock sessionLockSecure
  sleeps
  [ "$status" -eq 0 ]
  [ "$output" = "the desktop of user 1000 (session c2)" ]
  [ "$(cat "$T/n")" -eq 4 ]
  [ "$(asked lock)" -eq 1 ]
}

@test "sleeping waits for a shell that is still loading, and a desktop that has only just begun" {
  sleeper; printf '' > "$T/status-1"; printf '' > "$T/status-2"; state 3; state 4 shouldLock sessionLockSecure
  sleeps
  [ "$status" -eq 0 ]
  [ "$(cat "$T/n")" -eq 4 ]
  [ "$(asked lock)" -eq 1 ]
}

@test "a lock screen that is being opened is not a covered desktop" {
  sleeper; state 1 shouldLock sessionLockSecure releasing; state 2 shouldLock sessionLockSecure
  sleeps
  [ "$status" -eq 0 ]
  [ "$(cat "$T/n")" -eq 2 ]
  [ "$(asked lock)" -eq 1 ]
}

@test "with Lock before suspend off nothing is locked, also when only the file can say it (the USB stick)" {
  sleeper; state 1; echo false > "$T/wanted"
  sleeps
  [ "$(asked .)" -eq 0 ]
  rm "$T/wanted"; echo '{"lockBeforeSuspend": false}' > "$T/home/.config/dms/settings.json"
  sleeps
  [ "$(asked .)" -eq 0 ]
  rm "$T"/status-*
  sleeps
  [ "$status" -eq 0 ]
  [ "$(asked .)" -eq 0 ]
  [ "$SECONDS" -lt 5 ]
}

@test "the person's own locker is started, and counts once it runs" {
  sleeper; state 1 customLocker; state 2 customLocker customLockerSpawned
  sleeps
  [ "$(cat "$T/n")" -eq 2 ]
  [ "$(asked lock)" -eq 1 ]
}

@test "a desktop on another console is asked to lock and does not hold up sleeping" {
  sleeper; state 1; echo no > "$T/active"
  sleeps
  [ "$status" -eq 0 ]
  [ "$(cat "$T/n")" -eq 1 ]
  [ "$(asked lock)" -eq 1 ]
  state 1 pendingLock; : > "$T/asked"
  sleeps
  [ "$(asked lock)" -eq 0 ]
}

@test "a shell that never answers lets the PC sleep in the end, and is asked again on waking" {
  sleeper; LIMIT=1 sleeps
  [ "$status" -eq 0 ]
  [[ "$output" == *"did not come in 1 seconds"* ]]
  [ "$(asked 'loginctl lock-session c2')" -eq 1 ]
  grep -q '^systemd-run .*--setenv=RONINOS_LOCK_TRIES=600 .*lock-before-sleep c2$' "$T/asked"
  # on waking it goes on asking, whatever the clock says, and ends when the desktop is covered
  state 1; state 2 shouldLock sessionLockSecure; rm -f "$T/n"; : > "$T/asked"
  export RONINOS_LOCK_TRIES=600; LIMIT=0 sleeps c2
  [ "$status" -eq 0 ]
  [ "$(asked lock)" -eq 1 ]
  [ "$(asked systemd-run)" -eq 0 ]
}

@test "a text console, a session without a screen and another desktop are not waited for" {
  sleeper; echo tty > "$T/type"
  sleeps
  [ "$status" -eq 0 ]
  [ ! -e "$T/n" ]
  echo wayland > "$T/type"; echo > "$T/seat"
  sleeps
  [ ! -e "$T/n" ]
  echo gnome > "$T/desktop"; echo seat0 > "$T/seat"
  sleeps
  [ ! -e "$T/n" ]
  echo loginctl-login > "$T/sessions"; rm "$T/desktop"
  sleeps
  [ ! -e "$T/n" ]
  [ -z "$output" ]
  echo loginctl-desktop > "$T/sessions"
  # ...but ours is, before Hyprland runs too, and a Hyprland started under another name
  state 1 shouldLock sessionLockSecure; echo roninos > "$T/desktop"
  sleeps
  [ -e "$T/n" ]
  rm "$T/n"; echo > "$T/desktop"; touch "$T/hyprland"
  sleeps
  [ -e "$T/n" ]
}

@test "sleep.target brings the lock in, before the 580 driver leaves the screen; installing the package does not start it" {
  d=$(echo "$DEBS"/roninos-session_*.deb); u="$BATS_TEST_TMPDIR/u"; dpkg-deb -x "$d" "$u"; dpkg-deb -e "$d" "$BATS_TEST_TMPDIR/c"
  s="$u/usr/lib/systemd/system"
  [ "$(readlink "$s/sleep.target.wants/roninos-lock-before-sleep.service")" = ../roninos-lock-before-sleep.service ]
  [ -x "$u/usr/libexec/roninos/lock-before-sleep" ]
  before=$(sed -n 's/^Before=//p' "$s/roninos-lock-before-sleep.service")
  for x in sleep.target nvidia-suspend.service nvidia-hibernate.service nvidia-suspend-then-hibernate.service; do grep -qw -- "$x" <<<"$before"; done
  # it gives up by itself well before systemd stops it
  [ "$(sed -n 's/^TimeoutStartSec=//p' "$s/roninos-lock-before-sleep.service")" -gt "$(sed -n 's/^LIMIT=.*:-\([0-9]*\)}.*/\1/p' "$u/usr/libexec/roninos/lock-before-sleep")" ]
  # installed on a running system it is known at once and not started: that is all systemd is asked, and nothing in a build
  mkdir "$BATS_TEST_TMPDIR/b" "$BATS_TEST_TMPDIR/r"; printf '#!/bin/sh\necho "$*" >> "%s"\n' "$BATS_TEST_TMPDIR/asked" > "$BATS_TEST_TMPDIR/b/systemctl"; chmod 755 "$BATS_TEST_TMPDIR/b/systemctl"
  install_it() { PATH="$BATS_TEST_TMPDIR/b:$PATH" DPKG_ROOT="$BATS_TEST_TMPDIR/r" "$BATS_TEST_TMPDIR/c/postinst" configure; }
  install_it
  [ ! -e "$BATS_TEST_TMPDIR/asked" ]
  mkdir -p "$BATS_TEST_TMPDIR/r/run/systemd/system"
  install_it
  [ "$(cat "$BATS_TEST_TMPDIR/asked")" = daemon-reload ]
}

@test "KDE apps get the shell's colours: the scheme's groups go into kdeglobals, the person's own are left" {
  t="$BATS_TEST_TMPDIR"; k="$t/config/kdeglobals"; s="$t/data/color-schemes/DankMatugen.colors"
  run_it() { HOME="$t" XDG_CONFIG_HOME="$t/config" XDG_DATA_HOME="$t/data" XDG_STATE_HOME="$t/state" "$x/usr/libexec/roninos/kde-colors"; }
  scheme() { mkdir -p "$(dirname "$s")"; printf '[General]\nName=Dank\n\n[Colors:Button]\nForegroundNormal=%s\n\n[Colors:Header][Inactive]\nForegroundNormal=%s\n' "$1" "$1" > "$s"; }
  run_it   # no scheme yet: nothing is written
  [ ! -e "$k" ]
  scheme 230,230,230; run_it
  [ "$(grep -c 'ForegroundNormal=230,230,230' "$k")" = 2 ]
  # the scheme's own name does not go in
  run grep -c 'Name=Dank' "$k"
  [ "$output" = 0 ]
  # the person's other settings stay, in a linked file too, and the colours follow the shell's
  mkdir "$t/dots"; printf '[KDE]\nSingleClick=true\n' > "$t/dots/kdeglobals"; ln -sf "$t/dots/kdeglobals" "$k"; run_it
  [ -L "$k" ]
  scheme 20,20,20; run_it
  grep -qx 'SingleClick=true' "$k"
  [ "$(grep -c 'ForegroundNormal=20,20,20' "$k")" = 2 ]
  run grep -c 230 "$k"
  [ "$output" = 0 ]
  # cut right after the file, or right before it: the next colours still go in
  mkdir "$t/bin"
  for cut in after before; do
    printf '#!/bin/sh\ncase "$2" in */kdeglobals) [ %s = before ] || /bin/mv "$@"; kill -9 $PPID;; *) exec /bin/mv "$@";; esac\n' "$cut" > "$t/bin/mv"; chmod 755 "$t/bin/mv"
    scheme "9,9,$([ "$cut" = after ] && echo 1 || echo 2)"; PATH="$t/bin:$PATH" run_it || true
    scheme 30,30,30; run_it
    [ "$(grep -c 'ForegroundNormal=30,30,30' "$k")" = 2 ]
    rm -f "$t/dots"/kdeglobals.*
  done
  # KDE writing the same values in another order changes nothing
  printf '[Colors:Header][Inactive]\nForegroundNormal=30,30,30\n[Colors:Button]\nForegroundNormal=30,30,30\n[KDE]\nSingleClick=true\n' > "$k"
  scheme 40,40,40
  # a login does it too, for an account whose colours were made before this
  HOME="$t" XDG_CONFIG_HOME="$t/config" XDG_DATA_HOME="$t/data" XDG_STATE_HOME="$t/state" RONINOS_KDE_COLORS="$x/usr/libexec/roninos/kde-colors" RONINOS_SESSION_DIR="$x/usr/share/roninos/session" "$x/usr/bin/roninos-session-setup"
  [ "$(grep -c 'ForegroundNormal=40,40,40' "$k")" = 2 ]
  # colours the person chose are theirs
  sed -i 's/40,40,40/1,2,3/' "$k"; scheme 50,50,50; run_it
  [ "$(grep -c 'ForegroundNormal=1,2,3' "$k")" = 2 ]
  # so is a scheme chosen in an app's own menu
  rm -f "$k"; printf '[UiSettings]\nColorScheme=BreezeLight\n' > "$k"; cp "$k" "$t/was"; run_it
  cmp "$k" "$t/was"
  # nothing half-written is left beside it
  [ "$(ls -A "$t/config" "$t/dots" | grep -c 'kdeglobals\.')" = 0 ]
  # apps that are open are told once the new colours are in the file; without a session bus it is no failure
  mkdir "$t/say"; printf '#!/bin/sh\n{ grep -c 60,60,60 "%s"; printf "%%s\\n" "$@"; } > "%s"\nexit 1\n' "$k" "$t/said" > "$t/say/gdbus"; chmod 755 "$t/say/gdbus"
  rm "$k"; scheme 60,60,60; PATH="$t/say:$PATH" run_it
  [ "$(head -n 1 "$t/said")" = 2 ]
  grep -qx '/kdeglobals' "$t/said"
  grep -qx 'org.kde.kconfig.notify.ConfigChanged' "$t/said"
}

# With a light scheme chosen in Plasma, KCalc's keys had dark text on dark buttons back in RoninOS: the window's
# colours are the shell's there, whatever Plasma has.
@test "a colour scheme chosen in Plasma is Plasma's: RoninOS's session uses the shell's, and Plasma gets it back" {
  t="$BATS_TEST_TMPDIR"; k="$t/config/kdeglobals"; s="$t/data/color-schemes/DankMatugen.colors"; e="$x/etc/xdg/plasma-workspace/env/roninos-colors.sh"
  run_it() { HOME="$t" XDG_CONFIG_HOME="$t/config" XDG_DATA_HOME="$t/data" XDG_STATE_HOME="$t/state" "$x/usr/libexec/roninos/kde-colors" "$@"; }
  scheme() { mkdir -p "$(dirname "$s")"; printf '[Colors:Button]\nForegroundNormal=%s\n\n[Colors:Window]\nForegroundNormal=%s\n' "$1" "$1" > "$s"; }
  values() { awk '/^\[/ { g = $0; next } NF { print g $0 }' "$1" | sort; }
  mkdir -p "$t/config"; scheme 230,230,230; run_it
  # chosen in Plasma: its name and its colours
  printf '[General]\nColorScheme=BreezeLight\nfont=Noto\n\n[Colors:Button]\nForegroundNormal=35,38,41\n\n[Colors:View]\nForegroundNormal=35,38,41\n\n[KDE]\nSingleClick=true\n' > "$k"; cp "$k" "$t/plasma"
  run_it
  cat "$k"
  [ "$(grep -c 'ForegroundNormal=230,230,230' "$k")" = 2 ]
  ! grep -qE '35,38,41|ColorScheme=' "$k" || false
  grep -qx 'font=Noto' "$k"
  grep -qx 'SingleClick=true' "$k"
  # the shell's colours keep changing meanwhile
  scheme 20,20,20; run_it
  [ "$(grep -c 'ForegroundNormal=20,20,20' "$k")" = 2 ]
  # Plasma starts: everything is as it was left there, and once only
  run_it plasma
  [ "$(values "$k")" = "$(values "$t/plasma")" ]
  cp "$k" "$t/was"; run_it plasma; cmp "$k" "$t/was"
  # another one chosen there, and back again; with no [General] left in the file either
  sed -i 's/BreezeLight/OceanLight/; s/35,38,41/1,1,1/; /^font=/d' "$k"; cp "$k" "$t/plasma"; run_it
  ! grep -qE '1,1,1|ColorScheme=' "$k" || false
  sed -i '/^\[General\]$/d' "$k"; run_it plasma
  [ "$(values "$k")" = "$(values "$t/plasma")" ]
  # one chosen since then in RoninOS, from KDE's settings, is the newest: the older does not come back over it
  run_it; printf '[General]\nColorScheme=Newer\n' > "$k"; cp "$k" "$t/was"; run_it plasma
  cmp "$k" "$t/was"
  # a global theme of Plasma's leaves its colours without a scheme's name; Plasma has started here (kdedefaults)
  mkdir "$t/config/kdedefaults"; rm -rf "$t/state"; printf '[KDE]\nSingleClick=true\n[Colors:Button]\nForegroundNormal=35,38,41\n' > "$k"; cp "$k" "$t/plasma"; run_it
  ! grep -q '35,38,41' "$k" || false
  grep -q '20,20,20' "$k"
  run_it plasma
  [ "$(values "$k")" = "$(values "$t/plasma")" ]
  # the shell's own scheme named there meanwhile: one name is left, Plasma's
  printf '[General]\nColorScheme=BreezeLight\n[Colors:Button]\nForegroundNormal=35,38,41\n' > "$k"; cp "$k" "$t/plasma"; run_it
  sed -i '1i [General]\nColorScheme=DankMatugenDark' "$k"; run_it plasma
  [ "$(values "$k")" = "$(values "$t/plasma")" ]
  # nothing chosen in Plasma: nothing to give back
  rm -rf "$k" "$t/state"; run_it; cp "$k" "$t/was"; run_it plasma; cmp "$k" "$t/was"
  # Plasma sources it in its own shell before anything reads the colours: it can't stop it or change it
  [ -f "$e" ]
  sh -n "$e"
  [ "$(sh -c 'set +e; . "$1"; case $- in *e*) echo changed;; esac; echo alive' sh "$e")" = alive ]
  grep -q '/usr/libexec/roninos/kde-colors plasma' "$e"
}

# look, run as the sessions run it, with a real dconf: a system database under the account's, as on an installed PC
look_setup() {
  t="$BATS_TEST_TMPDIR"; c="$t/config"; own="$t/state/roninos/look"; mkdir -p "$c/gtk-3.0" "$c/gtk-4.0" "$t/data" "$t/db.d" "$t/run"; chmod 700 "$t/run"
  # not exported: HOME is the test runner's too
  L=(env "HOME=$t" "XDG_CONFIG_HOME=$c" "XDG_STATE_HOME=$t/state" "XDG_DATA_HOME=$t/data" "XDG_RUNTIME_DIR=$t/run" "RONINOS_DCONF_PROFILE=$x/usr/share/roninos/session/dconf-user" "DCONF_PROFILE=$t/profile")
  mkdir -p "/etc/dconf/db/look.d"; printf "[org/gnome/desktop/interface]\nicon-theme='Hatter'\ngtk-theme='adw'\n" > /etc/dconf/db/look.d/1; dconf update
  printf 'user-db:user\nsystem-db:look\n' > "$t/profile"
}
look() { "${L[@]}" dbus-run-session -- "$x/usr/libexec/roninos/look" "$1" 2>&1 | { grep -v '^dbus-daemon' || true; }; return "${PIPESTATUS[0]}"; }
sets() { "${L[@]}" dbus-run-session -- sh -c 'while [ $# -gt 0 ]; do dconf write "/org/gnome/desktop/$1" "$2"; shift 2; done' sh "$@" 2>/dev/null; }
is() { "${L[@]}" dconf read "/org/gnome/desktop/$1"; }
chosen_here() { "${L[@]}" "DCONF_PROFILE=$x/usr/share/roninos/session/dconf-user" dconf read "/org/gnome/desktop/$1"; }
kde_writes() {
  sets interface/icon-theme "'breeze'" interface/font-name "'Noto Sans,  10'" interface/gtk-theme "'Breeze'" sound/theme-name "'ocean'" wm/preferences/button-layout "'icon:close'"
  for v in 3.0 4.0; do printf '[Settings]\ngtk-icon-theme-name=breeze\n' > "$c/gtk-$v/settings.ini"; printf '\n@import "colors.css";' >> "$c/gtk-$v/gtk.css"; echo '@define-color a b;' > "$c/gtk-$v/colors.css"; done
  echo breeze > "$t/.gtkrc-2.0"; mkdir -p "$c/xsettingsd"; echo breeze > "$c/xsettingsd/xsettingsd.conf"
}

@test "after KDE, RoninOS has its icons, theme and font again: the ones chosen, and its own where nothing was" {
  look_setup; echo ours > "$c/gtk-3.0/gtk.css"; echo ours4 > "$c/gtk-4.0/gtk.css"
  sets interface/font-name "'Chosen 12'"
  look plasma; kde_writes
  [ "$(is interface/icon-theme)" = "'breeze'" ]
  look roninos
  [ "$(is interface/font-name)" = "'Chosen 12'" ]
  [ "$(is interface/icon-theme)" = "'Hatter'" ]
  [ -z "$(chosen_here interface/icon-theme)" ]   # nobody chose it: it follows RoninOS's updates
  [ -z "$(chosen_here interface/gtk-theme)$(chosen_here sound/theme-name)$(chosen_here wm/preferences/button-layout)" ]
  [ "$(cat "$c/gtk-3.0/gtk.css" "$c/gtk-4.0/gtk.css")" = "$(printf 'ours\nours4')" ]
  [ -z "$(ls "$c"/gtk-*/settings.ini "$c"/gtk-*/colors.css "$t/.gtkrc-2.0" "$c/xsettingsd/xsettingsd.conf" 2>/dev/null)" ]
  # a theme for GTK apps chosen in KDE's settings is only written there: KDE finds it again
  look plasma
  grep -q breeze "$c/gtk-3.0/settings.ini"
  [ "$(is interface/icon-theme)" = "'breeze'" ]
}

@test "a new account that starts in KDE finds RoninOS as it comes" {
  look_setup; look plasma; kde_writes; look roninos
  [ "$(is interface/icon-theme)" = "'Hatter'" ]
  [ -z "$(chosen_here interface/font-name)" ]
  [ ! -e "$c/gtk-3.0/gtk.css" ]   # roninos-session-setup, right after, puts RoninOS's
}

# 29 Dec, the owner: GNOME had to start dark. Entered for the first time after KDE, it kept the light mode KDE had written.
@test "a desktop used for the first time takes RoninOS's look, not the one another desktop left" {
  look_setup; look plasma; kde_writes; sets interface/color-scheme "'prefer-light'"
  look gnome
  [ -z "$(chosen_here interface/color-scheme)$(chosen_here interface/font-name)" ]
  [ "$(is interface/icon-theme)" = "'Hatter'" ]
  [ ! -e "$c/gtk-3.0/settings.ini" ]
  look plasma; [ "$(is interface/color-scheme)$(is interface/icon-theme)" = "'prefer-light''breeze'" ]
  # light chosen in RoninOS: light there too
  find "$t" -mindepth 1 -delete; look_setup; sets interface/color-scheme "'default'"
  look plasma; kde_writes; sets interface/color-scheme "'prefer-dark'"
  look gnome; [ "$(is interface/color-scheme)" = "'default'" ]
}

# 29 Dec: KDE's first time after RoninOS in light mode had dark windows and light GTK 3 apps
@test "GTK 3 apps follow KDE's colours from its first time, with KDE's own theme, unless somebody chose another" {
  for had in "'adw-gtk3'" "'adw-gtk3-dark'"; do
    look_setup; mkdir -p "$t/themes/Breeze"; L+=("RONINOS_THEMES=$t/themes"); sets interface/gtk-theme "$had"
    look plasma; [ "$(is interface/gtk-theme)" = "'Breeze'" ]
    # one chosen in KDE stays, and RoninOS has its own back
    sets interface/gtk-theme "'Mine'"; look roninos; [ "$(is interface/gtk-theme)" = "$had" ]
    look plasma; [ "$(is interface/gtk-theme)" = "'Mine'" ]
    find "$t" -mindepth 1 -delete
  done
  look_setup; mkdir -p "$t/themes/Breeze"; L+=("RONINOS_THEMES=$t/themes"); sets interface/gtk-theme "'Chosen'"
  look plasma; [ "$(is interface/gtk-theme)" = "'Chosen'" ]
  # GNOME keeps RoninOS's: its extension changes one for the other
  find "$t" -mindepth 1 -delete; look_setup; mkdir -p "$t/themes/Breeze"; L+=("RONINOS_THEMES=$t/themes"); sets interface/gtk-theme "'adw-gtk3'"
  look gnome; [ "$(is interface/gtk-theme)" = "'adw-gtk3'" ]
  # without KDE's theme there is nothing to give
  find "$t" -mindepth 1 -delete; look_setup; L+=("RONINOS_THEMES=$t/themes"); sets interface/gtk-theme "'adw-gtk3'"
  look plasma; [ "$(is interface/gtk-theme)" = "'adw-gtk3'" ]
}

@test "RoninOS, GNOME, KDE, RoninOS, GNOME: each finds its own look" {
  look_setup; sets interface/icon-theme "'Mine'"
  look gnome; [ "$(is interface/icon-theme)" = "'Mine'" ]   # its first time: as it was until now
  sets interface/icon-theme "'Adwaita'" interface/color-scheme "'default'" interface/accent-color "'green'"
  look plasma; kde_writes
  look roninos; [ "$(is interface/icon-theme)" = "'Mine'" ]; [ -z "$(is interface/accent-color)" ]; [ ! -e "$c/gtk-3.0/settings.ini" ]
  sets interface/icon-theme "'Mine2'"
  look gnome; [ "$(is interface/icon-theme)" = "'Adwaita'" ]; [ "$(is interface/accent-color)" = "'green'" ]; [ -z "$(is sound/theme-name)" ]
  look roninos; [ "$(is interface/icon-theme)" = "'Mine2'" ]
  # the same desktop again: what was changed in it stays
  sets interface/icon-theme "'Mine3'"; look roninos; [ "$(is interface/icon-theme)" = "'Mine3'" ]
}

@test "a cut while the look changes hands loses nothing, at any step" {
  look_setup; sets interface/icon-theme "'Mine'" interface/font-name "'Chosen 12'"; echo ours > "$c/gtk-3.0/gtk.css"
  look plasma; kde_writes; cp -a "$t" "$BATS_TEST_TMPDIR.kde"
  # stopped before each command that writes, one later every time, until one run gets to the end
  mkdir "$BATS_TEST_TMPDIR.bin"
  for p in mv cp rm dconf mkdir sync; do
    printf '#!/bin/sh\n[ "%s $1" = "dconf dump" ] || { n=$(($(cat "$CUT") - 1)); echo $n > "$CUT"; [ $n -gt 0 ] || { kill -9 $PPID; exit 1; }; }\nexec %s "$@"\n' "$p" "$(command -v $p)" > "$BATS_TEST_TMPDIR.bin/$p"
  done
  chmod +x "$BATS_TEST_TMPDIR.bin"/*
  cuts=0
  for n in $(seq 1 120); do
    find "$t" -mindepth 1 -delete; cp -a "$BATS_TEST_TMPDIR.kde/." "$t/"; echo "$n" > "$BATS_TEST_TMPDIR.cut"
    "${L[@]}" "CUT=$BATS_TEST_TMPDIR.cut" dbus-run-session -- env "PATH=$BATS_TEST_TMPDIR.bin:$PATH" "$x/usr/libexec/roninos/look" roninos >/dev/null 2>&1 || true
    [ "$(cat "$BATS_TEST_TMPDIR.cut")" -le 0 ] || break
    cuts=$n
    look roninos
    [ "$(is interface/icon-theme)$(is interface/font-name)$(cat "$c/gtk-3.0/gtk.css")" = "'Mine''Chosen 12'ours" ] || { echo "cut $n"; false; }
    [ ! -e "$c/gtk-3.0/settings.ini" ] || { echo "cut $n"; false; }
    look plasma
    [ "$(is interface/icon-theme)$(cat "$t/.gtkrc-2.0")" = "'breeze'breeze" ] || { echo "cut $n: KDE's"; false; }
  done
  echo "$cuts cuts"
  [ "$cuts" -gt 20 ]
  [ "$cuts" -lt 120 ]
}

@test "a step that fails is not taken for done: the next start puts back what it left (26 Dec, review)" {
  look_setup; sets interface/icon-theme "'Mine'" interface/font-name "'Chosen 12'"; mkdir "$t/dots"; echo ours > "$t/dots/gtk.css"; ln -s ../../dots/gtk.css "$c/gtk-3.0/gtk.css"; echo ours4 > "$c/gtk-4.0/gtk.css"
  look plasma; rm "$c/gtk-3.0/gtk.css"; kde_writes; echo kde > "$t/dots/gtk.css"; cp -a "$t" "$BATS_TEST_TMPDIR.kde"
  # one command more each time does nothing and says so, and look goes on
  mkdir "$BATS_TEST_TMPDIR.bin"
  for p in mv cp rm dconf mkdir sync cat; do
    printf '#!/bin/sh\nn=$(($(%s "$CUT") - 1)); echo $n > "$CUT"; [ $n != 0 ] || { echo "%s $1" > "$CUT.what"; exit 1; }\nexec %s "$@"\n' "$(command -v cat)" "$p" "$(command -v $p)" > "$BATS_TEST_TMPDIR.bin/$p"
  done
  chmod +x "$BATS_TEST_TMPDIR.bin"/*
  as_chosen() { [ "$(is interface/icon-theme)$(is interface/font-name)$(cat "$c/gtk-3.0/gtk.css" "$c/gtk-4.0/gtk.css" | tr -d '\n')$(readlink "$c/gtk-3.0/gtk.css")" = "'Mine''Chosen 12'oursours4../../dots/gtk.css" ] && [ -z "$(chosen_here sound/theme-name)" ] && [ ! -e "$c/gtk-3.0/settings.ini" ]; }
  fails=0; seen=
  for n in $(seq 1 160); do
    find "$t" -mindepth 1 -delete; cp -a "$BATS_TEST_TMPDIR.kde/." "$t/"; echo "$n" > "$BATS_TEST_TMPDIR.cut"
    "${L[@]}" "CUT=$BATS_TEST_TMPDIR.cut" dbus-run-session -- env "PATH=$BATS_TEST_TMPDIR.bin:$PATH" "$x/usr/libexec/roninos/look" roninos >/dev/null 2>&1 || true
    [ "$(cat "$BATS_TEST_TMPDIR.cut")" -le 0 ] || break
    fails=$n; what=$(cat "$BATS_TEST_TMPDIR.cut.what"); seen="$seen$what;"
    if [ "$(cat "$own/owner")" = roninos ]; then as_chosen || { echo "failure $n ($what): said to be done, and it is not"; false; }; fi
    look roninos
    as_chosen || { echo "failure $n ($what): not put back at the next start"; false; }
    look plasma
    [ "$(is interface/icon-theme)$(cat "$t/.gtkrc-2.0")" = "'breeze'breeze" ] || { echo "failure $n ($what): KDE's"; false; }
  done
  echo "$fails failures: $seen"
  [ "$fails" -gt 20 ]
  [ "$fails" -lt 160 ]
  for w in 'dconf write' 'dconf reset' 'dconf dump' 'cp -pP' 'rm -f' 'mv -fT'; do [[ "$seen" == *"$w"* ]] || { echo "never failed: $w"; false; }; done
}

@test "a file that is a link comes back as the link, and what it leads to as it was" {
  look_setup; mkdir "$t/dots"; echo mine > "$t/dots/gtk.css"; ln -s ../../dots/gtk.css "$c/gtk-3.0/gtk.css"; echo ini > "$t/dots/ini"; ln -s "$t/dots/ini" "$c/gtk-3.0/settings.ini"; ln -s nowhere "$c/gtk-4.0/gtk.css"
  look plasma
  rm "$c/gtk-3.0/gtk.css" "$c/gtk-4.0/gtk.css"; echo kde | tee "$c/gtk-3.0/gtk.css" "$c/gtk-4.0/gtk.css" >/dev/null   # KDE puts a file in its place
  echo kde > "$c/gtk-3.0/settings.ini"                                          # or writes through it
  look roninos
  [ "$(readlink "$c/gtk-3.0/gtk.css")" = ../../dots/gtk.css ]
  [ "$(cat "$t/dots/gtk.css")" = mine ]
  [ "$(readlink "$c/gtk-3.0/settings.ini")" = "$t/dots/ini" ]
  [ "$(cat "$t/dots/ini")" = ini ]
  [ "$(readlink "$c/gtk-4.0/gtk.css")" = nowhere ]
}

@test "KDE's daemon is over before RoninOS's look goes back, also one that does not end" {
  look_setup; look plasma; kde_writes; bin="$t/bin"; mkdir "$bin"
  # a kded6 that ends by itself, writing at the last moment
  cp "$(command -v sleep)" "$bin/kded6"
  ( "$bin/kded6" 1; sets interface/icon-theme "'late'" ) &
  sleep 0.2; look roninos; wait
  [ "$(is interface/icon-theme)" != "'breeze'" ]
  # one that stays
  look plasma; kde_writes; "$bin/kded6" 60 & p=$!
  sleep 0.2; look roninos
  ! kill -0 "$p" 2>/dev/null || false
  [ "$(is interface/icon-theme)" = "'Hatter'" ]
  # Plasma alive on another console keeps its own
  look plasma; cp "$(command -v sleep)" "$bin/kwin_wayland"; "$bin/kwin_wayland" 60 & w=$!; "$bin/kded6" 60 & p=$!
  sleep 0.2; look roninos
  kill -0 "$p"
  kill "$p" "$w"
}

@test "Plasma starts after the RoninOS session before it has ended, and never ends one that is in use" {
  # its last step (roninos-session-end) stops the desktop's targets: that late, it took KWin down (VM 28 Dec)
  t="$BATS_TEST_TMPDIR"; e="$x/etc/xdg/plasma-workspace/env/roninos-colors.sh"; mkdir "$t/bin"
  # roninos-session-end runs for the first $LEFT questions; $OURS: hyprland-session.target is still up; $JOB: what
  # systemd has yet to do with graphical-session.target
  cat > "$t/bin/systemctl" <<EOL
#!/bin/sh
echo "\$*" >> "$t/asked"
case "\$*" in
  *is-active*roninos-session-end.service) [ "\$(grep -c 'is-active roninos-session-end' "$t/asked")" -le "\$LEFT" ];;
  *is-active*hyprland-session.target) [ "\$OURS" = 1 ];;
  *list-jobs*graphical-session.target) [ -z "\$JOB" ] || echo "123 graphical-session.target \$JOB waiting";;
esac
EOL
  # is a RoninOS session there? It must be asked for any of them, not for the one a left over variable names
  printf '#!/bin/sh\necho "session $* [$HYPRLAND_INSTANCE_SIGNATURE]" >> "%s/asked"\n[ "$THERE" = 1 ]\n' "$t" > "$t/bin/hyprland-session"
  printf '#!/bin/sh\n' > "$t/bin/sleep"; chmod 755 "$t"/bin/*
  grep -q '/usr/libexec/roninos/hyprland-session alive' "$e"
  sed "s,/usr/libexec/roninos/hyprland-session,$t/bin/hyprland-session,g" "$e" > "$t/colors.sh"
  start() { rm -f "$t/asked"; env HOME="$t" LEFT=0 OURS=0 THERE=0 JOB= HYPRLAND_INSTANCE_SIGNATURE=gone PATH="$t/bin:$PATH" "$@" sh "$t/colors.sh"; cat "$t/asked"; }
  stop='session clear [gone]'
  # still ending: asked until it is over, and only then what is left of it is stopped
  start LEFT=3 OURS=1
  [ "$(grep -c 'is-active roninos-session-end.service' "$t/asked")" = 4 ]
  [ "$(tail -n 1 "$t/asked")" = "$stop" ]
  # its own target is gone and the desktop's is about to be stopped: Plasma waits for that too
  start JOB=stop
  [ "$(tail -n 1 "$t/asked")" = "$stop" ]
  # nothing of RoninOS's is left: asked once, no wait. A GNOME of the same account on another console keeps its target
  start
  [ "$(grep -c 'is-active roninos-session-end.service' "$t/asked")" = 1 ]
  ! grep -q '^session clear' "$t/asked" || false
  start JOB=start
  ! grep -q '^session clear' "$t/asked" || false
  # one in use on another console stays: Plasma waits 5 s at most and stops nothing
  start LEFT=1000 OURS=1
  [ "$(grep -c 'is-active roninos-session-end.service' "$t/asked")" = 50 ]
  ! grep -q '^session clear' "$t/asked" || false
  # and so does one whose last step is not running, however that came about
  start OURS=1 THERE=1
  grep -qx 'session alive \[\]' "$t/asked"
  ! grep -q '^session clear' "$t/asked" || false
}

@test "with no other desktop used the look is not touched, and a step that fails never stops the login" {
  look_setup; look roninos
  [ ! -e "$own" ]
  s="$x/usr/bin/roninos-session"
  # before the defaults are put, and only when somebody else has been there
  [ "$(grep -n 'libexec/roninos/look' "$s" | cut -d: -f1)" -lt "$(grep -n '^/usr/bin/roninos-session-setup' "$s" | cut -d: -f1)" ]
  grep -q 'roninos/look/owner" \]; then' "$s"
  grep -q 'timeout 10 .*/look.* roninos || ' "$s"
  e="$x/etc/xdg/plasma-workspace/env/roninos-colors.sh"
  grep -q 'timeout 10 /usr/libexec/roninos/look plasma .*|| :$' "$e"
  u="$x/usr/lib/systemd/user"
  [ "$(readlink "$u/gnome-session-pre.target.wants/roninos-look-gnome.service")" = ../roninos-look-gnome.service ]
  grep -qx 'ConditionUser=!@system' "$u/roninos-look-gnome.service"
  grep -qx 'Before=gnome-session-pre.target' "$u/roninos-look-gnome.service"
  grep -qx 'ExecStart=-/usr/libexec/roninos/look gnome' "$u/roninos-look-gnome.service"
  # a damaged note of whose look it is counts as none
  mkdir -p "$own"; echo '../x y' > "$own/owner"; look gnome
  [ "$(cat "$own/owner")" = gnome ]
  [ "$(ls "$own")" = "$(printf 'gnome\nowner\nroninos')" ] || [ "$(ls "$own")" = "$(printf 'owner\nroninos')" ]
  rm -r "$own"
  # settings that cannot be read are not taken for "nothing chosen"
  sets interface/icon-theme "'Mine'"; mkdir "$t/bin"; printf '#!/bin/sh\nexit 1\n' > "$t/bin/dconf"; chmod +x "$t/bin/dconf"
  run "${L[@]}" "PATH=$t/bin:$PATH" "$x/usr/libexec/roninos/look" plasma
  [ "$status" = 1 ]
  [ ! -e "$own/owner" ]
  [ "$(is interface/icon-theme)" = "'Mine'" ]
}
