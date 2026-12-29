#!/usr/bin/env bats
# RoninHub, the RoninOS store, updates and drivers app. Needs DEBS=<dir with built .debs>.

bats_require_minimum_version 1.5.0

# No RoninHub command may hold the machine: each one is stopped after five minutes.
roninhub() { timeout 300 /usr/bin/roninhub "$@"; }

setup_file() { [ -z "${DEBS:-}" ] || apt-get update -qq; }
setup() { [ -n "${DEBS:-}" ] || skip "set DEBS to a directory of built packages"; }

@test "roninhub installs with its minimal dependencies and starts headless" {
  apt-get install -y -qq "$(readlink -f "$DEBS"/roninhub_*_amd64.deb)" >/dev/null
  run roninhub --version
  [ "$status" -eq 0 ]; [[ "$output" == "roninhub "* ]]
  ! dpkg-deb -f "$DEBS"/roninhub_*_amd64.deb Depends | grep -q python || false
  # its UI is drawn in Inter: without the font every text falls back to a wider one and runs
  # under the buttons next to it
  dpkg-deb -f "$DEBS"/roninhub_*_amd64.deb Depends | grep -q 'fonts-inter'
  # most apps' icons are SVG files: without Qt's reader for them each is a letter
  dpkg-deb -f "$DEBS"/roninhub_*_amd64.deb Depends | grep -q 'qt6-svg-plugins'
  [ -f /usr/share/fonts/opentype/inter/Inter-Regular.otf ] || [ -f /usr/share/fonts/opentype/inter/Inter.ttc ] || ls /usr/share/fonts/*/inter/ | grep -qi '^inter'
  apt-get install -y -qq desktop-file-utils appstream python3 >/dev/null
  desktop-file-validate /usr/share/applications/org.roninos.Hub.desktop
  appstreamcli validate --no-net --pedantic /usr/share/metainfo/org.roninos.Hub.metainfo.xml
  [ -f /usr/share/icons/hicolor/scalable/apps/org.roninos.Hub.svg ]
  # the frame of the Hatter app icons (56 x 56 at 4,4 on a 64 canvas, corner radius 13) on a dark
  # grey tile, so it is the same size and shape as the icons next to it in the dock
  python3 tests/fixtures/svg-artwork-box.py /usr/share/icons/hicolor/scalable/apps/org.roninos.Hub.svg 0.04 0.87
  grep -q 'viewBox="0 0 64 64"' /usr/share/icons/hicolor/scalable/apps/org.roninos.Hub.svg
  grep -q '<path id="frame" d="M 17,4 L 47,4 C ' /usr/share/icons/hicolor/scalable/apps/org.roninos.Hub.svg
  # double-clicking a downloaded file opens it in RoninHub
  grep -qx 'Exec=roninhub %f' /usr/share/applications/org.roninos.Hub.desktop
  for m in application/vnd.debian.binary-package application/vnd.flatpak application/vnd.flatpak.ref application/vnd.appimage application/x-iso9660-appimage; do
    grep '^MimeType=' /usr/share/applications/org.roninos.Hub.desktop | grep -q "$m;"
  done
  dpkg-deb -f "$DEBS"/roninhub_*_amd64.deb Depends | grep -q libfuse2t64
  # the apps RoninOS preinstalls, which Library lets you keep or remove
  cmp packages/roninhub/data/removable-apps /usr/share/roninhub/removable-apps
  # the makers whose own .deb it installs, and their keys
  cmp packages/roninhub/data/vendor-apps.json /usr/share/roninhub/vendor-apps.json
  cmp packages/roninhub/data/extra-packages.json /usr/share/roninhub/extra-packages.json
  diff -r packages/roninhub/data/keys /usr/share/roninhub/keys
  dpkg-deb -f "$DEBS"/roninhub_*_amd64.deb Depends | grep -q squashfs-tools
}

# The welcome page can be drawn for the docs (the first open shows it; tst_ui checks the rest).
@test "a screenshot of the welcome page can be taken" {
  apt-get install -y -qq "$(readlink -f "$DEBS"/roninhub_*_amd64.deb)" >/dev/null
  H=$(mktemp -d)
  HOME=$H QT_QPA_PLATFORM=offscreen timeout 60 /usr/bin/roninhub --screenshot welcome "$H/welcome.png"
  [ -s "$H/welcome.png" ]
  # a screenshot never marks the welcome as seen
  [ ! -e "$H/.local/state/roninhub/welcome-seen" ]
}

# "About this System" reads the PC as the installed package does, with no Hyprland and no session here.
@test "a screenshot of the About this System page can be taken" {
  apt-get install -y -qq "$(readlink -f "$DEBS"/roninhub_*_amd64.deb)" >/dev/null
  H=$(mktemp -d)
  HOME=$H QT_QPA_PLATFORM=offscreen timeout 60 /usr/bin/roninhub --screenshot about "$H/about.png" 2>"$H/err"
  [ -s "$H/about.png" ]
  # a page RoninHub doesn't have draws an empty window: this one must not look like that
  HOME=$H QT_QPA_PLATFORM=offscreen timeout 60 /usr/bin/roninhub --screenshot nowhere "$H/nowhere.png"
  run cmp -s "$H/about.png" "$H/nowhere.png"
  [ "$status" -eq 1 ]
  run grep -E 'qrc:|\.qml:' "$H/err"
  [ "$status" -eq 1 ]
}

# A downloaded bundle often names no source for its runtime: RoninHub gets the runtime from the
# system's sources (Flathub; here the "test" remote) as for a store app, then installs the app
# for the user. Cleaning up unused runtimes afterwards must not take it away.
@test "a downloaded Flatpak bundle installs with its runtime from the system's remotes" {
  apt-get install -y -qq "$(readlink -f "$DEBS"/roninhub_*_amd64.deb)" >/dev/null
  apt-get install -y -qq flatpak ostree busybox-static >/dev/null
  R=$(mktemp -d); tests/fixtures/make-flatpak-repo.sh "$R" 1.0
  export FLATPAK_SYSTEM_DIR=$(mktemp -d) FLATPAK_USER_DIR=$(mktemp -d) XDG_CACHE_HOME=$(mktemp -d)
  export RONINHUB_FLATPAK_INSTALLATION=$FLATPAK_SYSTEM_DIR RONINHUB_FLATPAK_USER_INSTALLATION=$FLATPAK_USER_DIR
  export RONINHUB_APT_LISTS=$(mktemp -d) RONINHUB_DPKG_STATUS=/nonexistent
  flatpak --system remote-add --no-gpg-verify test "file://$R/repo"
  B=$(mktemp -d)/TestApp.flatpak
  flatpak build-bundle "$R/repo" "$B" org.roninos.TestApp master
  run roninhub --cli install-file "$B"
  echo "$output"
  [ "$status" -eq 0 ]
  flatpak --user list --app --columns=application | grep -q org.roninos.TestApp
  flatpak --system list --runtime --columns=application | grep -q org.roninos.TestPlatform
  flatpak --system uninstall -y --noninteractive --unused >/dev/null 2>&1 || true
  flatpak --system list --runtime --columns=application | grep -q org.roninos.TestPlatform
  # fetched only for the app: not pinned, so it goes when the app goes
  ! flatpak --system pin | grep -q TestPlatform || false
  run roninhub --cli remove org.roninos.TestApp flatpak
  [ "$status" -eq 0 ]
  ! flatpak --system list --runtime --columns=application | grep -q org.roninos.TestPlatform || false
}

# A user Flatpak installation in a temporary directory with a local test remote.
flatpak_setup() {
  apt-get install -y -qq flatpak ostree busybox-static >/dev/null
  R=$(mktemp -d); tests/fixtures/make-flatpak-repo.sh "$R" 1.0
  export FLATPAK_USER_DIR=$(mktemp -d) XDG_CACHE_HOME=$(mktemp -d)
  export RONINHUB_FLATPAK_INSTALLATION=$FLATPAK_USER_DIR RONINHUB_APT_LISTS=$(mktemp -d) RONINHUB_DPKG_STATUS=/nonexistent
  flatpak --user remote-add --no-gpg-verify test "file://$R/repo"
  flatpak --user update --appstream >/dev/null 2>&1
}

@test "a Flatpak app is found, installs, updates and is removed" {
  apt-get install -y -qq "$(readlink -f "$DEBS"/roninhub_*_amd64.deb)" >/dev/null
  flatpak_setup
  run roninhub --cli search "test app"
  [ "$status" -eq 0 ]; [[ "$output" == *"org.roninos.TestApp"*"Test App"*"flatpak"* ]]
  run roninhub --cli install org.roninos.TestApp
  [ "$status" -eq 0 ]
  roninhub --cli installed | grep -qP '^org.roninos.TestApp\tflatpak\t1.0$'
  tests/fixtures/make-flatpak-repo.sh "$R" 1.1
  flatpak --user update --appstream >/dev/null 2>&1
  roninhub --cli updates | grep -q '^org.roninos.TestApp'
  run roninhub --cli update-all
  [ "$status" -eq 0 ]
  roninhub --cli installed | grep -qP '^org.roninos.TestApp\tflatpak\t1.1$'
  run roninhub --cli remove org.roninos.TestApp
  [ "$status" -eq 0 ]
  ! roninhub --cli installed | grep -q TestApp || false
}

# Removing an app also removes the runtimes nothing uses any more: they are gigabytes.
@test "removing the last app that uses a runtime removes the runtime too" {
  apt-get install -y -qq "$(readlink -f "$DEBS"/roninhub_*_amd64.deb)" >/dev/null
  flatpak_setup
  roninhub --cli install org.roninos.TestApp
  flatpak --user list --runtime --columns=application | grep -q org.roninos.TestPlatform
  run roninhub --cli remove org.roninos.TestApp
  [ "$status" -eq 0 ]
  run flatpak --user list --runtime --columns=application
  [[ "$output" != *org.roninos.TestPlatform* ]]
}

# Flatpak takes the add-ons away with the app and then looks for them again: that is no failure, and what
# follows the removal (the runtimes, the app's own files) still happens.
@test "an app with an add-on is removed with it, and its runtime too" {
  apt-get install -y -qq "$(readlink -f "$DEBS"/roninhub_*_amd64.deb)" >/dev/null
  export ADDON=1
  flatpak_setup
  roninhub --cli install org.roninos.TestApp
  flatpak --user install -y --noninteractive test org.roninos.TestApp.Plugin.extra >/dev/null
  flatpak --user list --columns=application | grep -qx org.roninos.TestApp.Plugin.extra
  run roninhub --cli remove org.roninos.TestApp
  echo "$output"
  [ "$status" -eq 0 ]
  run flatpak --user list --columns=application
  echo "$output"
  [[ "$output" != *org.roninos.Test* ]]
}

# Review 25 Dec: the timer's check is a process of its own. It read what a cancelled install left to clear and could
# clear it under an app the window was installing. The check lives past the 20 seconds the clearing waits here, with
# a fwupd that takes its time.
@test "the timer's check never clears what a cancelled install left; the window does" {
  apt-get install -y -qq "$(readlink -f "$DEBS"/roninhub_*_amd64.deb)" dbus-daemon >/dev/null
  flatpak_setup
  roninhub --cli install org.roninos.TestApp
  flatpak --user uninstall -y --noninteractive org.roninos.TestApp >/dev/null
  runtimes() { flatpak --user list --runtime --columns=application | grep -c '^org.roninos.Test' || true; }
  [ "$(runtimes)" -gt 0 ]
  export XDG_STATE_HOME=$(mktemp -d)
  mkdir -p "$XDG_STATE_HOME/roninhub" "$R/bin"; echo 1000 > "$XDG_STATE_HOME/roninhub/sweep"
  printf '#!/bin/sh\nsleep 15\necho "{\\"Devices\\":[]}"\n' > "$R/bin/fwupdmgr"; chmod 755 "$R/bin/fwupdmgr"
  start=$SECONDS
  PATH=$R/bin:$PATH RONINHUB_CHECK_LINGER=0 timeout 120 roninhub --cli check || true
  echo "the check took $((SECONDS - start)) s"; [ $((SECONDS - start)) -ge 25 ]
  [ "$(runtimes)" -gt 0 ]
  [ "$(cat "$XDG_STATE_HOME/roninhub/sweep")" = 1000 ]
  # the window, opened again, does clear it
  QT_QPA_PLATFORM=offscreen timeout 60 dbus-run-session -- roninhub >/dev/null 2>&1 3>&- &
  for _ in $(seq 50); do [ "$(runtimes)" -gt 0 ] || break; sleep 1; done
  [ "$(runtimes)" -eq 0 ]
  kill_matching '^roninhub'
}

# An app installed from a file or another source isn't in the catalogue; it still removes.
@test "a Flatpak app the catalogue doesn't know removes from the command line" {
  apt-get install -y -qq "$(readlink -f "$DEBS"/roninhub_*_amd64.deb)" >/dev/null
  apt-get install -y -qq flatpak ostree busybox-static >/dev/null
  R=$(mktemp -d); tests/fixtures/make-flatpak-repo.sh "$R" 1.0
  export FLATPAK_USER_DIR=$(mktemp -d) XDG_CACHE_HOME=$(mktemp -d)
  export RONINHUB_FLATPAK_INSTALLATION=$FLATPAK_USER_DIR RONINHUB_APT_LISTS=$(mktemp -d) RONINHUB_DPKG_STATUS=/nonexistent
  flatpak --user remote-add --no-gpg-verify test "file://$R/repo"
  flatpak --user install -y --noninteractive test org.roninos.TestApp >/dev/null 2>&1
  run roninhub --cli remove org.roninos.TestApp flatpak
  [ "$status" -eq 0 ]
  ! flatpak --user list --app --columns=application | grep -q TestApp || false
}

@test "installing while the internet is unreachable fails with a plain message" {
  apt-get install -y -qq "$(readlink -f "$DEBS"/roninhub_*_amd64.deb)" >/dev/null
  flatpak_setup
  flatpak --user remote-modify --url=http://127.0.0.1:9/repo test
  run --separate-stderr roninhub --cli install org.roninos.TestApp
  [ "$status" -eq 1 ]
  [[ "$stderr" == "Couldn't download Test App. Check your internet connection." ]]
}

@test "an app that is not in the store cannot be installed" {
  apt-get install -y -qq "$(readlink -f "$DEBS"/roninhub_*_amd64.deb)" >/dev/null
  flatpak_setup
  run --separate-stderr roninhub --cli install org.example.Nothing
  [ "$status" -eq 1 ]; [[ "$stderr" == "No app called org.example.Nothing in the store." ]]
}

@test "the CLI prints only its own message when the locale is not UTF-8" {
  apt-get install -y -qq "$(readlink -f "$DEBS"/roninhub_*_amd64.deb)" >/dev/null
  flatpak_setup
  run --separate-stderr env -u LC_ALL -u LC_CTYPE LANG=C roninhub --cli install org.example.Nothing
  [ "$status" -eq 1 ]; [[ "$stderr" == "No app called org.example.Nothing in the store." ]]
  run --separate-stderr env -u LANG LC_ALL=C roninhub --cli install org.example.Nothing
  [ "$status" -eq 1 ]; [[ "$stderr" != *"locale"* ]]
}

# The user's own Flatpak installation, where downloaded Flatpak files go; the bundled app's
# runtime comes from the "system" one flatpak_setup made.
user_flatpak() {
  export RONINHUB_FLATPAK_USER_INSTALLATION=$(mktemp -d)
  flatpak --user install -y --noninteractive test org.roninos.TestPlatform >/dev/null 2>&1
}
in_user() { FLATPAK_USER_DIR=$RONINHUB_FLATPAK_USER_INSTALLATION flatpak --user "$@"; }

# A made-up dms, the command RoninHub asks whether the RoninOS shell is running: "answers", or "silent" (not running).
desktop_with_shell() {
  SHELL_BIN=$(mktemp -d)
  printf '#!/bin/sh\n[ "$*" = "ipc call theme getMode" ] && [ %s = answers ] && echo dark\n' "$1" > "$SHELL_BIN/dms"
  chmod +x "$SHELL_BIN/dms"
}

@test "roninhub --page opens a page, in the window already open when there is one" {
  apt-get install -y -qq "$(readlink -f "$DEBS"/roninhub_*_amd64.deb)" dbus-daemon >/dev/null
  flatpak_setup
  desktop_with_shell answers
  XDG_CURRENT_DESKTOP=Hyprland PATH=$SHELL_BIN:$PATH dbus-run-session -- bash -c '
    set -e
    export QT_QPA_PLATFORM=offscreen
    count() { pgrep -xc roninhub || true; }
    page() { busctl --user get-property org.roninos.Hub /org/roninos/Hub org.roninos.Hub Page; }
    /usr/bin/roninhub --page updates & first=$!
    trap "kill $first 2>/dev/null || true" EXIT  # a failed check must not leave the window running
    for _ in $(seq 100); do page >/dev/null 2>&1 && break; sleep 0.1; done
    [ "$(page)" = "s \"updates\"" ]
    busctl --user set-property org.roninos.Hub /org/roninos/Hub org.roninos.Hub Page s library
    [ "$(page)" = "s \"library\"" ]
    # a second launch hands its page to the open window and exits
    timeout 20 /usr/bin/roninhub --page updates
    [ "$(page)" = "s \"updates\"" ]
    [ "$(count)" = 1 ]
    # pages that do not exist are ignored
    timeout 20 /usr/bin/roninhub --page nowhere
    [ "$(page)" = "s \"updates\"" ]
    # the others open too: in the RoninOS desktop, all of them
    for p in extras desktop drivers disks settings about; do
      timeout 20 /usr/bin/roninhub --page $p
      [ "$(page)" = "s \"$p\"" ]
    done
    # a double-clicked .deb goes to that window too
    deb=$(readlink -f "$DEBS"/roninhub_*_amd64.deb)
    timeout 20 /usr/bin/roninhub "$deb"
    [ "$(page)" = "s \"file\"" ]
    [ "$(count)" = 1 ]
    kill $first; wait $first || true
  '
}

# Desktop and Plugins & Themes change the RoninOS shell: with another desktop, or without that shell, Discover opens.
@test "roninhub --page desktop opens Discover outside the RoninOS desktop, or without its shell" {
  apt-get install -y -qq "$(readlink -f "$DEBS"/roninhub_*_amd64.deb)" dbus-daemon >/dev/null
  flatpak_setup
  for where in "KDE answers" "Hyprland silent"; do
    echo "in $where"
    desktop_with_shell "${where#* }"
    XDG_CURRENT_DESKTOP=${where% *} PATH=$SHELL_BIN:$PATH dbus-run-session -- bash -c '
      set -e
      export QT_QPA_PLATFORM=offscreen
      page() { busctl --user get-property org.roninos.Hub /org/roninos/Hub org.roninos.Hub Page; }
      /usr/bin/roninhub --page desktop & first=$!
      trap "kill $first 2>/dev/null || true" EXIT
      for _ in $(seq 100); do page >/dev/null 2>&1 && break; sleep 0.1; done
      [ "$(page)" = "s \"discover\"" ]
      for p in desktop extras; do
        timeout 20 /usr/bin/roninhub --page library
        [ "$(page)" = "s \"library\"" ]
        timeout 20 /usr/bin/roninhub --page $p
        [ "$(page)" = "s \"discover\"" ]
      done
      kill $first; wait $first || true
    '
  done
}

@test "a Flatpak bundle shows its permissions, installs for the user and is removed" {
  apt-get install -y -qq "$(readlink -f "$DEBS"/roninhub_*_amd64.deb)" >/dev/null
  flatpak_setup; user_flatpak
  flatpak build-bundle "$R/repo" "$R/testapp.flatpak" org.roninos.TestApp master
  run roninhub --cli file-info "$R/testapp.flatpak"
  [ "$status" -eq 0 ]
  [[ "$output" == *"name: Test App"* ]]; [[ "$output" == *"type: Flatpak"* ]]; [[ "$output" == *"version: 1.0"* ]]
  [[ "$output" == *"permission: Use the internet"* ]]
  [[ "$output" == *"permission: Play and record sound"* ]]
  [[ "$output" == *"permission: Read and change your Downloads folder"* ]]
  [[ "$output" == *"warning: This app doesn't come from RoninOS. Only install apps from sites you trust."* ]]
  [[ "$output" != *"adds its own app source"* ]]; [[ "$output" != *"note:"* ]]
  run roninhub --cli install-file "$R/testapp.flatpak"
  [ "$status" -eq 0 ]
  in_user list --app | grep -q org.roninos.TestApp
  ! flatpak --user list --app | grep -q org.roninos.TestApp || false     # nothing system-wide
  roninhub --cli installed | grep -qP '^org.roninos.TestApp\tflatpak\t1.0$'
  # it didn't say where it comes from: no updates through RoninHub
  roninhub --cli library | grep -qP "^org.roninos.TestApp\t.*\tUpdates from the developer's website$"
  run roninhub --cli remove org.roninos.TestApp
  [ "$status" -eq 0 ]
  ! in_user list --app | grep -q org.roninos.TestApp || false
}

@test "a Flatpak bundle that says where it comes from updates from there" {
  apt-get install -y -qq "$(readlink -f "$DEBS"/roninhub_*_amd64.deb)" >/dev/null
  flatpak_setup; user_flatpak
  flatpak build-bundle --repo-url="file://$R/repo" "$R/repo" "$R/testapp.flatpak" org.roninos.TestApp master
  run roninhub --cli install-file "$R/testapp.flatpak"
  [ "$status" -eq 0 ]
  ! roninhub --cli library | grep -q "developer's website" || false
  tests/fixtures/make-flatpak-repo.sh "$R" 1.1
  roninhub --cli updates | grep -q '^org.roninos.TestApp'
  run roninhub --cli update-all
  [ "$status" -eq 0 ]
  roninhub --cli installed | grep -qP '^org.roninos.TestApp\tflatpak\t1.1$'
}

@test "a .flatpakref from a new source warns, installs and is removed" {
  apt-get install -y -qq "$(readlink -f "$DEBS"/roninhub_*_amd64.deb)" python3 >/dev/null
  flatpak_setup; user_flatpak
  # the same repo on a URL no installation knows yet
  (cd "$R" && exec python3 -m http.server 8767 >/dev/null 2>&1 3>&-) & HTTP=$!
  sleep 1
  printf '[Flatpak Ref]\nName=org.roninos.TestApp\nBranch=master\nUrl=http://127.0.0.1:8767/repo/\nTitle=Test App\nIsRuntime=false\nSuggestRemoteName=testapp-origin\n' > "$R/testapp.flatpakref"
  run roninhub --cli file-info "$R/testapp.flatpakref"
  [ "$status" -eq 0 ]
  [[ "$output" == *"name: Test App"* ]]; [[ "$output" == *"type: Flatpak"* ]]; [[ "$output" == *"publisher: 127.0.0.1"* ]]
  [[ "$output" == *"permission: Use the internet"* ]]
  [[ "$output" == *"warning: It also adds its own app source, so it will get updates from there."* ]]
  run roninhub --cli install-file "$R/testapp.flatpakref"
  [ "$status" -eq 0 ]
  in_user list --app | grep -q org.roninos.TestApp
  in_user remotes | grep -q testapp-origin                  # the new source is the user's only
  ! flatpak --user remotes | grep -q testapp-origin || false
  # the source it added updates it like a store app
  tests/fixtures/make-flatpak-repo.sh "$R" 1.1
  roninhub --cli updates | grep -q '^org.roninos.TestApp'
  run roninhub --cli update-all
  kill $HTTP
  [ "$status" -eq 0 ]
  roninhub --cli installed | grep -qP '^org.roninos.TestApp\tflatpak\t1.1$'
  run roninhub --cli remove org.roninos.TestApp
  [ "$status" -eq 0 ]
  ! in_user list --app | grep -q org.roninos.TestApp || false
}

@test "a .flatpakref fails plainly offline" {
  apt-get install -y -qq "$(readlink -f "$DEBS"/roninhub_*_amd64.deb)" >/dev/null
  flatpak_setup; user_flatpak
  printf '[Flatpak Ref]\nName=org.roninos.TestApp\nBranch=master\nUrl=http://127.0.0.1:9/repo/\nTitle=Test App\n' > "$R/offline.flatpakref"
  run roninhub --cli file-info "$R/offline.flatpakref"
  [ "$status" -eq 1 ]; [[ "$output" == *"Couldn't reach this app's source. Check your internet connection."* ]]
  run roninhub --cli install-file "$R/offline.flatpakref"
  [ "$status" -eq 1 ]; [[ "$output" == "Couldn't reach this app's source. Check your internet connection." ]]
  ! in_user list --app | grep -q org.roninos.TestApp || false
}

# An empty home for AppImage tests.
appimage_home() {
  apt-get install -y -qq "$(readlink -f "$DEBS"/roninhub_*_amd64.deb)" desktop-file-utils >/dev/null
  export HOME=$(mktemp -d) XDG_CACHE_HOME= XDG_DATA_HOME= RONINHUB_FLATPAK_INSTALLATION=$(mktemp -d) RONINHUB_FLATPAK_USER_INSTALLATION=$(mktemp -d)
  mkdir -p "$HOME/Downloads"; rm -f /tmp/appimage-ran
}

@test "an AppImage is added to my apps without running it and removed" {
  appimage_home
  f="$HOME/Downloads/Cool App-2.1-x86_64.AppImage"
  tests/fixtures/make-appimage.sh "$f"
  run roninhub --cli file-info "$f"
  [ "$status" -eq 0 ]
  [[ "$output" == *"name: Cool App"* ]]; [[ "$output" == *"type: AppImage"* ]]; [[ "$output" == *"version: 2.1"* ]]
  [[ "$output" == *"warning: AppImages aren't sandboxed: it can read and change all your files."* ]]
  icon=$(echo "$output" | sed -n 's/^icon: //p'); [ -f "$icon" ]
  run roninhub --cli install-file "$f"
  [ "$status" -eq 0 ]
  a="$HOME/Applications/Cool-App-2.1-x86_64.AppImage"
  [ -x "$a" ]; [ ! -e "$f" ]                                   # moved, executable
  l="$HOME/.local/share/applications/roninhub-appimage-Cool-App-2.1-x86_64.desktop"
  desktop-file-validate "$l"
  grep -qx "Exec=\"$a\" %U" "$l"
  grep -qx "Icon=$HOME/.local/share/roninhub/appimages/Cool-App-2.1-x86_64.png" "$l"
  [ -f "$HOME/.local/share/roninhub/appimages/Cool-App-2.1-x86_64.png" ]
  ! grep -q MimeType "$l" || false
  roninhub --cli installed | grep -qP '^Cool-App-2.1-x86_64\tappimage\t2.1$'
  [ ! -e /tmp/appimage-ran ]                                   # read, never run
  run roninhub --cli remove Cool-App-2.1-x86_64 appimage
  [ "$status" -eq 0 ]
  [ ! -e "$a" ]; [ ! -e "$l" ]; [ ! -e "$HOME/.local/share/roninhub/appimages/Cool-App-2.1-x86_64.png" ]
  ! roninhub --cli installed | grep -q Cool-App || false
}

# appimage_site <dir>: Cool App 2.1 in ~/Applications that says it updates from <dir> over
# http://127.0.0.1:8770 (a server that answers Range requests and logs what it sent), and
# 2.2 published there with its .zsync file.
appimage_site() {
  apt-get install -y -qq zsync binutils python3 >/dev/null
  site=$1; mkdir -p "$site"; : > "$WORKLOG"
  info="zsync|http://127.0.0.1:8770/Cool-latest.AppImage.zsync"
  tests/fixtures/make-appimage.sh "$HOME/Downloads/Cool.AppImage" --update-info "$info"
  roninhub --cli install-file "$HOME/Downloads/Cool.AppImage" >/dev/null
  tests/fixtures/make-appimage.sh "$site/Cool-latest.AppImage" --version 2.2 --update-info "$info"
  (cd "$site" && zsyncmake -u Cool-latest.AppImage Cool-latest.AppImage >/dev/null)
  (exec python3 tests/fixtures/range-http.py "$site" 8770 "$WORKLOG" >/dev/null 2>&1 3>&-) & echo $! > "$site.pid"
  sleep 1
}

@test "an AppImage with update information is updated with zsync and verified" {
  appimage_home; WORKLOG=$(mktemp); appimage_site "$(mktemp -d)/site"
  a="$HOME/Applications/Cool.AppImage"
  roninhub --cli library | grep -qP '^Cool\t.*\tIn your Applications folder$'
  roninhub --cli updates | grep -qP '^Cool\tappimage\tApp update · AppImage$'
  run roninhub --cli update-all
  kill "$(cat "$site.pid")"
  [ "$status" -eq 0 ]
  cmp "$a" "$site/Cool-latest.AppImage"                       # exactly the new file
  [ -x "$a" ]
  roninhub --cli installed | grep -qP '^Cool\tappimage\t2.2$'   # its launcher says 2.2 now
  grep -qx 'X-AppImage-Version=2.2' "$HOME/.local/share/applications/roninhub-appimage-Cool.desktop"
  # only the parts that changed came over the network
  sent=$(awk '$1 ~ /AppImage$/ {s += $2} END {print s+0}' "$WORKLOG")
  [ "$sent" -gt 0 ]; [ "$sent" -lt $(( $(stat -c %s "$a") / 2 )) ]
  [ "$(ls -A "$HOME/Applications")" = Cool.AppImage ]
  [ ! -e /tmp/appimage-ran ]
}

@test "an AppImage update that doesn't match its checksum keeps the old file" {
  appimage_home; WORKLOG=$(mktemp); appimage_site "$(mktemp -d)/site"
  a="$HOME/Applications/Cool.AppImage"; before=$(sha1sum < "$a")
  # every 4 KiB of the published file changes after its .zsync was made: whatever comes over the
  # network, the result can't match the published checksum
  python3 -c 'import sys
p = sys.argv[1]; b = bytearray(open(p, "rb").read())
for i in range(0, len(b), 4096): b[i] ^= 0xff
open(p, "wb").write(b)' "$site/Cool-latest.AppImage"
  run --separate-stderr roninhub --cli update-all
  kill "$(cat "$site.pid")"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"Couldn't update Cool App: the download didn't match what its developer published."* ]]
  [ "$(sha1sum < "$a")" = "$before" ]; [ -x "$a" ]
  [ "$(ls -A "$HOME/Applications")" = Cool.AppImage ]
}

@test "AppImages without update information update from the developer's website" {
  appimage_home
  tests/fixtures/make-appimage.sh "$HOME/Downloads/Plain.AppImage"
  roninhub --cli install-file "$HOME/Downloads/Plain.AppImage" >/dev/null
  roninhub --cli library | grep -qP "^Plain\t.*\tUpdates from the developer's website$"
  ! roninhub --cli updates | grep -q Plain || false
}

@test "a small AppImage that unpacks to far more is refused, never unpacked" {
  # audit 2026-12-13/15: every launcher under 8 MiB was taken out, with no limit on them all together
  appimage_home
  tests/fixtures/make-appimage.sh "$HOME/Downloads/Bomb.AppImage" --bomb
  [ "$(stat -c %s "$HOME/Downloads/Bomb.AppImage")" -lt 4194304 ]
  run --separate-stderr roninhub --cli install-file "$HOME/Downloads/Bomb.AppImage"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"This AppImage is damaged or isn't an AppImage."* ]]
  [ -z "$(ls -A "$HOME/Applications" 2>/dev/null)" ]
}

@test "an AppImage that spreads far more over several steps is refused too" {
  # audit 2026-12-15: the limit held for each step (launchers, then the icon, then links), not for
  # one look inside the file as a whole
  appimage_home
  tests/fixtures/make-appimage.sh "$HOME/Downloads/Split.AppImage" --split-bomb
  [ "$(stat -c %s "$HOME/Downloads/Split.AppImage")" -lt 4194304 ]
  run --separate-stderr roninhub --cli install-file "$HOME/Downloads/Split.AppImage"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"This AppImage is damaged or isn't an AppImage."* ]]
  [ -z "$(ls -A "$HOME/Applications" 2>/dev/null)" ]
}

@test "a file that is not an AppImage is refused plainly" {
  appimage_home
  echo "not an app" > "$HOME/Downloads/fake.AppImage"
  run roninhub --cli file-info "$HOME/Downloads/fake.AppImage"
  [ "$status" -eq 1 ]; [[ "$output" == *"This AppImage is damaged or isn't an AppImage."* ]]
  tests/fixtures/make-appimage.sh "$HOME/Downloads/empty.AppImage" --no-squashfs
  run roninhub --cli install-file "$HOME/Downloads/empty.AppImage"
  [ "$status" -eq 1 ]; [[ "$output" == "This AppImage is damaged or isn't an AppImage." ]]
  tests/fixtures/make-appimage.sh "$HOME/Downloads/old.AppImage" --type1
  run roninhub --cli file-info "$HOME/Downloads/old.AppImage"
  [ "$status" -eq 1 ]; [[ "$output" == *"This is an older kind of AppImage that RoninHub can't add."* ]]
  [ ! -d "$HOME/Applications" ] || [ -z "$(ls -A "$HOME/Applications")" ]
}

# A system bus with polkitd, RoninHub installed, and a signed local RoninOS batch holding app-dummy.
helper_setup() {
  apt-get install -y -qq "$(readlink -f "$DEBS"/roninhub_*_amd64.deb)" dbus-daemon polkitd gnupg python3 >/dev/null
  WORK=$(mktemp -d); export GNUPGHOME=$(mktemp -d)
  gpg --batch --quiet --pinentry-mode loopback --passphrase '' --quick-gen-key "RoninOS Test Key" ed25519 sign 1d
  export APT_SIGNING_KEY=$(gpg --batch --armor --export-secret-keys)
  gpg --batch --export > "$WORK/key.pgp"; chmod 755 "$WORK"; chmod 644 "$WORK/key.pgp"
  # the test batch's key stands for RoninOS's: what RoninHub trusts as RoninOS's sources
  install -D -m 644 "$WORK/key.pgp" /usr/share/keyrings/roninos-archive-keyring.pgp
  tools/build-package.sh tests/fixtures/app-dummy --out "$WORK/debs" >/dev/null
  SITE=$WORK/site; mkdir -p "$SITE"
  APT_PUBLISH="local:$SITE" tools/publish-apt.sh "$WORK/debs" batch-20261208-1 >/dev/null
  # background servers must not hold bats' fd 3, or bats waits for them forever
  (cd "$SITE" && exec python3 -m http.server 8766 >/dev/null 2>&1 3>&-) & echo $! > "$WORK/http.pid"
  echo "deb [signed-by=$WORK/key.pgp] http://127.0.0.1:8766/latest/ ./" > /etc/apt/sources.list.d/roninos-test.list
  mkdir -p /run/dbus; rm -f /run/dbus/pid; dbus-daemon --system --fork 3>&-
  /usr/lib/polkit-1/polkitd --no-debug >/dev/null 2>&1 3>&- & echo $! > "$WORK/polkitd.pid"
  HELPER_UP=1
  sleep 1
  id tester >/dev/null 2>&1 || useradd -m tester
}
# kill_matching <text>: the container has no pkill.
kill_matching() {
  for p in /proc/[0-9]*; do
    [ "${p#/proc/}" != $$ ] && tr '\0' ' ' < "$p/cmdline" 2>/dev/null | grep -q -- "$1" && kill "${p#/proc/}" 2>/dev/null
  done
  return 0
}
helper_teardown() {
  [ -n "${HELPER_UP:-}" ] || return 0
  kill "$(cat "$WORK/http.pid")" "$(cat "$WORK/polkitd.pid")" 2>/dev/null || true
  kill_matching /usr/libexec/roninhub-helper; kill "$(cat /run/dbus/pid)" 2>/dev/null || true
  # a helper stopped mid-job can leave apt running; the next test needs its lock
  for _ in $(seq 60); do kill_matching /usr/bin/apt-get; ls /proc/[0-9]*/exe -l 2>/dev/null | grep -q 'apt-get$' || break; sleep 1; done
  for f in "$WORK"/*.pid; do kill "$(cat "$f")" 2>/dev/null || true; done
  rm -f /etc/apt/sources.list.d/roninos-test.list /etc/apt/sources.list.d/bad.list /etc/apt/sources.list.d/other.list /etc/apt/sources.list.d/theirs.list /etc/apt/sources.list.d/fake.list /run/dbus/pid
  dpkg --purge --force-hold roninos-desktop thirdparty-app ext-app app-dummy chain-app chain-lib chain-extra breaker solo-tool maker-app maker-two maker-cli maker-key >/dev/null 2>&1 || true
  # what the makers' tests leave: a source with no server fails every check after it
  rm -f $(grep -l 'http://127.0.0.4' /etc/apt/sources.list.d/* 2>/dev/null) /etc/apt/preferences.d/roninhub-* /usr/share/keyrings/mine.* /usr/share/keyrings/maker-*
  rm -f /etc/apt/sources.list.d/ext-app.list /etc/apt/keyrings/other.pgp
  rm -f /etc/apt/apt.conf.d/99loose /usr/share/roninhub/keys/maker.pgp
  cp packages/roninhub/data/vendor-apps.json /usr/share/roninhub/vendor-apps.json
  rm -rf /var/lib/roninhub /var/lib/apt/lists/127.0.0.*
  HELPER_UP=
}
# runs after every test, failed or not, so one failure cannot poison the next
teardown() {
  chmod 1777 /tmp
  [ -z "${site:-}" ] || { kill "$(cat "$site.pid" 2>/dev/null)" 2>/dev/null || true; site=; }
  rm -f /etc/polkit-1/rules.d/10-test-at-the-computer.rules
  helper_teardown
}
hub() { busctl --system call org.roninos.Hub1 /org/roninos/Hub1 org.roninos.Hub1 "$@"; }
# wait_job <job id>: prints "true <message>" or "false <message>" when the job ends.
wait_job() {
  for _ in $(seq 120); do
    r=$(busctl --system call org.roninos.Hub1 /org/roninos/Hub1 org.roninos.Hub1 JobStatus s "$1")
    case $r in "bbs true "*)
      r=${r#bbs true }
      # busctl quotes a message with an apostrophe in it: false "Couldn\'t ..."
      case $r in *' "'*'"') r="${r%% *} $(printf '%s' "${r#* \"}" | sed -e 's/"$//' -e "s/\\\\'/'/g")" ;; esac
      echo "$r"; return 0 ;; esac
    sleep 1
  done
  echo timeout; return 1
}
jobid() { sed -E 's/^s "(.*)"$/\1/'; }

# A plugin of the desktop brings the programs it needs: only those on RoninHub's own list.
@test "the helper installs a program a plugin needs, and nothing that isn't on the list" {
  helper_setup
  apt-get update -qq
  apt-get remove -y -qq socat >/dev/null 2>&1 || true
  grep -q '"package": "socat"' /usr/share/roninhub/extra-packages.json
  j=$(hub InstallDeb s socat | jobid); [[ $(wait_job "$j") == "true "* ]]
  dpkg -s socat | grep -q '^Status: install ok installed'
  # out again, as RoninHub brought it; the same one installed by the person stays (owner 23 Dec)
  j=$(hub RemoveDeb s socat | jobid); [[ $(wait_job "$j") == "true "* ]]
  ! dpkg -s socat 2>/dev/null | grep -q 'install ok installed' || false
  apt-get install -y -qq socat >/dev/null
  run hub RemoveDeb s socat
  echo "$output"; [ "$status" -ne 0 ]; [[ "$output" == *"RoninHub didn't install socat, so it stays."* ]]
  # also when a plugin that needs it comes later: there is nothing to install, so nothing is written down
  run hub InstallDeb s socat
  [ "$status" -ne 0 ]
  run hub RemoveDeb s socat
  [ "$status" -ne 0 ]
  dpkg -s socat | grep -q '^Status: install ok installed'
  # brought by RoninHub, taken out and put back in a terminal with its helper not running: the person's now
  apt-get remove -y -qq socat >/dev/null
  j=$(hub InstallDeb s socat | jobid); [[ $(wait_job "$j") == "true "* ]]
  note=/var/lib/roninhub/added/socat
  [ "$(cat "$note")" = socat ]
  kill_matching /usr/libexec/roninhub-helper; sleep 1
  apt-get install -y -qq --reinstall socat >/dev/null   # never out: still the one RoninHub brought
  [ "$(cat "$note")" = socat ]
  printf 'socat\nsocat:i386\n' > "$note"                # half of it out: only that half is forgotten
  apt-get install -y -qq --reinstall socat >/dev/null
  [ "$(cat "$note")" = socat ]
  apt-get remove -y -qq socat >/dev/null
  [ ! -e "$note" ]
  apt-get install -y -qq socat >/dev/null
  run hub RemoveDeb s socat
  echo "$output"; [ "$status" -ne 0 ]; [[ "$output" == *"RoninHub didn't install socat, so it stays."* ]]
  dpkg -s socat | grep -q '^Status: install ok installed'
  # the same with dpkg alone, and its failing never makes apt fail
  echo socat > "$note"; dpkg -r socat >/dev/null
  [ ! -e "$note" ]
  mv /usr/libexec/roninhub-forget-removed "$WORK/kept"
  printf '#!/bin/sh\nexit 1\n' > /usr/libexec/roninhub-forget-removed; chmod 755 /usr/libexec/roninhub-forget-removed
  run apt-get install -y -qq socat
  mv "$WORK/kept" /usr/libexec/roninhub-forget-removed
  [ "$status" -eq 0 ]
  ! grep -q cowsay /usr/share/roninhub/extra-packages.json || false
  run hub InstallDeb s cowsay
  [ "$status" -ne 0 ]
  ! dpkg -s cowsay 2>/dev/null | grep -q 'install ok installed' || false
  # on the list, but it would take a program away: refused by name
  chain_deb "$WORK/debs" solo-tool 1.0; chain_deb "$WORK/debs" wtype 99.0 "" "Conflicts: solo-tool"
  APT_PUBLISH="local:$SITE" tools/publish-apt.sh "$WORK/debs" batch-20261223-9 >/dev/null
  j=$(hub Refresh | jobid); [[ $(wait_job "$j") == "true "* ]]
  apt-get install -y -qq solo-tool >/dev/null
  run hub InstallDeb s wtype
  [ "$status" -ne 0 ]; [[ "$output" == *"Installing wtype would remove solo-tool"* ]]
  dpkg -s solo-tool | grep -q '^Status: install ok installed'
  # every one of them is a package Debian has
  python3 -c 'import json; print("\n".join(p["package"] for p in json.load(open("/usr/share/roninhub/extra-packages.json"))["plugins"]))' > "$WORK/needs"
  apt-cache pkgnames | sort > "$WORK/names"
  missing=$(comm -23 <(sort "$WORK/needs") "$WORK/names"); echo "not in Debian: $missing"; [ -z "$missing" ]
  helper_teardown
}

# What goes with Steam's .deb (gamescope, vkBasalt), with real apt: the 64 and 32-bit ones in one go, never
# from a source a .deb added, and only what RoninHub installed goes out again.
@test "a Steam add-on comes from RoninOS or Debian alone, and goes out as it came" {
  helper_setup
  dpkg --print-foreign-architectures | grep -qx i386 || { dpkg --add-architecture i386; added_i386=1; }
  for a in amd64 i386; do
    chain_deb "$WORK/debs" vkbasalt 90.0
    d=$(mktemp -d); dpkg-deb -R "$WORK/debs/vkbasalt_90.0_all.deb" "$d"; rm "$WORK/debs/vkbasalt_90.0_all.deb"
    sed -i "s/^Architecture: .*/Architecture: $a\nMulti-Arch: same/" "$d/DEBIAN/control"
    dpkg-deb --root-owner-group -b "$d" "$WORK/debs/vkbasalt_90.0_$a.deb" >/dev/null; rm -rf "$d"
  done
  chain_deb "$WORK/debs" gamescope 90.0
  APT_PUBLISH="local:$SITE" tools/publish-apt.sh "$WORK/debs" batch-20261223-8 >/dev/null
  # a source a .deb added has newer ones, and says it is RoninOS
  other=$(mktemp -d); mkdir -p "$WORK/theirs-debs" "$WORK/theirs"
  GNUPGHOME=$other gpg --batch --quiet --pinentry-mode loopback --passphrase '' --quick-gen-key "Someone Else" ed25519 sign 1d
  GNUPGHOME=$other gpg --batch --export > "$WORK/other.pgp"; chmod 644 "$WORK/other.pgp"
  chain_deb "$WORK/theirs-debs" gamescope 99.0; chain_deb "$WORK/theirs-debs" vkbasalt 99.0
  APT_SIGNING_KEY=$(GNUPGHOME=$other gpg --batch --armor --export-secret-keys) APT_PUBLISH="local:$WORK/theirs" tools/publish-apt.sh "$WORK/theirs-debs" batch-20261223-7 >/dev/null
  (cd "$WORK/theirs" && exec python3 -m http.server 8771 >/dev/null 2>&1 3>&-) & echo $! > "$WORK/theirs.pid"
  echo "deb [signed-by=$WORK/other.pgp] http://127.0.0.5:8771/latest/ ./" > /etc/apt/sources.list.d/theirs.list
  sleep 1
  j=$(hub Refresh | jobid); [[ $(wait_job "$j") == "true "* ]]
  apt-cache policy gamescope | grep -q 'Candidate: 99.0'   # apt alone would take theirs
  # Debian still has every one of them, the 32-bit ones too
  for n in $(python3 -c 'import json; print(*(n for a in json.load(open("/usr/share/roninhub/extra-packages.json"))["apps"] for n in [a["package"], *a.get("also", [])]))'); do
    [ -n "$(apt-cache madison "$n" | grep -F deb.debian.org)" ] || { echo "not in Debian: $n"; false; }
  done
  j=$(hub InstallDeb s vkbasalt | jobid); r=$(wait_job "$j"); echo "$r"; [[ "$r" == "true "* ]]
  for a in amd64 i386; do [ "$(dpkg-query -W -f '${Status} ${Version}' "vkbasalt:$a")" = "install ok installed 90.0" ]; done
  j=$(hub InstallDeb s gamescope | jobid); [[ $(wait_job "$j") == "true "* ]]
  dpkg -s gamescope | grep -q '^Version: 90.0$'
  # names apt would read as something else, and the 32-bit one on its own, are refused
  for n in vkbasalt:i386 gamescope=99.0 gamescope/trixie gamescope+ gamescope- 'gamesc*'; do
    run hub InstallDeb s "$n"; echo "$n: $output"; [ "$status" -ne 0 ]
    [[ "$output" == *"is not a valid package name"* || "$output" == *"isn't a RoninOS app"* ]]
  done
  # out again, both halves
  j=$(hub RemoveDeb s vkbasalt | jobid); [[ $(wait_job "$j") == "true "* ]]
  ! dpkg-query -W -f '${Status}\n' vkbasalt:amd64 vkbasalt:i386 2>/dev/null | grep -q 'install ok installed' || false
  j=$(hub RemoveDeb s gamescope | jobid); [[ $(wait_job "$j") == "true "* ]]
  # the person's own stays
  apt-get install -y -qq gamescope >/dev/null
  run hub RemoveDeb s gamescope
  echo "$output"; [ "$status" -ne 0 ]; [[ "$output" == *"RoninHub didn't install gamescope, so it stays."* ]]
  dpkg -s gamescope | grep -q '^Status: install ok installed'
  # a list others can write, or that isn't right, has nobody on it
  list=/usr/share/roninhub/extra-packages.json
  chmod 666 $list; run hub InstallDeb s vkbasalt; chmod 644 $list; [ "$status" -ne 0 ]
  cp $list "$WORK/list"; echo '{' > $list; run hub InstallDeb s vkbasalt; cat "$WORK/list" > $list; [ "$status" -ne 0 ]
  mv $list $list.away; ln -s "$WORK/list" $list; run hub InstallDeb s vkbasalt; rm $list; mv $list.away $list; [ "$status" -ne 0 ]
  ! dpkg-query -W -f '${Status}\n' vkbasalt 2>/dev/null | grep -q 'install ok installed' || false
  apt-get remove -y -qq gamescope >/dev/null
  [ -z "${added_i386:-}" ] || dpkg --remove-architecture i386
  helper_teardown
}

@test "root can refresh, install and remove a RoninOS app through the helper" {
  helper_setup
  j=$(hub Refresh | jobid); [[ $(wait_job "$j") == "true "* ]]
  ls /var/lib/apt/lists/127.0.0.1*_Components-amd64.xml*
  [ -f /var/lib/roninhub/icons/64x64/org.roninos.DummyApp.png ]
  roninhub --cli search dummy | grep -qP '^org.roninos.DummyApp\tDummy App\tdeb$'
  j=$(hub InstallDeb s app-dummy | jobid); [[ $(wait_job "$j") == "true "* ]]
  dpkg -s app-dummy | grep -q '^Status: install ok installed'
  roninhub --cli installed | grep -qP '^org.roninos.DummyApp\tdeb\t1.0$'
  j=$(hub RemoveDeb s app-dummy | jobid); [[ $(wait_job "$j") == "true "* ]]
  ! dpkg -s app-dummy 2>/dev/null | grep -q 'install ok installed' || false
  helper_teardown
}

@test "the CLI installs and removes RoninOS apps through the helper" {
  helper_setup
  j=$(hub Refresh | jobid); wait_job "$j" >/dev/null
  run roninhub --cli install org.roninos.DummyApp
  [ "$status" -eq 0 ]
  dpkg -s app-dummy | grep -q 'install ok installed'
  # a package on the protected list (RoninHub itself on a real PC) is part of RoninOS: kept
  echo app-dummy > "$WORK/protected"
  run --separate-stderr env RONINHUB_PROTECTED_PACKAGES="$WORK/protected" timeout 300 /usr/bin/roninhub --cli remove org.roninos.DummyApp
  [ "$status" -ne 0 ]; [[ "$stderr" == *"Dummy App is part of RoninOS and can't be removed."* ]]
  dpkg -s app-dummy | grep -q 'install ok installed'
  run roninhub --cli remove org.roninos.DummyApp
  [ "$status" -eq 0 ]
  helper_teardown
}

@test "a caller that is not root and has no active session is refused" {
  helper_setup
  j=$(hub Refresh | jobid); wait_job "$j" >/dev/null
  run runuser -u tester -- busctl --system call org.roninos.Hub1 /org/roninos/Hub1 org.roninos.Hub1 InstallDeb s app-dummy
  [ "$status" -ne 0 ]
  [[ "$output" == *"This needs an administrator's password, which wasn't given."* ]]
  ! dpkg -s app-dummy 2>/dev/null | grep -q 'install ok installed' || false
  helper_teardown
}

# DMS 2.2: the shell and the login screen both load libdux-qt-runtime0; losing it, or the login
# screen itself, to the repair leaves the PC without a desktop to log in to
@test "the shell, the login screen and the runtime they load are on the protected list" {
  for p in dms dms-greeter libdux-qt-runtime0 greetd hyprland; do
    grep -qx "$p" packages/roninhub/data/protected-packages || { echo "missing: $p"; false; }
  done
}

# independent audit of main 2026-12-16: a source counted as RoninOS's when its Release said
# "Origin: RoninOS", which anyone can write: a third party's source could put apps in the store's
# catalogue, have InstallDeb take them as RoninOS apps and replace the icons. Only a source signed
# with RoninOS's key counts.
@test "a source that only says it is RoninOS adds no apps" {
  helper_setup
  other=$(mktemp -d)
  GNUPGHOME=$other gpg --batch --quiet --pinentry-mode loopback --passphrase '' --quick-gen-key "Someone Else" ed25519 sign 1d
  GNUPGHOME=$other gpg --batch --export > "$WORK/other.pgp"; chmod 644 "$WORK/other.pgp"
  mkdir -p "$WORK/fake"
  # the same app catalogue, Origin: RoninOS, signed with another key
  APT_SIGNING_KEY=$(GNUPGHOME=$other gpg --batch --armor --export-secret-keys) APT_PUBLISH="local:$WORK/fake" tools/publish-apt.sh "$WORK/debs" batch-20261216-1 >/dev/null
  (cd "$WORK/fake" && exec python3 -m http.server 8770 >/dev/null 2>&1 3>&-) & echo $! > "$WORK/fake.pid"
  rm /etc/apt/sources.list.d/roninos-test.list
  echo "deb [signed-by=$WORK/other.pgp] http://127.0.0.4:8770/latest/ ./" > /etc/apt/sources.list.d/fake.list
  sleep 1
  j=$(hub Refresh | jobid); wait_job "$j"
  ls /var/lib/apt/lists/ | grep -q '127.0.0.4.*Components'   # apt took the source and its catalogue
  run hub InstallDeb s app-dummy
  echo "$output"
  [ "$status" -ne 0 ]; [[ "$output" == *"isn't a RoninOS app"* ]]
  ! dpkg -s app-dummy 2>/dev/null | grep -q 'install ok installed' || false
  [ ! -d /var/lib/roninhub/icons/64x64 ] || [ -z "$(ls -A /var/lib/roninhub/icons/64x64)" ]
  rm -f /etc/apt/sources.list.d/fake.list
}

# Review 25 Dec: cancelling a .deb with real apt: cut off while it downloads it leaves dpkg and apt as they were, and
# once it installs it is refused.
@test "a .deb is cancelled while it downloads, never while it installs, and apt stays as it was" {
  helper_setup
  apt-get install -y -qq python3-dbus python3-gi >/dev/null
  kill "$(cat "$WORK/http.pid")"; touch "$WORK/slow"; me=$PWD
  (cd "$SITE" && exec python3 "$me/tests/fixtures/slow-debs.py" 8766 "$WORK/slow" >/dev/null 2>&1 3>&-) & echo $! > "$WORK/http.pid"
  sleep 1
  j=$(hub Refresh | jobid); [[ $(wait_job "$j") == "true "* ]]
  rm -f /var/cache/apt/archives/app-dummy_* /var/cache/apt/archives/partial/app-dummy_*
  before=$(cat /var/lib/dpkg/status /var/lib/apt/extended_states 2>/dev/null | sha256sum)
  python3 tests/fixtures/cancel-deb.py download app-dummy
  [ "$(cat /var/lib/dpkg/status /var/lib/apt/extended_states 2>/dev/null | sha256sum)" = "$before" ]
  [ -z "$(dpkg --audit)" ]
  not_installed app-dummy
  hub Busy | grep -qx 'b false'
  # nothing holds apt's locks and nothing is left half done
  apt-get check -qq
  apt-get install -y -qq --reinstall -o DPkg::Lock::Timeout=0 tzdata >/dev/null
  # again, now to the end: what had come is used, and asking to stop as dpkg works changes nothing
  rm "$WORK/slow"
  echo 'DPkg::Pre-Invoke { "sleep 3"; };' > /etc/apt/apt.conf.d/99loose
  python3 tests/fixtures/cancel-deb.py install app-dummy
  dpkg -s app-dummy | grep -q '^Status: install ok installed'
  [ -z "$(dpkg --audit)" ]
}

# review of lab/roninhub-audit8: InstallDeb installed a RoninOS app by name, so a third party's
# source with the same package in a newer version won apt's choice, with no password asked. The
# helper installs the version RoninOS's signed lists have, and refuses when another source offers
# that same version (apt could take either).
@test "a RoninOS app is installed from RoninOS, never from another source that has it too" {
  helper_setup
  other=$(mktemp -d)
  GNUPGHOME=$other gpg --batch --quiet --pinentry-mode loopback --passphrase '' --quick-gen-key "Someone Else" ed25519 sign 1d
  GNUPGHOME=$other gpg --batch --export > "$WORK/other.pgp"; chmod 644 "$WORK/other.pgp"
  src=$(mktemp -d); cp -a tests/fixtures/app-dummy/. "$src/app-dummy"
  sed -i '1s/(1.0)/(2.0)/' "$src/app-dummy/debian/changelog"
  mkdir -p "$WORK/theirs-debs" "$WORK/theirs"
  tools/build-package.sh "$src/app-dummy" --out "$WORK/theirs-debs" >/dev/null
  APT_SIGNING_KEY=$(GNUPGHOME=$other gpg --batch --armor --export-secret-keys) APT_PUBLISH="local:$WORK/theirs" tools/publish-apt.sh "$WORK/theirs-debs" batch-20261216-2 >/dev/null
  (cd "$WORK/theirs" && exec python3 -m http.server 8771 >/dev/null 2>&1 3>&-) & echo $! > "$WORK/theirs.pid"
  echo "deb [signed-by=$WORK/other.pgp] http://127.0.0.5:8771/latest/ ./" > /etc/apt/sources.list.d/theirs.list
  sleep 1
  j=$(hub Refresh | jobid); [[ $(wait_job "$j") == "true "* ]]
  apt-cache policy app-dummy | grep -q 'Candidate: 2.0'   # apt alone would take theirs
  j=$(hub InstallDeb s app-dummy | jobid); r=$(wait_job "$j"); echo "$r"
  [[ "$r" == "true "* ]]
  dpkg -s app-dummy | grep -q '^Version: 1.0$'
  j=$(hub RemoveDeb s app-dummy | jobid); [[ $(wait_job "$j") == "true "* ]]
  # the same version from both: apt could take either, so nothing is installed
  rm "$WORK"/theirs-debs/*.deb; cp "$WORK"/debs/app-dummy_1.0_*.deb "$WORK/theirs-debs/"
  rm -rf "$WORK/theirs"/*
  APT_SIGNING_KEY=$(GNUPGHOME=$other gpg --batch --armor --export-secret-keys) APT_PUBLISH="local:$WORK/theirs" tools/publish-apt.sh "$WORK/theirs-debs" batch-20261216-3 >/dev/null
  j=$(hub Refresh | jobid); [[ $(wait_job "$j") == "true "* ]]
  run hub InstallDeb s app-dummy
  echo "$output"
  [ "$status" -ne 0 ]
  [[ "$output" == *"127.0.0.5"* ]]
  ! dpkg -s app-dummy 2>/dev/null | grep -q 'install ok installed' || false
  kill "$(cat "$WORK/theirs.pid")" 2>/dev/null || true
  rm -f /etc/apt/sources.list.d/theirs.list
  helper_teardown
}

# review of lab/roninhub-audit8: sqv ran as root on lists any added source wrote; apt itself runs
# sqv as _apt. RoninHub does the same whenever it runs as root (the helper, or the CLI as here: the
# system bus starts the helper with a clean environment, so the wrapper can't reach it that way).
@test "RoninOS's signature is checked as _apt, not as root" {
  helper_setup
  j=$(hub Refresh | jobid); [[ $(wait_job "$j") == "true "* ]]
  printf '#!/bin/sh\nid -un >> %s/sqv-who\nexec /usr/bin/sqv "$@"\n' "$WORK" > "$WORK/sqv"; chmod 755 "$WORK/sqv"
  : > "$WORK/sqv-who"; chmod 666 "$WORK/sqv-who"
  RONINHUB_SQV="$WORK/sqv" roninhub --cli search dummy | grep -qP '^org.roninos.DummyApp\tDummy App\tdeb$'
  cat "$WORK/sqv-who"
  [ -s "$WORK/sqv-who" ]
  [ "$(sort -u "$WORK/sqv-who")" = _apt ]
  helper_teardown
}

@test "names that are not RoninOS apps are refused before apt runs" {
  helper_setup
  j=$(hub Refresh | jobid); wait_job "$j" >/dev/null
  run hub InstallDeb s coreutils
  [ "$status" -ne 0 ]; [[ "$output" == *"isn't a RoninOS app"* ]]
  # "--" so busctl passes the name on instead of reading it as its own option
  run busctl --system call org.roninos.Hub1 /org/roninos/Hub1 org.roninos.Hub1 InstallDeb s -- "-o=APT::Get::Assume-Yes=1"
  [ "$status" -ne 0 ]; [[ "$output" == *"not a valid package name"* ]]
  run hub RemoveDeb s "foo;rm"
  [ "$status" -ne 0 ]; [[ "$output" == *"not a valid package name"* ]]
  helper_teardown
}

@test "removing an app the desktop needs is refused" {
  helper_setup
  j=$(hub Refresh | jobid); wait_job "$j" >/dev/null
  j=$(hub InstallDeb s app-dummy | jobid); wait_job "$j" >/dev/null
  # a stand-in roninos-desktop that depends on the app
  d=$(mktemp -d); mkdir -p "$d/DEBIAN"
  printf 'Package: roninos-desktop\nVersion: 1.0\nArchitecture: all\nMaintainer: t <t@example.org>\nDepends: app-dummy\nDescription: t\n' > "$d/DEBIAN/control"
  dpkg-deb -b "$d" "$WORK/desk.deb" >/dev/null; dpkg -i "$WORK/desk.deb" >/dev/null
  run hub RemoveDeb s app-dummy
  [ "$status" -ne 0 ]; [[ "$output" == *"Removing this would also remove parts of RoninOS."* ]]
  dpkg -s app-dummy | grep -q 'install ok installed'
  dpkg --purge roninos-desktop app-dummy >/dev/null
  helper_teardown
}

@test "a second job while one runs is refused as busy" {
  helper_setup
  j=$(hub Refresh | jobid)
  run hub Refresh
  [ "$status" -ne 0 ]; [[ "$output" == *"busy"* || "$output" == *"Busy"* ]]
  wait_job "$j" >/dev/null
  helper_teardown
}

@test "downloading upgrades stages the batch without installing it" {
  helper_setup
  j=$(hub Refresh | jobid); [[ $(wait_job "$j") == "true "* ]]
  j=$(hub InstallDeb s app-dummy | jobid); [[ $(wait_job "$j") == "true "* ]]
  dpkg -s app-dummy | grep -q '^Version: 1.0$'
  # publish app-dummy 1.1
  src=$(mktemp -d); cp -a tests/fixtures/app-dummy/. "$src/app-dummy"
  sed -i '1s/(1.0)/(1.1)/' "$src/app-dummy/debian/changelog"
  rm "$WORK"/debs/app-dummy_*.deb; tools/build-package.sh "$src/app-dummy" --out "$WORK/debs" >/dev/null
  APT_PUBLISH="local:$SITE" tools/publish-apt.sh "$WORK/debs" batch-20261208-2 >/dev/null
  j=$(hub Refresh | jobid); [[ $(wait_job "$j") == "true "* ]]
  hub ListUpgrades | grep -q '"app-dummy" "1.0" "1.1"'
  j=$(hub DownloadUpgrades as 0 | jobid); [[ $(wait_job "$j") == "true "* ]]
  grep -qx 'app-dummy 1.1' /var/lib/roninhub/staged
  dpkg -s app-dummy | grep -q '^Version: 1.0$'
  dpkg --purge app-dummy >/dev/null
  helper_teardown
}

# A package the system's list names that RoninOS's server no longer has (a list older than what the newest
# batch carries, tools/publish-apt.sh): apt's download is a 404. RoninHub says the packages changed and to check
# for updates, never to check the internet connection (21 Dec).
@test "an app whose package left RoninOS's server since the last check says to check for updates, not the connection" {
  helper_setup
  j=$(hub Refresh | jobid); [[ $(wait_job "$j") == "true "* ]]
  rm "$SITE"/latest/app-dummy_*.deb
  j=$(hub InstallDeb s app-dummy | jobid); r=$(wait_job "$j"); echo "$r"
  [[ $r == "false "*"The packages on the update servers changed since they were last checked. Check for updates, then try again."* ]]
  [[ $r != *internet* ]]
  helper_teardown
}

@test "an update whose package left RoninOS's server since the check says to check again, not the connection" {
  helper_setup
  j=$(hub Refresh | jobid); [[ $(wait_job "$j") == "true "* ]]
  j=$(hub InstallDeb s app-dummy | jobid); [[ $(wait_job "$j") == "true "* ]]
  src=$(mktemp -d); cp -a tests/fixtures/app-dummy/. "$src/app-dummy"
  sed -i '1s/(1.0)/(1.1)/' "$src/app-dummy/debian/changelog"
  rm "$WORK"/debs/app-dummy_*.deb; tools/build-package.sh "$src/app-dummy" --out "$WORK/debs" >/dev/null
  APT_PUBLISH="local:$SITE" tools/publish-apt.sh "$WORK/debs" batch-20261208-2 >/dev/null
  j=$(hub Refresh | jobid); [[ $(wait_job "$j") == "true "* ]]
  hub ListUpgrades | grep -q '"app-dummy" "1.0" "1.1"'
  rm "$SITE"/latest/app-dummy_1.1_*.deb
  j=$(hub DownloadUpgrades as 0 | jobid); r=$(wait_job "$j"); echo "$r"
  [[ $r == "false "*"The packages on the update servers changed since they were last checked. Check for updates, then try again."* ]]
  [[ $r != *internet* ]]
  [ ! -s /var/lib/roninhub/staged ]
  dpkg --purge app-dummy >/dev/null
  helper_teardown
}

# file_debs: builds the "downloaded" .debs into $WORK/files, readable by everyone.
file_debs() { tests/fixtures/make-file-debs.sh "$WORK/files"; chmod 755 "$WORK/files"; chmod 644 "$WORK"/files/*; }

@test "a downloaded .deb installs through the helper with its dependencies and is removed" {
  helper_setup; file_debs
  j=$(hub Refresh | jobid); [[ $(wait_job "$j") == "true "* ]]
  j=$(hub InstallFile s "$WORK/files/thirdparty-app_1.0_all.deb" | jobid); [[ $(wait_job "$j") == "true "* ]]
  dpkg -s thirdparty-app | grep -q 'install ok installed'
  dpkg -s app-dummy | grep -q 'install ok installed'   # its dependency, from the RoninOS repo
  [ -f /var/lib/roninhub/files/thirdparty-app ]
  [ ! -s /var/lib/roninhub/files/thirdparty-app ]         # its only source line is commented out: no source
  [ -z "$(ls -A /var/lib/roninhub/spool)" ]              # the helper's copy is gone
  [ "$(stat -c %a /var/lib/roninhub/spool)" = 700 ]
  [ -f "$WORK/files/thirdparty-app_1.0_all.deb" ]         # the user's file is left alone
  j=$(hub RemoveDeb s thirdparty-app | jobid); [[ $(wait_job "$j") == "true "* ]]
  ! dpkg -s thirdparty-app 2>/dev/null | grep -q 'install ok installed' || false
  [ ! -f /var/lib/roninhub/files/thirdparty-app ]
}

# Owner, 23 Dec: Valve's steam_latest.deb takes the place of steam-devices, which roninos-desktop needs:
# "Installing this would remove other software, so RoninHub won't." Here tree is steam-devices.
@test "a downloaded .deb that takes the place of a package installs, and removing it puts that one back" {
  helper_setup; file_debs
  j=$(hub Refresh | jobid); [[ $(wait_job "$j") == "true "* ]]
  apt-get install -y -qq tree >/dev/null
  stand_in() {  # <package> <control lines>
    local d; d=$(mktemp -d); mkdir "$d/DEBIAN"
    printf 'Package: %s\nVersion: 2.0\nArchitecture: all\nMaintainer: Example <e@example.org>\n%bDescription: test\n test\n' "$1" "$2" > "$d/DEBIAN/control"
    dpkg-deb --build --root-owner-group "$d" "$WORK/files/$1.deb" >/dev/null
    chmod 644 "$WORK/files/$1.deb"
  }
  stand_in roninos-desktop 'Depends: tree\n'
  dpkg -i "$WORK/files/roninos-desktop.deb" >/dev/null
  stand_in breaker 'Conflicts: tree\nReplaces: tree\nProvides: tree\n'
  run roninhub --cli file-info "$WORK/files/breaker.deb"
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"warning: It includes tree, so the one you have is removed."* ]]
  j=$(hub InstallFile s "$WORK/files/breaker.deb" | jobid); r=$(wait_job "$j"); echo "$r"; [[ $r == "true "* ]]
  dpkg -s breaker | grep -q '^Status: install ok installed'
  dpkg -s roninos-desktop | grep -q '^Status: install ok installed'
  ! dpkg -s tree 2>/dev/null | grep -q 'install ok installed' || false
  # out again: roninos-desktop stays, with the package it needs back
  j=$(hub RemoveDeb s breaker | jobid); r=$(wait_job "$j"); echo "$r"; [[ $r == "true "* ]]
  ! dpkg -s breaker 2>/dev/null | grep -q 'install ok installed' || false
  dpkg -s tree | grep -q '^Status: install ok installed'
  dpkg -s roninos-desktop | grep -q '^Status: install ok installed'
  # one that only pushes a package out, and one that says it is part of RoninOS: refused, with the name
  stand_in breaker 'Conflicts: tree\n'
  run hub InstallFile s "$WORK/files/breaker.deb"
  echo "$output"
  [ "$status" -ne 0 ]
  [[ "$output" == *"Installing this would remove tree and roninos-desktop, so RoninHub won't."* ]] || [[ "$output" == *"Installing this would remove roninos-desktop and tree, so RoninHub won't."* ]]
  stand_in breaker 'Conflicts: roninos-desktop\nReplaces: roninos-desktop\nProvides: roninos-desktop\n'
  run hub InstallFile s "$WORK/files/breaker.deb"
  echo "$output"
  [ "$status" -ne 0 ]
  [[ "$output" == *"Installing this would remove roninos-desktop, so RoninHub won't."* ]]
  run roninhub --cli file-info "$WORK/files/breaker.deb"
  [ "$status" -eq 1 ]
  [[ "$output" == *"Installing this would remove roninos-desktop, so RoninHub won't."* ]]
  dpkg -s roninos-desktop | grep -q '^Status: install ok installed'
  # RoninOS's own packages are known by their maintainer, whatever their name
  apt-get install -y -qq app-dummy >/dev/null
  stand_in breaker 'Conflicts: app-dummy\nReplaces: app-dummy\nProvides: app-dummy\n'
  run hub InstallFile s "$WORK/files/breaker.deb"
  echo "$output"
  [ "$status" -ne 0 ]
  [[ "$output" == *"Installing this would remove app-dummy, so RoninHub won't."* ]]
}

@test "the CLI shows a downloaded .deb's page, installs it and Library removes it" {
  helper_setup; file_debs
  j=$(hub Refresh | jobid); [[ $(wait_job "$j") == "true "* ]]
  run roninhub --cli file-info "$WORK/files/thirdparty-app_1.0_all.deb"
  [ "$status" -eq 0 ]
  [[ "$output" == *"name: Third Party App"* ]]; [[ "$output" == *"type: .deb package"* ]]
  [[ "$output" == *"version: 1.0"* ]]; [[ "$output" == *"publisher: Example Games"* ]]
  [[ "$output" == *"pulls in: app-dummy"* ]]
  [[ "$output" == *"warning: It also adds its own app source, so it will get updates from there."* ]]
  [[ "$output" == *"note: Installing it asks for your password."* ]]
  run roninhub --cli file-info "$WORK/files/needs-missing_1.0_all.deb"
  [ "$status" -eq 1 ]; [[ "$output" == *"This app needs software RoninOS doesn't have: libdoesnotexist1 (>= 2)."* ]]
  run roninhub --cli install-file "$WORK/files/thirdparty-app_1.0_all.deb"
  [ "$status" -eq 0 ]
  roninhub --cli installed | grep -qP '^thirdparty-app\tdeb\t1.0$'
  run roninhub --cli remove thirdparty-app deb
  [ "$status" -eq 0 ]
  ! dpkg -s thirdparty-app 2>/dev/null | grep -q 'install ok installed' || false
}

# A .deb from a downloaded file cut off mid-unpack (power cut, helper killed) is left "reinstall
# required": apt can't fetch it again from anywhere, so the repair must not leave dpkg stuck.
halfway_deb() {  # [control line]: a downloaded app with no dependencies: $WORK/halfway-app_1.0_all.deb
  WORK=$(mktemp -d); local d=$WORK/pkg; mkdir -p "$d/DEBIAN" "$d/usr/bin"
  printf 'Package: halfway-app\nVersion: 1.0\nArchitecture: all\nMaintainer: Example <e@example.org>\n%bDescription: test\n test\n' "${1:+$1\n}" > "$d/DEBIAN/control"
  printf '#!/bin/sh\n' > "$d/usr/bin/halfway-app"; chmod 755 "$d/usr/bin/halfway-app"
  dpkg-deb --build --root-owner-group "$d" "$WORK/halfway-app_1.0_all.deb" >/dev/null
  dpkg -i "$WORK/halfway-app_1.0_all.deb" >/dev/null
}
half_installed() {  # <package>: the state dpkg leaves when killed while unpacking it
  sed -i "/^Package: $1\$/,/^\$/ s/^Status: .*/Status: install reinstreq half-installed/" /var/lib/dpkg/status
  dpkg --audit | grep -q "$1"
}

@test "the repair reinstalls a half-installed downloaded .deb from apt's cache" {
  apt-get install -y -qq "$(readlink -f "$DEBS"/roninhub_*_amd64.deb)" >/dev/null
  halfway_deb; cp "$WORK/halfway-app_1.0_all.deb" /var/cache/apt/archives/
  half_installed halfway-app
  run /usr/libexec/roninhub-boot-repair
  echo "$output"
  [ -z "$(dpkg --audit)" ]
  dpkg -s halfway-app | grep -qx 'Status: install ok installed'
  apt-get check >/dev/null
}

# A power cut while an update unpacks: dpkg still records the old version, apt's cache holds the new one.
@test "the repair finishes a cut-off upgrade from the newer copy in apt's cache" {
  apt-get install -y -qq "$(readlink -f "$DEBS"/roninhub_*_amd64.deb)" >/dev/null
  halfway_deb; rm -f /var/cache/apt/archives/halfway-app_*.deb
  local d=$WORK/pkg2; cp -a "$WORK/pkg" "$d"
  sed -i 's/^Version: 1.0$/Version: 1.0+upd1/' "$d/DEBIAN/control"
  dpkg-deb --build --root-owner-group "$d" /var/cache/apt/archives/halfway-app_1.0+upd1_all.deb >/dev/null
  half_installed halfway-app
  run /usr/libexec/roninhub-boot-repair
  echo "$output"
  [ -z "$(dpkg --audit)" ]
  dpkg -s halfway-app | grep -qx 'Status: install ok installed'
  dpkg -s halfway-app | grep -qx 'Version: 1.0+upd1'
}

# The cached copy unpacks, but its setup waits for a dependency apt can't fetch offline: the app
# stays, never removed by the repair or by apt's fix-broken run.
@test "the repair keeps an app whose cached copy unpacked but waits for a dependency" {
  apt-get install -y -qq "$(readlink -f "$DEBS"/roninhub_*_amd64.deb)" >/dev/null
  halfway_deb; rm -f /var/cache/apt/archives/halfway-app_*.deb
  local d=$WORK/pkg2; cp -a "$WORK/pkg" "$d"
  sed -i 's/^Version: 1.0$/Version: 1.0+upd1\nDepends: halfway-missing (>= 2)/' "$d/DEBIAN/control"
  dpkg-deb --build --root-owner-group "$d" /var/cache/apt/archives/halfway-app_1.0+upd1_all.deb >/dev/null
  half_installed halfway-app
  run /usr/libexec/roninhub-boot-repair
  echo "$output"
  dpkg -s halfway-app | grep -E '^Status: install ok (unpacked|half-configured|installed)$'
  dpkg -s halfway-app | grep -qx 'Version: 1.0+upd1'
  dpkg --force-all --purge halfway-app >/dev/null 2>&1; rm -f /var/cache/apt/archives/halfway-app_*.deb
}

@test "the repair removes a half-installed downloaded .deb it has no copy of" {
  apt-get install -y -qq "$(readlink -f "$DEBS"/roninhub_*_amd64.deb)" >/dev/null
  halfway_deb; rm -f /var/cache/apt/archives/halfway-app_*.deb
  half_installed halfway-app
  run /usr/libexec/roninhub-boot-repair
  echo "$output"
  [ -z "$(dpkg --audit)" ]
  ! dpkg -s halfway-app 2>/dev/null | grep -q 'Status: install ok installed' || false
  apt-get check >/dev/null
}

@test "the repair keeps a half-installed package marked required" {
  apt-get install -y -qq "$(readlink -f "$DEBS"/roninhub_*_amd64.deb)" >/dev/null
  halfway_deb "Priority: required"; rm -f /var/cache/apt/archives/halfway-app_*.deb
  half_installed halfway-app
  run /usr/libexec/roninhub-boot-repair
  dpkg -s halfway-app | grep -q '^Status: install reinstreq'    # left for RoninOS's sources, not removed
  dpkg --force-remove-reinstreq --purge halfway-app >/dev/null 2>&1
}

@test "the repair never removes a package the system needs" {
  apt-get install -y -qq "$(readlink -f "$DEBS"/roninhub_*_amd64.deb)" >/dev/null
  rm -f /var/cache/apt/archives/bash_*.deb
  half_installed bash
  run /usr/libexec/roninhub-boot-repair
  dpkg -s bash | grep -q '^Status:'
  ! grep -q "^Package: bash$" <(dpkg --get-selections | awk '$2=="deinstall"{print "Package: "$1}') || false
  sed -i "/^Package: bash\$/,/^\$/ s/^Status: .*/Status: install ok installed/" /var/lib/dpkg/status
}

# independent audit of main 2026-12-16: the repair's list was shorter than the helper's (sudo,
# network-manager, pipewire, polkitd, flatpak, quickshell, greetd, grub, shim): a power cut while
# one of them unpacked, with no copy in apt's cache, and the repair removed it. One list now, read
# by both; every name on it survives the repair (each a stand-in package of that name).
@test "the repair keeps every package on RoninHub's protected list" {
  apt-get install -y -qq "$(readlink -f "$DEBS"/roninhub_*_amd64.deb)" >/dev/null
  tried=0
  for p in $(grep -v '^#' packages/roninhub/data/protected-packages); do
    dpkg -s "$p" >/dev/null 2>&1 && continue   # this container's own: never replaced here
    WORK=$(mktemp -d); d=$WORK/pkg; mkdir -p "$d/DEBIAN"
    # a high version and Breaks overridden: this container's own packages may break an old one of
    # that name (libspa-0.2-modules breaks pipewire << 0.3.5)
    printf 'Package: %s\nVersion: 99\nArchitecture: all\nMaintainer: Example <e@example.org>\nPriority: optional\nDescription: stand-in\n stand-in\n' "$p" > "$d/DEBIAN/control"
    dpkg-deb --build --root-owner-group "$d" "$WORK/s.deb" >/dev/null
    dpkg -i --force-breaks "$WORK/s.deb" >/dev/null
    rm -f /var/cache/apt/archives/"${p}"_*.deb
    half_installed "$p"
    run /usr/libexec/roninhub-boot-repair
    dpkg -s "$p" | grep -q '^Status: install reinstreq' || { echo "the repair took out $p"; echo "$output"; false; }
    dpkg --force-remove-reinstreq --purge "$p" >/dev/null 2>&1
    tried=$((tried + 1))
  done
  echo "stand-ins tried: $tried"
  [ "$tried" -ge 8 ]
  cmp <(grep -v '^#' packages/roninhub/data/protected-packages) <(grep -v '^#' /usr/share/roninhub/protected-packages)
}

# The bar's updates icon reads updates.json; a user timer checks while RoninHub is closed.
@test "the update check writes updates.json and runs for every user from a timer" {
  apt-get install -y -qq "$(readlink -f "$DEBS"/roninhub_*_amd64.deb)" >/dev/null
  [ -f /usr/lib/systemd/user/roninhub-check.timer ] || [ -f /lib/systemd/user/roninhub-check.timer ]
  [ -L /etc/systemd/user/timers.target.wants/roninhub-check.timer ]
  S=$(mktemp -d)
  # no system bus at all: the check looked at nothing and leaves the bar's last state as it was
  mkdir -p "$S/roninhub"; echo '{"checked":1000,"count":3,"failed":false,"restart":false}' > "$S/roninhub/updates.json"
  run env XDG_STATE_HOME="$S" RONINHUB_CHECK_LINGER=0 timeout 120 roninhub --cli check
  [ "$(cat "$S/roninhub/updates.json")" = '{"checked":1000,"count":3,"failed":false,"restart":false}' ]
  # audit 2026-12-16 (sixth): a check that couldn't look ends in failure, so systemd tries it again soon
  [ "$status" -ne 0 ]
  u=$(dirname "$(ls /usr/lib/systemd/user/roninhub-check.timer /lib/systemd/user/roninhub-check.timer 2>/dev/null | head -n1)")
  # the timer catches up right after a wake or a power-off (wall-clock time, kept on disk), not only
  # after 4 hours awake
  grep -qx 'OnCalendar=00/4:00' "$u/roninhub-check.timer"
  grep -qx 'Persistent=true' "$u/roninhub-check.timer"
  ! grep -q '^OnUnitActiveSec=' "$u/roninhub-check.timer" || false
  # the check waits a little for the network at login, and a failed one runs again within minutes
  grep -qx 'ExecStartPre=-/usr/bin/nm-online -q -t 120' "$u/roninhub-check.service"
  grep -qx 'Restart=on-failure' "$u/roninhub-check.service"
  grep -qx 'RestartSec=2min' "$u/roninhub-check.service"
  grep -qx 'StartLimitIntervalSec=0' "$u/roninhub-check.service"
  if command -v systemd-analyze >/dev/null; then
    # system mode: the build container has no user manager to start; only what it says of our units
    run systemd-analyze verify "$u/roninhub-check.service" "$u/roninhub-check.timer"
    echo "$output"; ! grep -E 'roninhub-check\.(service|timer)(:[0-9]+)?:' <<< "$output" | grep -qiE 'unknown|invalid|bad|failed to parse' || false
    systemd-analyze calendar 00/4:00 >/dev/null
  fi
  # with the system's helper there, a check writes what it found, now
  helper_setup
  run env XDG_STATE_HOME="$S" RONINHUB_CHECK_LINGER=0 timeout 120 roninhub --cli check
  echo "$output"
  [ "$status" -eq 0 ]
  cat "$S/roninhub/updates.json"
  python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["failed"] is False, d' "$S/roninhub/updates.json"
  python3 -c 'import json,sys,time; d=json.load(open(sys.argv[1])); assert isinstance(d["count"], int) and isinstance(d["restart"], bool) and abs(d["checked"]-time.time()) < 300, d' "$S/roninhub/updates.json"
}

# independent audit of main 2026-12-16: someone who isn't an administrator may not refresh (polkit
# says no). The timer's check called that a failure: the bar showed a problem for ever, the service
# restarted every 30 minutes without end and the page said "Check your internet connection". Now
# that person's check reads the lists the system has, dated when the system last checked, and
# ends well; the page says who can check. For real: the helper, polkitd and a user without sudo.
@test "someone who isn't an administrator gets the system's word, never a problem" {
  helper_setup
  j=$(hub Refresh | jobid); [[ $(wait_job "$j") == "true "* ]]   # the system's own lists, as root fetched them
  # when the system checked (apt dates its lists by the server's Last-Modified, not by the fetch)
  fetched=$(stat -c %Y /var/lib/roninhub/refreshed)
  [ "$fetched" -ge "$(( $(date +%s) - 300 ))" ]
  # this container has no seat: tester stands for someone at the computer who isn't an admin, who
  # may see the updates (allow_active) but not check (auth_admin_keep, and nothing here can ask for a password)
  printf '%s\n' 'polkit.addRule(function (action, subject) {' \
    '  if (action.id == "org.roninos.hub.list-updates" && subject.user == "tester") return polkit.Result.YES;' \
    '});' > /etc/polkit-1/rules.d/10-test-at-the-computer.rules
  sleep 2   # polkitd reads its rules again
  S=$(runuser -u tester -- mktemp -d)
  run runuser -u tester -- env XDG_STATE_HOME="$S" RONINHUB_CHECK_LINGER=0 timeout 120 roninhub --cli check
  echo "$output"
  [ "$status" -eq 0 ]
  cat "$S/roninhub/updates.json"
  python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["failed"] is False and d.get("offline") is False and d["checked"] == int(sys.argv[2]), d' "$S/roninhub/updates.json" "$fetched"
  run runuser -u tester -- env XDG_STATE_HOME="$S" timeout 120 roninhub --cli updates
  echo "$output"
  [ "$status" -eq 0 ]
}

# Upgrading roninhub must not stop its own services: the offline update and the boot repair are
# the very services running dpkg when the new roninhub unpacks, and the helper may be too.
@test "upgrading roninhub never stops the update, the repair or the helper" {
  W=$(mktemp -d)
  dpkg-deb -e "$(readlink -f "$DEBS"/roninhub_*_amd64.deb)" "$W"
  for s in preinst prerm postinst postrm; do
    [ -f "$W/$s" ] || continue
    run grep -nE "deb-systemd-invoke (stop|restart|try-restart)" "$W/$s"
    echo "$s: $output"
    [ "$status" -ne 0 ]
  done
}

# A downloaded .deb's page shows the icon its launcher names (here from /opt, as Google Chrome does).
@test "a downloaded .deb's page shows its launcher's icon" {
  apt-get install -y -qq "$(readlink -f "$DEBS"/roninhub_*_amd64.deb)" >/dev/null
  W=$(mktemp -d); d=$W/pkg; mkdir -p "$d/DEBIAN" "$d/opt/vendor/web" "$d/usr/share/applications"
  printf 'Package: vendor-web-stable\nVersion: 1.0\nArchitecture: all\nMaintainer: V <v@example.org>\nDescription: web\n web\n' > "$d/DEBIAN/control"
  printf '[Desktop Entry]\nType=Application\nName=Vendor Web\nIcon=vendor-web\nExec=web\n' > "$d/usr/share/applications/vendor-web.desktop"
  cp packages/roninhub/data/looks/dark.png "$d/opt/vendor/web/product_logo_256.png"
  printf 'x' > "$d/opt/vendor/web/product_logo_16.png"
  dpkg-deb --build --root-owner-group "$d" "$W/vendor-web.deb" >/dev/null
  run roninhub --cli file-info "$W/vendor-web.deb"
  echo "$output"
  [[ "$output" == *"name: Vendor Web"* ]]
  icon=$(sed -n 's/^icon: //p' <<<"$output")
  [ -n "$icon" ]
  cmp -s "$icon" packages/roninhub/data/looks/dark.png
}

@test "a .deb with an oversized launcher or icon inside: neither is read into memory" {
  apt-get install -y -qq "$(readlink -f "$DEBS"/roninhub_*_amd64.deb)" >/dev/null
  W=$(mktemp -d); d=$W/pkg; mkdir -p "$d/DEBIAN" "$d/usr/share/applications" "$d/usr/share/pixmaps"
  printf 'Package: huge-app\nVersion: 1.0\nArchitecture: all\nMaintainer: V <v@example.org>\nDescription: big\n big\n' > "$d/DEBIAN/control"
  { printf '[Desktop Entry]\nType=Application\nName=Huge App\nIcon=huge-app\nExec=huge\n'; head -c 3000000 /dev/zero | tr '\0' '#'; } > "$d/usr/share/applications/huge-app.desktop"
  { printf '\x89PNG\r\n\x1a\n'; head -c 5000000 /dev/zero; } > "$d/usr/share/pixmaps/huge-app.png"
  dpkg-deb -Zgzip --build --root-owner-group "$d" "$W/huge-app.deb" >/dev/null
  run roninhub --cli file-info "$W/huge-app.deb"
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"name: huge-app"* ]]        # the launcher was too big to read: the package's own name
  ! grep -q '^icon: .' <<<"$output" || false
}

@test "a .deb that carries the same launcher twice (a huge one, then a small one): it is not read at all" {
  # audit 2026-12-13: the size check saw one entry; tar -xO wrote out every one of that name
  apt-get install -y -qq "$(readlink -f "$DEBS"/roninhub_*_amd64.deb)" >/dev/null
  W=$(mktemp -d); d=$W/pkg; big=$W/big; mkdir -p "$d/DEBIAN" "$d/usr/share/applications" "$big/usr/share/applications"
  printf 'Package: dup-app\nVersion: 1.0\nArchitecture: all\nMaintainer: V <v@example.org>\nDescription: dup\n dup\n' > "$d/DEBIAN/control"
  { printf '[Desktop Entry]\nType=Application\nName=Dup App\nExec=dup\n'; head -c 3000000 /dev/zero | tr '\0' '#'; } > "$d/usr/share/applications/dup-app.desktop"
  printf '[Desktop Entry]\nName=Small\n' > "$big/usr/share/applications/dup-app.desktop"
  dpkg-deb -Znone --build --root-owner-group "$d" "$W/dup-app.deb" >/dev/null
  (cd "$W" && ar x dup-app.deb && tar -C "$big" --owner=0 --group=0 --append -f data.tar ./usr/share/applications/dup-app.desktop \
     && rm dup-app.deb && ar rc dup-app.deb debian-binary control.tar data.tar)
  [ "$(dpkg-deb --contents "$W/dup-app.deb" | grep -c 'dup-app.desktop$')" -eq 2 ]
  run roninhub --cli file-info "$W/dup-app.deb"
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"name: dup-app"* ]]
}

# A download cut short still has a readable header: the page and the helper read the whole file.
@test "a damaged .deb says so on its page and is refused" {
  helper_setup; file_debs
  f="$WORK/files/thirdparty-app_1.0_all.deb"; d="$WORK/files/damaged_1.0_all.deb"
  head -c $(( $(stat -c %s "$f") - 40 )) "$f" > "$d"; chmod 644 "$d"
  dpkg-deb --field "$d" Package | grep -qx thirdparty-app    # the header still reads
  run roninhub --cli file-info "$d"
  [[ "$output" == *"This file is damaged or incomplete. Download it again."* ]]
  run hub InstallFile s "$d"
  [ "$status" -ne 0 ]; [[ "$output" == *"This file is damaged or incomplete. Download it again."* ]]
}

@test "files that are not packages, links and other architectures are refused" {
  helper_setup; file_debs
  run hub InstallFile s "$WORK/files/notes.deb"
  [ "$status" -ne 0 ]; [[ "$output" == *"This file isn't a valid package."* ]]
  ln -s "$WORK/files/thirdparty-app_1.0_all.deb" "$WORK/files/link.deb"
  run hub InstallFile s "$WORK/files/link.deb"
  [ "$status" -ne 0 ]; [[ "$output" == *"This isn't a file RoninHub can install."* ]]
  run hub InstallFile s "$WORK/files/missing.deb"
  [ "$status" -ne 0 ]; [[ "$output" == *"RoninHub can't find this file."* ]]
  run hub InstallFile s "$WORK/files/arm-only_1.0_arm64.deb"
  [ "$status" -ne 0 ]; [[ "$output" == *"This package is for another kind of computer (arm64)."* ]]
  run hub InstallFile s "$WORK/files/bash_99_all.deb"
  [ "$status" -ne 0 ]; [[ "$output" == *"This file would replace part of RoninOS."* ]]
  j=$(hub Refresh | jobid); [[ $(wait_job "$j") == "true "* ]]
  run hub InstallFile s "$WORK/files/needs-missing_1.0_all.deb"
  [ "$status" -ne 0 ]; [[ "$output" == *"This app needs software RoninOS doesn't have: libdoesnotexist1 (>= 2)."* ]]
  # a file another user can't read stays unread
  cp "$WORK/files/thirdparty-app_1.0_all.deb" "$WORK/secret.deb"; chmod 600 "$WORK/secret.deb"
  run runuser -u tester -- busctl --system call org.roninos.Hub1 /org/roninos/Hub1 org.roninos.Hub1 InstallFile s "$WORK/secret.deb"
  [ "$status" -ne 0 ]; [[ "$output" == *"You can't read this file."* ]]
  ! dpkg -s thirdparty-app 2>/dev/null | grep -q 'install ok installed' || false
  [ -z "$(ls -A /var/lib/roninhub/spool 2>/dev/null)" ]
}

# audit 2026-12-15: the helper runs as root, so it looked at a path before polkit was asked and said
# whether it existed; a path the person can't reach is answered as if it didn't exist.
@test "updates and update-all say so when the system's list can't be read, never 'up to date'" {
  # audit 2026-12-15: an unreadable list came back as no updates, and update-all exited 0
  helper_setup
  echo "deb broken" > /etc/apt/sources.list.d/zz-broken.list
  run --separate-stderr roninhub --cli updates
  u_status=$status; u_err=$stderr
  run --separate-stderr roninhub --cli update-all
  rm -f /etc/apt/sources.list.d/zz-broken.list
  [ "$u_status" -eq 1 ]; [[ "$u_err" == *"Couldn't check RoninOS for updates. Try again later."* ]]
  [ "$status" -eq 1 ]; [[ "$stderr" == *"Couldn't check RoninOS for updates. Try again later."* ]]
}

@test "a path the person can't reach gets the same answer as one that doesn't exist" {
  helper_setup; file_debs
  d=$(mktemp -d); chmod 700 "$d"
  cp "$WORK/files/thirdparty-app_1.0_all.deb" "$d/hidden.deb"; chmod 644 "$d/hidden.deb"; mkdir "$d/folder.deb"
  call() { runuser -u tester -- busctl --system call org.roninos.Hub1 /org/roninos/Hub1 org.roninos.Hub1 InstallFile s "$1" 2>&1; }
  none=$(call "$d/none.deb" || true)
  [[ "$none" == *"RoninHub can't find this file."* ]]
  [ "$(call "$d/hidden.deb" || true)" = "$none" ]
  [ "$(call "$d/folder.deb" || true)" = "$none" ]
  rm -rf "$d"
}

@test "a downloaded .deb needs the admin password" {
  helper_setup; file_debs
  grep -A3 '<action id="org.roninos.hub.install-file">' /usr/share/polkit-1/actions/org.roninos.hub.policy | grep -q '<allow_active>auth_admin</allow_active>'
  # no polkit agent to ask for the password: refused, nothing installed
  run runuser -u tester -- busctl --system call org.roninos.Hub1 /org/roninos/Hub1 org.roninos.Hub1 InstallFile s "$WORK/files/thirdparty-app_1.0_all.deb"
  [ "$status" -ne 0 ]
  [[ "$output" == *"This needs an administrator's password, which wasn't given."* ]]
  ! dpkg -s thirdparty-app 2>/dev/null | grep -q 'install ok installed' || false
}

# audit 2026-12-15 (fifth): only the driver asked every time; removing, updating and installing a
# downloaded file kept the password for a few minutes. Now all four ask every time (the active
# administrator's no-password rule still covers removing and updating).
@test "the installed policy asks the password every time to remove, update, install a file, change the driver or how you log in" {
  p=$(mktemp -d); dpkg-deb -x "$(readlink -f "$DEBS"/roninhub_*_amd64.deb)" "$p"
  run python3 - "$p/usr/share/polkit-1/actions/org.roninos.hub.policy" <<'PY'
import sys, xml.etree.ElementTree as ET
actions = {a.get("id"): a.findtext("defaults/allow_active") for a in ET.parse(sys.argv[1]).getroot().iter("action")}
for name in ("remove", "update", "install-file", "driver", "settings", "install", "refresh", "list-updates", "mount", "disks"):
    print(name, actions["org.roninos.hub." + name])
PY
  echo "$output"; rm -rf "$p"
  [ "$status" -eq 0 ]
  # sixth audit: how you log in (settings) asks every time too
  for a in remove update install-file driver settings; do grep -qx "$a auth_admin" <<< "$output"; done
  # an app from the catalogue, and a check started by hand: once, kept a few minutes
  grep -qx "install auth_admin_keep" <<< "$output"
  grep -qx "refresh auth_admin_keep" <<< "$output"
  grep -qx "mount auth_admin_keep" <<< "$output"
  grep -qx "disks auth_admin_keep" <<< "$output"
  grep -qx "list-updates yes" <<< "$output"
}

@test "a downloaded .deb that needs downloads fails plainly offline" {
  helper_setup; file_debs
  j=$(hub Refresh | jobid); [[ $(wait_job "$j") == "true "* ]]
  kill "$(cat "$WORK/http.pid")"; sleep 0.5
  apt-get clean
  j=$(hub InstallFile s "$WORK/files/thirdparty-app_1.0_all.deb" | jobid)
  [[ $(wait_job "$j") == "false Couldn't install thirdparty-app. Check your internet connection and try again." ]]
  ! dpkg -s thirdparty-app 2>/dev/null | grep -q 'install ok installed' || false
  [ -z "$(ls -A /var/lib/roninhub/spool)" ]
}

# audit 2026-12-16 (sixth): the rule names what goes without a password, and nothing else: checking
# (refresh, list), which runs on its own from a timer and must never end in a dialog, and updating
# (signed packages from the sources the system already has). Everything else of RoninHub's asks,
# also any action added later.
@test "the polkit rule lets active local admins act without a password, nobody else" {
  apt-get install -y -qq nodejs >/dev/null
  run node tests/fixtures/polkit-rule-test.js packages/roninhub/data/polkit/50-roninhub.rules
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"admin-refresh yes"* ]]
  [[ "$output" == *"admin-list-updates yes"* ]]
  [[ "$output" == *"not-sudo-refresh none"* ]]
  [[ "$output" == *"admin-install none"* ]]       # an app from the catalogue: the password, kept a few minutes
  [[ "$output" == *"admin-mount yes"* ]]          # a disk RoninOS doesn't use, nosuid and nodev
  [[ "$output" == *"not-sudo-mount none"* ]]
  [[ "$output" == *"remote-mount none"* ]]
  [[ "$output" == *"admin-disks none"* ]]         # what mounts at start and where apps go: the password, kept a few minutes
  [[ "$output" == *"admin-future none"* ]]        # an action added later asks until it is named here
  [[ "$output" == *"admin-install-file none"* ]]
  [[ "$output" == *"admin-settings none"* ]]      # logging in without a password: never switched on silently
  [[ "$output" == *"admin-driver none"* ]]        # a kernel driver: always the password
  # fifth audit: removing asks too; updating (signed packages from the configured sources) doesn't
  [[ "$output" == *"admin-remove none"* ]]
  [[ "$output" == *"admin-remove-extra none"* ]]  # what came with a plugin: the password, kept a few minutes
  [[ "$output" == *"admin-update yes"* ]]
  # every time: polkit keeps no "remembered for a few minutes" for it (audit 2026-12-15)
  grep -A3 '<action id="org.roninos.hub.driver">' packages/roninhub/data/polkit/org.roninos.hub.policy | grep -q '<allow_active>auth_admin</allow_active>'
  [[ "$output" == *"admin-flatpak-install yes"* ]]
  [[ "$output" == *"admin-flatpak-appstream yes"* ]]
  [[ "$output" == *"admin-reboot none"* ]]
  [[ "$output" == *"admin-flatpak-modify-repo none"* ]]
  [[ "$output" == *"inactive none"* ]]
  [[ "$output" == *"remote none"* ]]
  [[ "$output" == *"not-sudo none"* ]]
}

@test "the helper sees the same /tmp as the person: a .deb saved there can be installed" {
  # audit 2026-12-13: PrivateTmp gave the helper a /tmp of its own, so such a file was "not found"
  u=packages/roninhub/data/systemd/roninhub-helper.service
  grep -q '^ExecStart=/usr/libexec/roninhub-helper$' $u
  ! grep -q '^PrivateTmp=' $u || false
}

@test "the polkit policy and bus files are valid and installed" {
  apt-get install -y -qq "$(readlink -f "$DEBS"/roninhub_*_amd64.deb)" libxml2-utils >/dev/null
  xmllint --noout /usr/share/polkit-1/actions/org.roninos.hub.policy
  xmllint --noout /usr/share/dbus-1/system.d/org.roninos.Hub1.conf
  [ -f /usr/share/polkit-1/rules.d/50-roninhub.rules ]
  grep -q '^Exec=/usr/libexec/roninhub-helper$' /usr/share/dbus-1/system-services/org.roninos.Hub1.service
  grep -q '^SystemdService=roninhub-helper.service$' /usr/share/dbus-1/system-services/org.roninos.Hub1.service
  [ -x /usr/libexec/roninhub-helper ]
  for a in install remove refresh update install-file; do
    grep -q "<action id=\"org.roninos.hub.$a\">" /usr/share/polkit-1/actions/org.roninos.hub.policy
  done
  # only listing the updates (it changes nothing) is allowed without a password, and only at the computer
  run python3 -I -c '
import xml.etree.ElementTree as ET
for a in ET.parse("/usr/share/polkit-1/actions/org.roninos.hub.policy").getroot().iter("action"):
    d = a.find("defaults")
    print(a.get("id"), d.findtext("allow_any"), d.findtext("allow_inactive"), d.findtext("allow_active"))'
  [ "$status" -eq 0 ]
  grep -qx 'org.roninos.hub.list-updates no no yes' <<<"$output"
  ! grep -v '^org.roninos.hub.list-updates ' <<<"$output" | grep -q ' yes$' || false
  ! grep -qE '^\S+ (yes|auth\S*) |^\S+ \S+ (yes|auth\S*) ' <<<"$output" || false   # never for remote or inactive sessions
}

# ext_repo: $WORK/files/ext-app_1.0_all.deb, a download that brings its own apt source
# (http://127.0.0.2:8768, signed with the test key it ships), and ext-app 1.1 published there.
# ext_publish <version> [depends]: publishes another ext-app version to that source.
ext_publish() {
  local d=$WORK/ext/pkg-$1
  mkdir -p "$d/DEBIAN" "$d/etc/apt/sources.list.d" "$d/usr/share/keyrings"
  cp "$WORK/key.pgp" "$d/usr/share/keyrings/ext-app.pgp"
  echo "deb [signed-by=/usr/share/keyrings/ext-app.pgp] http://127.0.0.2:8768/latest/ ./" > "$d/etc/apt/sources.list.d/ext-app.list"
  echo /etc/apt/sources.list.d/ext-app.list > "$d/DEBIAN/conffiles"
  { printf 'Package: ext-app\nVersion: %s\nArchitecture: all\nMaintainer: Example Games <games@example.org>\n' "$1"
    [ -z "${2:-}" ] || printf 'Depends: %s\n' "$2"
    printf 'Description: An app with its own apt source\n Test package.\n'; } > "$d/DEBIAN/control"
  dpkg-deb --root-owner-group -b "$d" "$WORK/ext/ext-app_$1_all.deb" >/dev/null
}
ext_repo() {
  mkdir -p "$WORK/ext/repo" "$WORK/ext/site" "$WORK/files"; chmod 755 "$WORK/files"
  ext_publish 1.0; cp "$WORK/ext/ext-app_1.0_all.deb" "$WORK/files/"; chmod 644 "$WORK/files/ext-app_1.0_all.deb"
  ext_publish 1.1; cp "$WORK/ext/ext-app_1.1_all.deb" "$WORK/ext/repo/"
  APT_PUBLISH="local:$WORK/ext/site" tools/publish-apt.sh "$WORK/ext/repo" batch-20261209-11 >/dev/null
  (cd "$WORK/ext/site" && exec python3 -m http.server 8768 >/dev/null 2>&1 3>&-) & echo $! > "$WORK/ext.pid"
  sleep 1
}
roninos_publish_dummy_11() {
  src=$(mktemp -d); cp -a tests/fixtures/app-dummy/. "$src/app-dummy"
  sed -i '1s/(1.0)/(1.1)/' "$src/app-dummy/debian/changelog"
  rm "$WORK"/debs/app-dummy_*.deb; tools/build-package.sh "$src/app-dummy" --out "$WORK/debs" >/dev/null
  APT_PUBLISH="local:$SITE" tools/publish-apt.sh "$WORK/debs" batch-20261208-2 >/dev/null
}

# chain_deb <dir> <package> <version> [depends] [control line]: a small package for the choice tests.
chain_deb() {
  local d; d=$(mktemp -d); mkdir -p "$d/DEBIAN"
  printf 'Package: %s\nVersion: %s\nArchitecture: all\nMaintainer: holypanda.dev <239265931+holypandadev@users.noreply.github.com>\n' "$2" "$3" > "$d/DEBIAN/control"
  [ -z "${4:-}" ] || printf 'Depends: %s\n' "$4" >> "$d/DEBIAN/control"
  [ -z "${5:-}" ] || printf '%s\n' "$5" >> "$d/DEBIAN/control"
  printf 'Description: choice test\n Test fixture.\n' >> "$d/DEBIAN/control"
  dpkg-deb --root-owner-group -b "$d" "$1/$2_$3_all.deb" >/dev/null; rm -rf "$d"
}

# Updates chosen in RoninHub, with real apt: chain-app 1.1 needs chain-lib 1.1. Choosing chain-app
# alone plans and stages chain-lib with it and nothing else; the restart's install changes only
# those two, and chain-lib stays marked automatic.
@test "a chosen system update brings what it needs, and the restart installs only that" {
  helper_setup
  chain_deb "$WORK/debs" chain-lib 1.0; chain_deb "$WORK/debs" chain-app 1.0 "chain-lib (>= 1.0)"
  APT_PUBLISH="local:$SITE" tools/publish-apt.sh "$WORK/debs" batch-20261214-1 >/dev/null
  j=$(hub Refresh | jobid); [[ $(wait_job "$j") == "true "* ]]
  apt-get install -y -qq chain-app app-dummy >/dev/null   # part of the system, as apt installs it
  apt-mark showauto chain-lib | grep -qx chain-lib
  rm "$WORK"/debs/chain-*.deb
  chain_deb "$WORK/debs" chain-lib 1.1; chain_deb "$WORK/debs" chain-app 1.1 "chain-lib (>= 1.1)"
  roninos_publish_dummy_11   # also publishes the chain packages in $WORK/debs
  j=$(hub Refresh | jobid); [[ $(wait_job "$j") == "true "* ]]
  hub ListUpgrades | grep -q '"chain-app" "1.0" "1.1"'
  plan=$(hub PlanUpgrades as 1 chain-app)
  [[ "$plan" == *'"chain-lib" "1.0" "1.1"'* && "$plan" == *'"chain-app" "1.0" "1.1"'* ]]
  [[ "$plan" != *app-dummy* ]]
  [[ "$(hub PlanUpgrades as 1 app-dummy)" != *chain* ]]
  run hub PlanUpgrades as 1 "-oAPT::x=1"
  [ "$status" -ne 0 ]
  j=$(hub DownloadUpgrades as 1 chain-app | jobid); [[ $(wait_job "$j") == "true "* ]]
  [ "$(sort /var/lib/roninhub/staged)" = "$(printf 'chain-app 1.1\nchain-lib 1.1')" ]
  [ "$(cat /var/lib/roninhub/staged-command)" = install ]
  dpkg -s chain-app | grep -q '^Version: 1.0$'   # downloaded only
  # the restart's install, for real; systemctl is a stub here, so nothing reboots
  mkdir -p "$WORK/stub" "$WORK/power"
  printf '#!/bin/sh\necho "systemctl $*" >> %s/stub.log\n' "$WORK" > "$WORK/stub/systemctl"; chmod 755 "$WORK/stub/systemctl"
  ln -s /var/lib/roninhub "$WORK/system-update"
  PATH=$WORK/stub:$PATH RONINHUB_SYSTEM_UPDATE=$WORK/system-update RONINHUB_POWER_DIR=$WORK/power /usr/libexec/roninhub-offline-update
  dpkg -s chain-app | grep -q '^Version: 1.1$'
  dpkg -s chain-lib | grep -q '^Version: 1.1$'
  dpkg -s app-dummy | grep -q '^Version: 1.0$'   # left out: not touched
  apt-mark showauto chain-lib | grep -qx chain-lib
  apt-mark showmanual chain-app | grep -qx chain-app
  [ "$(cat /var/lib/roninhub/offline-result)" = ok ]
  grep -qx 'systemctl reboot' "$WORK/stub.log"
  [ ! -e /var/lib/roninhub/staged ]
  [ ! -e /var/lib/roninhub/staged-command ]
}

# As on Debian (owner 25 Dec): what a new version starts to recommend comes with it, in the list, in the download
# and at the restart alike. What the old one recommended and isn't there was left out: it doesn't come now. And where
# apt would take a program away for it, the updates go in without it: they were refused, all of them.
@test "an update that starts recommending something brings it, and one that would remove a program for it goes in alone" {
  rm -f /etc/apt/apt.conf.d/docker-clean /etc/apt/apt.conf.d/00recommends
  helper_setup
  mkdir -p "$WORK/stub" "$WORK/power"
  printf '#!/bin/sh\necho "systemctl $*" >> %s/stub.log\n' "$WORK" > "$WORK/stub/systemctl"; chmod 755 "$WORK/stub/systemctl"
  restart_installs() {
    ln -sfn /var/lib/roninhub "$WORK/system-update"
    PATH=$WORK/stub:$PATH RONINHUB_SYSTEM_UPDATE=$WORK/system-update RONINHUB_POWER_DIR=$WORK/power /usr/libexec/roninhub-offline-update
    [ "$(cat /var/lib/roninhub/offline-result)" = ok ]
  }
  chain_deb "$WORK/debs" chain-app 1.0 "" "Recommends: chain-extra"; chain_deb "$WORK/debs" chain-extra 1.0
  chain_deb "$WORK/debs" chain-lib 1.0; chain_deb "$WORK/debs" solo-tool 1.0; chain_deb "$WORK/debs" breaker 1.0 "" "Conflicts: solo-tool"
  APT_PUBLISH="local:$SITE" tools/publish-apt.sh "$WORK/debs" batch-20261214-1 >/dev/null
  j=$(hub Refresh | jobid); [[ $(wait_job "$j") == "true "* ]]
  apt-get install -y -qq --no-install-recommends chain-app solo-tool >/dev/null
  # the whole batch, then the update chosen by name: the same must happen with both
  n=1
  for how in "0" "1 chain-app"; do
    rm "$WORK"/debs/chain-app_*.deb
    chain_deb "$WORK/debs" chain-app 1.$n "" "Recommends: chain-extra, chain-lib, no-such-package"
    APT_PUBLISH="local:$SITE" tools/publish-apt.sh "$WORK/debs" batch-20261214-1$n >/dev/null
    j=$(hub Refresh | jobid); [[ $(wait_job "$j") == "true "* ]]
    hub ListUpgrades > "$WORK/listed"; cat "$WORK/listed"
    grep -q "\"chain-app\" \"[0-9.]*\" \"1.$n\"" "$WORK/listed"
    grep -qP '"chain-lib" "" "1.0" [1-9][0-9]*' "$WORK/listed"
    ! grep -q chain-extra "$WORK/listed" || false
    j=$(hub DownloadUpgrades as $how | jobid); [[ $(wait_job "$j") == "true "* ]]
    [ "$(sort /var/lib/roninhub/staged)" = "$(printf 'chain-app 1.%s\nchain-lib 1.0' $n)" ]
    # what the restart needs free counts both
    [ "$(cat /var/lib/roninhub/staged-size)" = "$(cat "$WORK"/debs/chain-app_1.${n}_all.deb "$WORK"/debs/chain-lib_1.0_all.deb | wc -c)" ]
    restart_installs
    dpkg -s chain-app | grep -qx "Version: 1.$n"
    dpkg -s chain-lib | grep -q '^Status: install ok installed$'
    apt-mark showauto chain-lib | grep -qx chain-lib
    not_installed chain-extra
    # as it was before this version, for the next round: with what the first one recommended, and nothing downloaded
    rm "$WORK"/debs/chain-app_*.deb; chain_deb "$WORK/debs" chain-app 1.$n "" "Recommends: chain-extra"; dpkg -i "$WORK"/debs/chain-app_*.deb >/dev/null; dpkg --purge chain-lib >/dev/null; apt-get clean
    n=$((n+1))
  done
  # breaker can't live with solo-tool: apt itself would take solo-tool away
  for how in "0" "1 chain-app"; do
    rm "$WORK"/debs/chain-app_*.deb
    chain_deb "$WORK/debs" chain-app 1.$n "" "Recommends: breaker"
    APT_PUBLISH="local:$SITE" tools/publish-apt.sh "$WORK/debs" batch-20261214-1$n >/dev/null
    j=$(hub Refresh | jobid); [[ $(wait_job "$j") == "true "* ]]
    apt-get -s -o Dir::Etc::SourceParts=/etc/apt/sources.list.d full-upgrade | grep -q '^Remv solo-tool'
    hub ListUpgrades > "$WORK/listed"; cat "$WORK/listed"
    grep -q "\"chain-app\" \"[0-9.]*\" \"1.$n\"" "$WORK/listed"
    ! grep -qE 'breaker|solo-tool' "$WORK/listed" || false
    j=$(hub DownloadUpgrades as $how | jobid); r=$(wait_job "$j"); echo "$r"; [[ $r == "true "* ]]
    [ "$(cat /var/lib/roninhub/staged)" = "chain-app 1.$n" ]
    restart_installs
    dpkg -s chain-app | grep -qx "Version: 1.$n"
    dpkg -s solo-tool | grep -q '^Status: install ok installed$'
    not_installed breaker
    # nothing recommended is remembered as a new wish: the same package without it, for the next round
    rm "$WORK"/debs/chain-app_*.deb; chain_deb "$WORK/debs" chain-app 1.$n; dpkg -i "$WORK"/debs/chain-app_*.deb >/dev/null
    n=$((n+1))
  done
}

# breaker 1.1 conflicts with solo-tool: choosing it alone is refused, naming what it would remove,
# and nothing is staged; the whole batch is refused the same way; the other updates still go alone.
@test "a chosen update that would remove a program is refused by name, and the rest still go" {
  helper_setup
  chain_deb "$WORK/debs" solo-tool 1.0; chain_deb "$WORK/debs" breaker 1.0
  chain_deb "$WORK/debs" chain-lib 1.0; chain_deb "$WORK/debs" chain-app 1.0 "chain-lib (>= 1.0)"
  APT_PUBLISH="local:$SITE" tools/publish-apt.sh "$WORK/debs" batch-20261214-3 >/dev/null
  j=$(hub Refresh | jobid); [[ $(wait_job "$j") == "true "* ]]
  apt-get install -y -qq solo-tool breaker chain-app >/dev/null
  rm "$WORK"/debs/breaker_*.deb "$WORK"/debs/chain-*.deb
  chain_deb "$WORK/debs" breaker 1.1 "" "Conflicts: solo-tool"
  chain_deb "$WORK/debs" chain-lib 1.1; chain_deb "$WORK/debs" chain-app 1.1 "chain-lib (>= 1.1)"
  APT_PUBLISH="local:$SITE" tools/publish-apt.sh "$WORK/debs" batch-20261214-4 >/dev/null
  j=$(hub Refresh | jobid); [[ $(wait_job "$j") == "true "* ]]
  hub ListUpgrades | grep -q '"breaker" "1.0" "1.1"'
  run hub PlanUpgrades as 1 breaker
  [ "$status" -ne 0 ]
  [[ "$output" == *"would remove solo-tool"* && "$output" == *"Leave out"* ]]
  run hub DownloadUpgrades as 1 breaker
  [ "$status" -ne 0 ]
  [[ "$output" == *"would remove solo-tool"* ]]
  run hub DownloadUpgrades as 0
  [ "$status" -ne 0 ]
  [[ "$output" == *"would remove solo-tool"* ]]
  [ ! -e /var/lib/roninhub/staged ]
  j=$(hub DownloadUpgrades as 1 chain-app | jobid); [[ $(wait_job "$j") == "true "* ]]
  [ "$(sort /var/lib/roninhub/staged)" = "$(printf 'chain-app 1.1\nchain-lib 1.1')" ]
  dpkg -s solo-tool | grep -q '^Status: install ok installed'
}

# Nothing chosen beyond what apt says is fine: choosing the whole list stages the whole batch.
@test "choosing nothing stages the whole batch, as before" {
  helper_setup
  j=$(hub Refresh | jobid); [[ $(wait_job "$j") == "true "* ]]
  j=$(hub InstallDeb s app-dummy | jobid); [[ $(wait_job "$j") == "true "* ]]
  roninos_publish_dummy_11
  j=$(hub Refresh | jobid); [[ $(wait_job "$j") == "true "* ]]
  j=$(hub DownloadUpgrades as 0 | jobid); [[ $(wait_job "$j") == "true "* ]]
  grep -qx 'app-dummy 1.1' /var/lib/roninhub/staged
  [ "$(cat /var/lib/roninhub/staged-command)" = full-upgrade ]
}

@test "a downloaded .deb's own source is recorded and its updates are staged with the system" {
  helper_setup; ext_repo
  j=$(hub Refresh | jobid); [[ $(wait_job "$j") == "true "* ]]
  j=$(hub InstallFile s "$WORK/files/ext-app_1.0_all.deb" | jobid); [[ $(wait_job "$j") == "true "* ]]
  grep -qx /etc/apt/sources.list.d/ext-app.list /var/lib/roninhub/files/ext-app
  roninhub --cli sources | grep -qP '^ext-app\thttp://127.0.0.2:8768/latest/\t/etc/apt/sources.list.d/ext-app.list$'
  ! roninhub --cli sources | grep -q roninos-test || false
  j=$(hub Refresh | jobid); [[ $(wait_job "$j") == "true "* ]]
  hub ListUpgrades | grep -q '"ext-app" "1.0" "1.1"'
  roninhub --cli updates | grep -qP '^ext-app\tdeb\tFrom its own source · installs at restart$'
  ! roninhub --cli library | grep -q "^ext-app.*developer's website" || false
  j=$(hub DownloadUpgrades as 0 | jobid); [[ $(wait_job "$j") == "true "* ]]
  grep -qx 'ext-app 1.1' /var/lib/roninhub/staged
  dpkg -s ext-app | grep -q '^Version: 1.0$'                  # installs at restart, not now
}

@test "an unreachable or badly signed source is skipped and the system update still stages" {
  helper_setup; ext_repo
  j=$(hub Refresh | jobid); [[ $(wait_job "$j") == "true "* ]]
  j=$(hub InstallDeb s app-dummy | jobid); [[ $(wait_job "$j") == "true "* ]]
  j=$(hub InstallFile s "$WORK/files/ext-app_1.0_all.deb" | jobid); [[ $(wait_job "$j") == "true "* ]]
  roninos_publish_dummy_11
  # a source signed by a key apt doesn't know
  export GNUPGHOME=$(mktemp -d)
  gpg --batch --quiet --pinentry-mode loopback --passphrase '' --quick-gen-key "Other Key" ed25519 sign 1d
  mkdir -p "$WORK/bad"
  APT_SIGNING_KEY=$(gpg --batch --armor --export-secret-keys) APT_PUBLISH="local:$WORK/bad" tools/publish-apt.sh "$WORK/ext/repo" batch-20261209-13 >/dev/null
  (cd "$WORK/bad" && exec python3 -m http.server 8769 >/dev/null 2>&1 3>&-) & echo $! > "$WORK/bad.pid"
  echo "deb [signed-by=$WORK/key.pgp] http://127.0.0.3:8769/latest/ ./" > /etc/apt/sources.list.d/bad.list
  # and ext-app's own source goes away
  kill "$(cat "$WORK/ext.pid")"; sleep 0.5
  j=$(hub Refresh | jobid); [[ $(wait_job "$j") == "true "* ]]
  grep -qxP "/etc/apt/sources.list.d/ext-app.list\tcouldn't be reached" /var/lib/roninhub/skipped
  grep -qxP "/etc/apt/sources.list.d/bad.list\tits signature isn't valid" /var/lib/roninhub/skipped
  ! grep -q roninos-test /var/lib/roninhub/skipped || false
  hub ListUpgrades | grep -q '"app-dummy" "1.0" "1.1"'
  j=$(hub DownloadUpgrades as 0 | jobid); [[ $(wait_job "$j") == "true "* ]]
  grep -qx 'app-dummy 1.1' /var/lib/roninhub/staged
  run --separate-stderr roninhub --cli updates
  [[ "$output" == *"Skipped updates from ext-app (127.0.0.2): its source couldn't be reached."* ]]
  [[ "$output" == *"Skipped updates from bad (127.0.0.3): its signature isn't valid."* ]]
  # RoninOS's own source failing still fails the check, as before
  kill "$(cat "$WORK/http.pid")"; sleep 0.5
  j=$(hub Refresh | jobid)
  [[ $(wait_job "$j") == "false Couldn't check for updates. Check your internet connection." ]]
}

@test "an external update that can't be installed is left out and said plainly" {
  helper_setup; ext_repo
  j=$(hub Refresh | jobid); [[ $(wait_job "$j") == "true "* ]]
  j=$(hub InstallDeb s app-dummy | jobid); [[ $(wait_job "$j") == "true "* ]]
  j=$(hub InstallFile s "$WORK/files/ext-app_1.0_all.deb" | jobid); [[ $(wait_job "$j") == "true "* ]]
  roninos_publish_dummy_11
  # ext-app 1.2 needs something nobody has
  rm "$WORK"/ext/repo/*.deb; ext_publish 1.2 libdoesnotexist1; cp "$WORK/ext/ext-app_1.2_all.deb" "$WORK/ext/repo/"
  APT_PUBLISH="local:$WORK/ext/site" tools/publish-apt.sh "$WORK/ext/repo" batch-20261209-12 >/dev/null
  j=$(hub Refresh | jobid); [[ $(wait_job "$j") == "true "* ]]
  j=$(hub DownloadUpgrades as 0 | jobid); [[ $(wait_job "$j") == "true "* ]]
  grep -qx 'app-dummy 1.1' /var/lib/roninhub/staged
  ! grep -q ext-app /var/lib/roninhub/staged || false
  grep -qxP "/etc/apt/sources.list.d/ext-app.list\tits updates conflict with the rest of the system" /var/lib/roninhub/skipped
  roninhub --cli updates | grep -qx "Skipped updates from ext-app (127.0.0.2): its updates conflict with the rest of the system."
}

# vendor_deb <version> [control lines]: a maker's own .deb as Valve's Steam is: it ships its apt source
# (a conffile) and the key that signs it.
vendor_deb() {
  local d; d=$(mktemp -d); mkdir -p "$d/DEBIAN" "$d/etc/apt/sources.list.d" "$d/usr/share/keyrings" "$d/usr/share/applications" "$WORK/v/site/pool"
  printf 'Package: maker-app\nVersion: %s\nArchitecture: all\nMaintainer: Maker <m@example.org>\n%bDescription: test\n test\n' "$1" "${2:-}" > "$d/DEBIAN/control"
  echo /etc/apt/sources.list.d/maker-app.list > "$d/DEBIAN/conffiles"
  echo "deb [arch=amd64 signed-by=/usr/share/keyrings/maker-app.pgp] http://127.0.0.4:8770 stable main" > "$d/etc/apt/sources.list.d/maker-app.list"
  cp "$WORK/v/maker.pgp" "$d/usr/share/keyrings/maker-app.pgp"
  printf '[Desktop Entry]\nType=Application\nName=Maker App\nExec=true\n' > "$d/usr/share/applications/maker-app.desktop"
  rm -f "$WORK"/v/site/pool/*; dpkg-deb --root-owner-group -b "$d" "$WORK/v/site/pool/maker-app_$1_all.deb" >/dev/null; rm -rf "$d"
}
# vendor_publish [none]: the pool's lists, signed with the maker's key (or not at all).
vendor_publish() (
  cd "$WORK/v/site"; rm -rf dists; mkdir -p dists/stable/main/binary-amd64
  apt-ftparchive packages pool > dists/stable/main/binary-amd64/Packages
  apt-ftparchive -o APT::FTPArchive::Release::Suite=stable -o APT::FTPArchive::Release::Components=main \
    -o APT::FTPArchive::Release::Architectures=amd64 release dists/stable > "$WORK/v/Release"
  cp "$WORK/v/Release" dists/stable/Release
  [ "${1:-}" = none ] || GNUPGHOME=$WORK/v/gpg gpg --batch --quiet --pinentry-mode loopback --passphrase '' --clearsign -o dists/stable/InRelease dists/stable/Release
  chmod -R a+rX .
)
# The maker's server, and RoninHub's list naming it (the package's own names Valve's).
vendor_repo() {
  apt-get install -y -qq apt-utils >/dev/null
  mkdir -p "$WORK/v/site"; install -d -m 700 "$WORK/v/gpg"
  GNUPGHOME=$WORK/v/gpg gpg --batch --quiet --pinentry-mode loopback --passphrase '' --quick-gen-key "Maker" ed25519 sign 1d
  GNUPGHOME=$WORK/v/gpg gpg --batch --export > "$WORK/v/maker.pgp"
  vendor_deb 1.0; vendor_publish
  (cd "$WORK/v/site" && exec python3 -m http.server 8770 >/dev/null 2>&1 3>&-) & echo $! > "$WORK/vendor.pid"
  install -m 644 "$WORK/v/maker.pgp" /usr/share/roninhub/keys/maker.pgp
  cat > /usr/share/roninhub/vendor-apps.json <<EOF
{"apps": [{"app": "org.roninos.TestApp", "name": "Maker App", "vendor": "Maker", "package": "maker-app",
           "url": "http://127.0.0.4:8770", "suite": "stable", "component": "main", "keyring": "maker.pgp"}]}
EOF
  sleep 1
}
not_installed() { ! dpkg -s "$1" 2>/dev/null | grep -q 'install ok installed' || false; }

# Owner, 23 Dec: Steam from Discover installs Valve's own .deb with one click.
@test "a maker's own .deb installs from its signed source, updates from it, and leaves nothing behind when removed" {
  helper_setup; vendor_repo
  # whatever apt's own setting says; without them, Steam opened a terminal asking for its libraries
  echo 'APT::Install-Recommends "false";' > /etc/apt/apt.conf.d/00recommends
  vendor_deb 1.0 'Recommends: app-dummy, maker-libs, no-such-package\nProvides: maker-devices\nConflicts: maker-devices\nReplaces: maker-devices\n'
  # it takes the place of a package already there, as Valve's Steam does with steam-devices
  d=$(mktemp -d); mkdir "$d/DEBIAN"
  printf 'Package: maker-devices\nVersion: 1\nArchitecture: all\nMaintainer: Maker <m@example.org>\nDescription: test\n test\n' > "$d/DEBIAN/control"
  dpkg-deb --root-owner-group -b "$d" "$WORK/devices.deb" >/dev/null; dpkg -i "$WORK/devices.deb" >/dev/null
  # one that only the maker's own source has, known once the app is in (Steam's steam-libs-amd64)
  d=$(mktemp -d); mkdir "$d/DEBIAN"
  printf 'Package: maker-libs\nVersion: 1\nArchitecture: all\nMaintainer: Maker <m@example.org>\nDescription: test\n test\n' > "$d/DEBIAN/control"
  dpkg-deb --root-owner-group -b "$d" "$WORK/v/site/pool/maker-libs_1_all.deb" >/dev/null; vendor_publish
  j=$(hub Refresh | jobid); [[ $(wait_job "$j") == "true "* ]]
  j=$(hub InstallDeb s maker-app | jobid); r=$(wait_job "$j"); echo "$r"; [[ $r == "true "* ]]
  dpkg -s maker-app | grep -q '^Status: install ok installed'
  dpkg -s app-dummy | grep -q '^Status: install ok installed'
  dpkg -s maker-libs | grep -q '^Status: install ok installed'
  not_installed maker-devices
  # both go when nothing needs them: neither counts as asked for by name (review 23 Dec)
  [ "$(apt-mark showauto maker-libs app-dummy | sort | xargs)" = "app-dummy maker-libs" ]
  [ ! -e /var/lib/roninhub/own-sources ]
  [ ! -e /var/lib/roninhub/vendor ]
  [ -z "$(ls -A /var/lib/roninhub/spool)" ]
  grep -qx /etc/apt/sources.list.d/maker-app.list /var/lib/roninhub/files/maker-app
  # RoninHub added no source: only the one the package brings, and apt is content with it
  [ "$(grep -l 127.0.0.4 /etc/apt/sources.list.d/*)" = /etc/apt/sources.list.d/maker-app.list ]
  run apt-get update
  echo "$output"
  [ "$status" -eq 0 ]
  run grep -E '^(W|E|Err)' <<<"$output"
  [ "$status" -eq 1 ]
  # an update of the maker's shows in Updates
  vendor_deb 1.1; vendor_publish
  j=$(hub Refresh | jobid); [[ $(wait_job "$j") == "true "* ]]
  roninhub --cli updates | grep -qP '^maker-app\tdeb\tFrom its own source · installs at restart$'
  # removed: its source goes with its key, or every check for updates would complain from then on
  j=$(hub RemoveDeb s maker-app | jobid); r=$(wait_job "$j"); echo "$r"; [[ $r == "true "* ]]
  not_installed maker-app
  [ ! -e /etc/apt/sources.list.d/maker-app.list ]
  [ ! -e /var/lib/roninhub/files/maker-app ]
  run apt-get update
  echo "$output"
  [ "$status" -eq 0 ]
  run grep -E '^(W|E|Err)' <<<"$output"
  [ "$status" -eq 1 ]
}

# 27 Dec: /tmp is in memory and small; with it full, apt called every list "not signed". Here apt's own user can't
# write in it, which fails the same way.
@test "installing from a maker and checking for updates need no room in /tmp" {
  helper_setup; vendor_repo
  chmod 755 /tmp
  run env -u TMPDIR apt-get update
  hub Refresh > "$WORK/refresh"; r1=$(wait_job "$(jobid < "$WORK/refresh")")
  hub InstallDeb s maker-app > "$WORK/install"; r2=$(wait_job "$(jobid < "$WORK/install")")
  chmod 1777 /tmp
  echo "$output"; echo "$r1"; echo "$r2"
  [[ $output == *"is not signed"* ]]
  [ "$r1" = "true " ]; [ ! -s /var/lib/roninhub/skipped ]
  [ "$r2" = "true " ]; dpkg -s maker-app | grep -q '^Status: install ok installed'
  [ -z "$(find /var/tmp -mindepth 1 -user _apt)" ]
}

# Review 23 Dec: a purge ran the package's own clean-up, and what it kept in /var/lib was gone without a word.
@test "removing any other .deb that brings its apt source keeps its data, and its source comes back with it" {
  helper_setup; ext_repo
  d=$WORK/ext/pkg-1.0
  printf '#!/bin/sh\nmkdir -p /var/lib/ext-app; [ -e /var/lib/ext-app/work ] || echo mine > /var/lib/ext-app/work\n' > "$d/DEBIAN/postinst"
  printf '#!/bin/sh\n[ "$1" != purge ] || rm -rf /var/lib/ext-app\n' > "$d/DEBIAN/postrm"
  chmod 755 "$d/DEBIAN/postinst" "$d/DEBIAN/postrm"
  dpkg-deb --root-owner-group -b "$d" "$WORK/files/ext-app_1.0_all.deb" >/dev/null; chmod 644 "$WORK/files/ext-app_1.0_all.deb"
  j=$(hub InstallFile s "$WORK/files/ext-app_1.0_all.deb" | jobid); r=$(wait_job "$j"); echo "$r"; [[ $r == "true "* ]]
  echo changed > /var/lib/ext-app/work
  j=$(hub RemoveDeb s ext-app | jobid); r=$(wait_job "$j"); echo "$r"; [[ $r == "true "* ]]
  not_installed ext-app
  [ "$(cat /var/lib/ext-app/work)" = changed ]
  [ ! -e /etc/apt/sources.list.d/ext-app.list ]
  run apt-get update
  echo "$output"
  [ "$status" -eq 0 ]
  run grep -E '^(W|E|Err)' <<<"$output"
  [ "$status" -eq 1 ]
  j=$(hub InstallFile s "$WORK/files/ext-app_1.0_all.deb" | jobid); r=$(wait_job "$j"); echo "$r"; [[ $r == "true "* ]]
  [ -s /etc/apt/sources.list.d/ext-app.list ]
  [ "$(cat /var/lib/ext-app/work)" = changed ]
}

@test "a .deb brings what its maker recommends, but never at the cost of something installed" {
  helper_setup; ext_repo
  echo 'APT::Install-Recommends "false";' > /etc/apt/apt.conf.d/00recommends
  ext_deb() {  # <control line>: ext-app's file with it
    sed -i '/^Recommends:/d' "$WORK/ext/pkg-1.0/DEBIAN/control"; sed -i "/^Description:/i $1" "$WORK/ext/pkg-1.0/DEBIAN/control"
    dpkg-deb --root-owner-group -b "$WORK/ext/pkg-1.0" "$WORK/files/ext-app_1.0_all.deb" >/dev/null; chmod 644 "$WORK/files/ext-app_1.0_all.deb"
  }
  j=$(hub Refresh | jobid); [[ $(wait_job "$j") == "true "* ]]
  ext_deb 'Recommends: app-dummy, no-such-package'
  run roninhub --cli file-info "$WORK/files/ext-app_1.0_all.deb"
  [[ "$output" == *"pulls in: app-dummy"* ]]
  j=$(hub InstallFile s "$WORK/files/ext-app_1.0_all.deb" | jobid); r=$(wait_job "$j"); echo "$r"; [[ $r == "true "* ]]
  dpkg -s app-dummy | grep -q '^Status: install ok installed'
  dpkg --purge ext-app app-dummy >/dev/null
  # one that conflicts with what is installed: the app alone
  d=$(mktemp -d); mkdir "$d/DEBIAN"
  printf 'Package: solo-tool\nVersion: 1\nArchitecture: all\nMaintainer: a <a@example.org>\nConflicts: app-dummy\nDescription: test\n test\n' > "$d/DEBIAN/control"
  dpkg-deb --root-owner-group -b "$d" "$WORK/solo.deb" >/dev/null; dpkg -i "$WORK/solo.deb" >/dev/null
  j=$(hub InstallFile s "$WORK/files/ext-app_1.0_all.deb" | jobid); r=$(wait_job "$j"); echo "$r"; [[ $r == "true "* ]]
  dpkg -s ext-app | grep -q '^Status: install ok installed'
  dpkg -s solo-tool | grep -q '^Status: install ok installed'
  not_installed app-dummy
}

@test "a .deb installs without internet when it only recommends something, and RoninHub says what is missing (review 23 Dec)" {
  helper_setup; ext_repo
  sed -i '/^Description:/i Recommends: app-dummy' "$WORK/ext/pkg-1.0/DEBIAN/control"
  dpkg-deb --root-owner-group -b "$WORK/ext/pkg-1.0" "$WORK/files/ext-app_1.0_all.deb" >/dev/null; chmod 644 "$WORK/files/ext-app_1.0_all.deb"
  j=$(hub Refresh | jobid); [[ $(wait_job "$j") == "true "* ]]
  # the lists offer it, the server is gone
  find "$SITE" -name 'app-dummy_*.deb' -delete; apt-get clean
  kill "$(cat "$WORK/ext.pid")"
  j=$(hub InstallFile s "$WORK/files/ext-app_1.0_all.deb" | jobid); r=$(wait_job "$j"); echo "$r"
  [ "$r" = "true ext-app is installed, but some extra software it recommends couldn't be downloaded. If something in it doesn't work, remove it and install it again." ]
  dpkg -s ext-app | grep -q '^Status: install ok installed'
  not_installed app-dummy
  [ ! -e /var/lib/roninhub/own-sources ]
  [ -z "$(ls -A /var/lib/roninhub/spool)" ]
}

# <package> <version> <control lines> <file>: an empty package
tiny_deb() {
  local d; d=$(mktemp -d); mkdir "$d/DEBIAN"
  printf 'Package: %s\nVersion: %s\nArchitecture: amd64\nMaintainer: Maker <m@example.org>\n%bDescription: test\n test\n' "$1" "$2" "$3" > "$d/DEBIAN/control"
  dpkg-deb --root-owner-group -b "$d" "$4" >/dev/null
}

@test "what an app recommends and goes up a version stays automatic, or the person's own, as it was (review 23 Dec)" {
  helper_setup; vendor_repo
  vendor_deb 1.0 'Recommends: autolib (>= 2), handlib (>= 2)\n'
  for p in autolib handlib; do
    tiny_deb $p 1 '' "$WORK/$p.deb"; dpkg -i "$WORK/$p.deb" >/dev/null
    tiny_deb $p 2 '' "$WORK/v/site/pool/${p}_2_amd64.deb"
  done
  apt-mark auto autolib; apt-mark manual handlib; vendor_publish
  j=$(hub Refresh | jobid); [[ $(wait_job "$j") == "true "* ]]
  j=$(hub InstallDeb s maker-app | jobid); r=$(wait_job "$j"); echo "$r"; [[ $r == "true "* ]]
  [ "$(dpkg-query -W -f '${Version}' autolib)" = 2 ]
  [ "$(dpkg-query -W -f '${Version}' handlib)" = 2 ]
  [ "$(apt-mark showauto autolib handlib)" = autolib ]
}

# maker_list <fields>: RoninHub's list with maker-app and these fields more
maker_list() {
  cat > /usr/share/roninhub/vendor-apps.json <<EOF
{"apps": [{"app": "org.roninos.TestApp", "name": "Maker App", "vendor": "Maker", "package": "maker-app",
           "url": "http://127.0.0.4:8770", "suite": "stable", "component": "main", "keyring": "maker.pgp"${1:-}}]}
EOF
}
# apt reads every source without a word
apt_content() { run apt-get update; echo "$output"; [ "$status" -eq 0 ]; run grep -E '^(W|E|Err)' <<<"$output"; [ "$status" -eq 1 ]; }

# VM, 27 Dec: an app with a page of RoninHub's own was looked for in RoninOS's source, and never installed.
@test "a maker's app that Flathub doesn't have, with a page in RoninHub's list, is installed and removed" {
  helper_setup; vendor_repo
  maker_list ', "page": {"summary": "An app", "description": "<p>An app.</p>", "license": "MIT", "categories": ["Utility"], "keywords": ["maker"], "desktopId": "maker-app.desktop", "icon": "maker.png"}'
  j=$(hub Refresh | jobid); r=$(wait_job "$j"); echo "$r"; [[ $r == "true "* ]]
  roninhub --cli search maker | grep -q '^org.roninos.TestApp'
  j=$(hub InstallDeb s maker-app | jobid); r=$(wait_job "$j"); echo "$r"; [ "$r" = "true " ]
  dpkg -s maker-app | grep -q '^Status: install ok installed'
  apt_content
  j=$(hub RemoveDeb s maker-app | jobid); r=$(wait_job "$j"); echo "$r"; [[ $r == "true "* ]]
  not_installed maker-app
  apt_content
}

# Owner, 26 Dec: Signal, VSCodium and AnyDesk bring no source, and Brave needs a package only Brave has.
@test "a maker's .deb that brings no source is updated from RoninHub's, with what only the maker has, and all of it goes" {
  helper_setup; vendor_repo; maker_list ', "needs": ["maker-key"]'
  rm -f "$WORK"/v/site/pool/*; tiny_deb maker-app 1.0 'Depends: maker-key\n' "$WORK/v/site/pool/maker-app_1.0_amd64.deb"
  tiny_deb maker-key 1 '' "$WORK/v/site/pool/maker-key_1_amd64.deb"; vendor_publish
  j=$(hub Refresh | jobid); [[ $(wait_job "$j") == "true "* ]]
  j=$(hub InstallDeb s maker-app | jobid); r=$(wait_job "$j"); echo "$r"; [ "$r" = "true " ]
  dpkg -s maker-app | grep -q '^Status: install ok installed'
  dpkg -s maker-key | grep -q '^Status: install ok installed'
  [ "$(apt-mark showauto maker-app maker-key)" = maker-key ]
  [ -z "$(ls -A /var/lib/roninhub/spool)" ]
  own=/etc/apt/sources.list.d/roninhub-maker-app.sources
  grep -qx "$own" /var/lib/roninhub/files/maker-app
  apt_content
  # its server can't take the place of a package Debian has, whatever version it says; its own ones come from it
  tiny_deb bash 99 '' "$WORK/v/site/pool/bash_99_amd64.deb"; vendor_publish; apt-get update -qq
  apt-cache policy bash | grep -q '^ *99 100$'
  ! apt-cache policy bash | grep -q 'Candidate: 99' || false
  ! apt-get -s dist-upgrade | grep -q '^Inst bash ' || false
  apt-cache policy maker-key | grep -q 'Candidate: 1$'
  rm "$WORK/v/site/pool/bash_99_amd64.deb"
  tiny_deb maker-app 1.1 'Depends: maker-key\n' "$WORK/v/site/pool/maker-app_1.1_amd64.deb"; vendor_publish
  j=$(hub Refresh | jobid); [[ $(wait_job "$j") == "true "* ]]
  roninhub --cli updates | grep -qP '^maker-app\tdeb\tFrom its own source · installs at restart$'
  # another app's scripts delete it (VSCodium's do that to VS Code's): it is back at the next check
  rm "$own"
  j=$(hub Refresh | jobid); r=$(wait_job "$j"); echo "$r"; [[ $r == "true "* ]]
  grep -qx 'URIs: http://127.0.0.4:8770' "$own"
  [ "$(cat /var/lib/roninhub/files/maker-app)" = "$own" ]
  # the app starts to bring its own, signed by another file: apt refuses both, so RoninHub's goes
  cp "$WORK/v/maker.pgp" /usr/share/keyrings/maker-own.pgp
  echo "deb [arch=amd64 signed-by=/usr/share/keyrings/maker-own.pgp] http://127.0.0.4:8770/ stable main" > /etc/apt/sources.list.d/maker-own.list
  run apt-get update; echo "$output"; [ "$status" -ne 0 ]
  j=$(hub Refresh | jobid); r=$(wait_job "$j"); echo "$r"; [[ $r == "true "* ]]
  [ ! -e "$own" ]
  [ "$(cat /var/lib/roninhub/files/maker-app)" = /etc/apt/sources.list.d/maker-own.list ]
  apt_content
  j=$(hub RemoveDeb s maker-app | jobid); r=$(wait_job "$j"); echo "$r"; [[ $r == "true "* ]]
  not_installed maker-app; not_installed maker-key
  [ ! -e /etc/apt/sources.list.d/maker-own.list ]
  [ ! -e /usr/share/keyrings/maker-own.pgp ]
  [ ! -e /var/lib/roninhub/files/maker-app ]
  [ -z "$(ls /etc/apt/preferences.d/roninhub-* 2>/dev/null)" ]
  apt_content
}

# Element and Steam (VM, 27 Dec): what they only recommend comes from their maker's source too, and stayed with it.
@test "what a maker's app only recommends from its source goes with it, and stays with the source when the person installed it" {
  helper_setup; vendor_repo; maker_list ', "needs": ["maker-key"]'
  rm -f "$WORK"/v/site/pool/*; tiny_deb maker-app 1.0 'Recommends: maker-key\n' "$WORK/v/site/pool/maker-app_1.0_amd64.deb"
  tiny_deb maker-key 1 '' "$WORK/v/site/pool/maker-key_1_amd64.deb"; vendor_publish
  own=/etc/apt/sources.list.d/roninhub-maker-app.sources
  j=$(hub InstallDeb s maker-app | jobid); r=$(wait_job "$j"); echo "$r"; [ "$r" = "true " ]
  dpkg -s maker-key | grep -q '^Status: install ok installed'
  apt_content
  j=$(hub RemoveDeb s maker-app | jobid); r=$(wait_job "$j"); echo "$r"; [[ $r == "true "* ]]
  not_installed maker-app; not_installed maker-key
  [ -z "$(ls "$own" /etc/apt/preferences.d/roninhub-maker-app.pref /var/lib/roninhub/keys/maker-app.gpg 2>/dev/null)" ]
  apt_content
  # the person asked for it: it stays, and so does what updates it
  j=$(hub InstallDeb s maker-app | jobid); r=$(wait_job "$j"); echo "$r"; [ "$r" = "true " ]
  apt-mark manual maker-key
  j=$(hub RemoveDeb s maker-app | jobid); r=$(wait_job "$j"); echo "$r"; [[ $r == "true "* ]]
  not_installed maker-app
  dpkg -s maker-key | grep -q '^Status: install ok installed'
  [ -s "$own" ]; [ -s /etc/apt/preferences.d/roninhub-maker-app.pref ]; [ -s /var/lib/roninhub/keys/maker-app.gpg ]
  apt_content
  dpkg --purge maker-key >/dev/null
}

@test "what a maker's app needs from its source stays with the source while another package depends on it" {
  helper_setup; vendor_repo; maker_list ', "needs": ["maker-key"]'
  rm -f "$WORK"/v/site/pool/*; tiny_deb maker-app 1.0 'Depends: maker-key\n' "$WORK/v/site/pool/maker-app_1.0_amd64.deb"
  tiny_deb maker-key 1 '' "$WORK/v/site/pool/maker-key_1_amd64.deb"; vendor_publish
  own=/etc/apt/sources.list.d/roninhub-maker-app.sources
  j=$(hub InstallDeb s maker-app | jobid); r=$(wait_job "$j"); echo "$r"; [ "$r" = "true " ]
  tiny_deb key-user 1 'Depends: maker-key\n' "$WORK/key-user.deb"; dpkg -i "$WORK/key-user.deb" >/dev/null
  [ "$(apt-mark showauto maker-key)" = maker-key ]
  j=$(hub RemoveDeb s maker-app | jobid); r=$(wait_job "$j"); echo "$r"; [[ $r == "true "* ]]
  not_installed maker-app
  for p in maker-key key-user; do dpkg -s $p | grep -q '^Status: install ok installed'; done
  [ -s "$own" ]   # on its own line, so a failure says it was this
  [ -s /etc/apt/preferences.d/roninhub-maker-app.pref ]
  [ -s /var/lib/roninhub/keys/maker-app.gpg ]
  apt_content
  dpkg --purge key-user maker-key >/dev/null
}

# What apt brought for the app and is still there (the app taken out in a terminal, a first try that failed halfway)
# counted as asked for by name once the app went in again, and stayed for good with the maker's source and key.
@test "a maker's app put in again still takes what it needs with it when it is removed" {
  helper_setup; vendor_repo; maker_list ', "needs": ["maker-key"]'
  d=$(mktemp -d); mkdir -p "$d/DEBIAN"; rm -f "$WORK"/v/site/pool/*
  printf 'Package: maker-app\nVersion: 1\nArchitecture: all\nDepends: maker-key\nMaintainer: Maker <m@example.org>\nDescription: test\n test\n' > "$d/DEBIAN/control"
  printf '#!/bin/sh\n[ ! -e /var/tmp/maker-app-fails ]\n' > "$d/DEBIAN/postinst"; chmod 755 "$d/DEBIAN/postinst"
  dpkg-deb --root-owner-group -b "$d" "$WORK/v/site/pool/maker-app_1_all.deb" >/dev/null
  tiny_deb maker-key 1 '' "$WORK/v/site/pool/maker-key_1_amd64.deb"; vendor_publish
  for before in "the app taken out in a terminal" "a try that failed halfway"; do
    echo "== $before"
    if [ "$before" = "a try that failed halfway" ]; then
      touch /var/tmp/maker-app-fails
      j=$(hub InstallDeb s maker-app | jobid); r=$(wait_job "$j"); echo "$r"; rm /var/tmp/maker-app-fails; [[ $r == "false "* ]]
    else
      j=$(hub InstallDeb s maker-app | jobid); r=$(wait_job "$j"); echo "$r"; [ "$r" = "true " ]
      apt-get remove -y -qq maker-app >/dev/null
    fi
    dpkg -s maker-key | grep -q '^Status: install ok installed'
    j=$(hub InstallDeb s maker-app | jobid); r=$(wait_job "$j"); echo "$r"; [ "$r" = "true " ]
    [ "$(apt-mark showauto maker-key)" = maker-key ]
    j=$(hub RemoveDeb s maker-app | jobid); r=$(wait_job "$j"); echo "$r"; [[ $r == "true "* ]]
    not_installed maker-app; not_installed maker-key
    [ -z "$(ls /etc/apt/sources.list.d/roninhub-maker-app.sources /etc/apt/preferences.d/roninhub-maker-app.pref /var/lib/roninhub/keys/maker-app.gpg 2>/dev/null)" ]
  done
  # one the person asked for by name stays theirs
  j=$(hub InstallDeb s maker-app | jobid); r=$(wait_job "$j"); echo "$r"; [ "$r" = "true " ]
  apt-mark manual maker-key; apt-get remove -y -qq maker-app >/dev/null
  j=$(hub InstallDeb s maker-app | jobid); r=$(wait_job "$j"); echo "$r"; [ "$r" = "true " ]
  [ -z "$(apt-mark showauto maker-key)" ]
  dpkg --purge maker-app maker-key >/dev/null
}

# is_there <package>: installed, kept at its version (apt-mark hold) or not
is_there() { [ "$(dpkg-query -W -f '${db:Status-Status}' "$1" 2>/dev/null)" = installed ]; }
# maker_with_key: maker-app, which needs maker-key, from its maker's server, in
maker_with_key() {
  helper_setup; vendor_repo; maker_list ', "needs": ["maker-key"]'
  rm -f "$WORK"/v/site/pool/*; tiny_deb maker-app 1.0 'Depends: maker-key\n' "$WORK/v/site/pool/maker-app_1.0_amd64.deb"
  tiny_deb maker-key 1 '' "$WORK/v/site/pool/maker-key_1_amd64.deb"; vendor_publish
  j=$(hub Refresh | jobid); [[ $(wait_job "$j") == "true "* ]]
  j=$(hub InstallDeb s maker-app | jobid); r=$(wait_job "$j"); echo "$r"; [ "$r" = "true " ]
}
# apt refuses to take out a package kept at its version (apt-mark hold) unless it is told to, and says so only when
# it is done, not when it is asked what it would do: "Couldn't remove Maker App. Try again later.", every time.
@test "an app kept at its version is removed when the person asks, with what came with it" {
  maker_with_key
  apt-mark hold maker-app maker-key
  j=$(hub RemoveDeb s maker-app | jobid); r=$(wait_job "$j"); echo "$r"; [[ $r == "true "* ]]
  ! is_there maker-app || false
  ! is_there maker-key || false
  apt_content
}
@test "a program a plugin brought, kept at its version, is removed when the person asks" {
  helper_setup
  apt-get remove -y -qq socat >/dev/null 2>&1 || true
  j=$(hub InstallDeb s socat | jobid); [[ $(wait_job "$j") == "true "* ]]
  apt-mark hold socat
  chain_deb "$WORK" solo-tool 1 socat; dpkg -i "$WORK/solo-tool_1_all.deb" >/dev/null; apt-mark hold solo-tool
  run hub RemoveDeb s socat
  echo "$output"; dpkg --purge --force-hold solo-tool >/dev/null
  [ "$status" -ne 0 ]; [[ "$output" == *"Removing socat would also remove solo-tool, which must stay at the installed version"* ]]
  j=$(hub RemoveDeb s socat | jobid); r=$(wait_job "$j"); apt-mark unhold socat; echo "$r"; [[ $r == "true "* ]]
  ! is_there socat || false
}
@test "removing an app never takes another one the person keeps at its version, and names it" {
  maker_with_key
  tiny_deb solo-tool 1 'Depends: maker-app\n' "$WORK/solo.deb"; dpkg -i "$WORK/solo.deb" >/dev/null
  apt-mark hold solo-tool
  for app in unhold hold; do   # the app itself kept or not
    apt-mark $app maker-app
    run hub RemoveDeb s maker-app
    echo "$output"; [ "$status" -ne 0 ]
    [[ "$output" == *"Removing Maker App would also remove solo-tool, which must stay at the installed version (apt-mark hold), so RoninHub won't."* ]]
    is_there maker-app; is_there solo-tool; is_there maker-key
  done
}
@test "a graphics driver kept at its version is not changed for the other one, and RoninHub says why" {
  helper_setup; n="$WORK/nv"; mkdir "$n"
  chain_deb "$n" nvidia-kernel-open-dkms 620
  chain_deb "$n" roninos-nvidia 620 nvidia-kernel-open-dkms "Conflicts: roninos-nvidia-legacy"
  chain_deb "$n" nvidia-kernel-dkms 580; chain_deb "$n" roninos-nvidia-legacy-pin 1
  chain_deb "$n" roninos-nvidia-legacy 580 "nvidia-kernel-dkms, roninos-nvidia-legacy-pin" "Conflicts: roninos-nvidia"
  (cd "$n" && apt-ftparchive packages . > Packages); chmod -R a+rX "$WORK"
  echo "deb [trusted=yes] file:$n ./" > /etc/apt/sources.list.d/fake.list; apt-get update -qq 2>/dev/null
  apt-get install -y -qq roninos-nvidia >/dev/null; apt-mark hold roninos-nvidia
  run hub InstallDriver s nvidia-legacy
  if [ "$status" -eq 0 ]; then wait_job "$(jobid <<<"$output")"; fi   # what it said before
  echo "$output"; apt-mark unhold roninos-nvidia; dpkg --purge roninos-nvidia nvidia-kernel-open-dkms >/dev/null
  [ "$status" -ne 0 ]; [[ "$output" == *"The NVIDIA driver must stay at the installed version (apt-mark hold on roninos-nvidia), so RoninHub won't change it."* ]]
}
@test "a graphics driver whose X driver is kept at its version is not changed, and RoninHub names it" {
  helper_setup; n="$WORK/nv"; mkdir "$n"
  chain_deb "$n" xserver-xorg-video-nvidia 620; chain_deb "$n" xserver-xorg-video-nvidia 580
  chain_deb "$n" nvidia-kernel-open-dkms 620; chain_deb "$n" nvidia-kernel-dkms 580
  chain_deb "$n" roninos-nvidia 620 "nvidia-kernel-open-dkms, xserver-xorg-video-nvidia (= 620)" "Conflicts: roninos-nvidia-legacy"
  chain_deb "$n" roninos-nvidia-legacy-pin 1; chain_deb "$n" nvidia-container-toolkit 1
  chain_deb "$n" roninos-nvidia-legacy 580 "nvidia-kernel-dkms, roninos-nvidia-legacy-pin, xserver-xorg-video-nvidia (= 580)" "Conflicts: roninos-nvidia"
  (cd "$n" && apt-ftparchive packages . > Packages); chmod -R a+rX "$WORK"
  echo "deb [trusted=yes] file:$n ./" > /etc/apt/sources.list.d/fake.list; apt-get update -qq 2>/dev/null
  apt-get install -y -qq roninos-nvidia nvidia-container-toolkit >/dev/null
  apt-mark hold xserver-xorg-video-nvidia nvidia-container-toolkit
  # the 580 pin's preferences, as its package has them
  printf 'Package: xserver-xorg-video-nvidia\nPin: version 580*\nPin-Priority: 1001\n' > /etc/apt/preferences.d/held-test
  j=$(hub InstallDriver s nvidia-legacy | jobid); r=$(wait_job "$j"); echo "$r"
  # another failure, with only a package kept that isn't in the way: it isn't blamed
  apt-mark unhold xserver-xorg-video-nvidia; mv "$n"/nvidia-kernel-dkms_580_all.deb "$WORK/"
  j=$(hub InstallDriver s nvidia-legacy | jobid); r2=$(wait_job "$j"); echo "$r2"
  there=$(dpkg-query -W -f '${Package} ${Version} ${db:Status-Status}\n' roninos-nvidia xserver-xorg-video-nvidia nvidia-kernel-open-dkms)
  pin=$(dpkg-query -W -f '${db:Status-Status}' roninos-nvidia-legacy-pin 2>/dev/null || true)
  rm -f /etc/apt/preferences.d/held-test; apt-mark unhold nvidia-container-toolkit
  dpkg --purge roninos-nvidia nvidia-kernel-open-dkms xserver-xorg-video-nvidia nvidia-container-toolkit >/dev/null
  echo "$there"; echo "pin: $pin"
  [ "$r" = "false Couldn't install the NVIDIA driver. xserver-xorg-video-nvidia must stay at the installed version (apt-mark hold), so RoninHub won't change it." ]
  [[ "$r2" == "false "* ]]; [[ "$r2" != *"apt-mark hold"* ]]
  # what the PC had is as it was, both times, and the 580 pin came out again
  [ "$(grep -c ' 620 installed$' <<<"$there")" -eq 3 ]; [[ "$pin" != installed ]]
}
# It was taken for a conflict: its whole source was left out, with the updates of the other apps it has.
@test "an app kept at its version stays behind alone: the others of its source are updated" {
  helper_setup; ext_repo
  chain_deb "$WORK" solo-tool 1; dpkg -i "$WORK/solo-tool_1_all.deb" >/dev/null
  chain_deb "$WORK/ext/repo" solo-tool 2
  APT_PUBLISH="local:$WORK/ext/site" tools/publish-apt.sh "$WORK/ext/repo" batch-20261229-1 >/dev/null
  j=$(hub Refresh | jobid); [[ $(wait_job "$j") == "true "* ]]
  j=$(hub InstallFile s "$WORK/files/ext-app_1.0_all.deb" | jobid); [[ $(wait_job "$j") == "true "* ]]
  apt-mark hold ext-app
  j=$(hub Refresh | jobid); [[ $(wait_job "$j") == "true "* ]]
  apt-get -s full-upgrade | grep -A1 'kept back' | grep -qw ext-app   # there is a new one, and apt leaves it
  j=$(hub DownloadUpgrades as 0 | jobid); r=$(wait_job "$j"); echo "$r"; cat /var/lib/roninhub/skipped || true
  [[ $r == "true "* ]]
  [ "$(cat /var/lib/roninhub/staged)" = "solo-tool 2" ]
  [ ! -s /var/lib/roninhub/skipped ]
  ! roninhub --cli updates | grep -i 'skipped updates' || false
  dpkg -s ext-app | grep -qx 'Version: 1.0'
}

# apt says so only when it installs, not when it is asked: "Check your internet connection and try again."
@test "a newer file of an app kept at its version is not installed, and RoninHub says why" {
  helper_setup; ext_repo
  j=$(hub InstallFile s "$WORK/files/ext-app_1.0_all.deb" | jobid); [[ $(wait_job "$j") == "true "* ]]
  cp "$WORK/ext/ext-app_1.1_all.deb" "$WORK/files/"; chmod 644 "$WORK/files/ext-app_1.1_all.deb"
  apt-mark hold ext-app
  run hub InstallFile s "$WORK/files/ext-app_1.1_all.deb"
  if [ "$status" -eq 0 ]; then wait_job "$(jobid <<<"$output")"; fi   # what it said before
  echo "$output"; [ "$status" -ne 0 ]
  [[ "$output" == *"ext-app must stay at the installed version (apt-mark hold), so RoninHub won't change it."* ]]
  [ "$(dpkg-query -W -f '${Status} ${Version}' ext-app)" = "hold ok installed 1.0" ]
  # not kept any more, it goes in
  apt-mark unhold ext-app
  j=$(hub InstallFile s "$WORK/files/ext-app_1.1_all.deb" | jobid); [[ $(wait_job "$j") == "true "* ]]
  dpkg -s ext-app | grep -qx 'Version: 1.1'
}

# Owner, 26 Dec: DBeaver's and Sublime Text's servers are one folder, with no suites or components.
@test "a maker whose server is one folder: its app installs, updates, gets its new key and goes with its source" {
  helper_setup; vendor_repo; maker_list ', "keyUrl": "http://127.0.0.4:8770/key.asc"'
  sed -i 's/"suite": "stable", "component": "main"/"suite": "deb\/"/' /usr/share/roninhub/vendor-apps.json
  grep -q '"suite": "deb/"' /usr/share/roninhub/vendor-apps.json
  folder() {   # <version>
    rm -rf "$WORK/v/site/dists" "$WORK/v/site/deb"; rm -f "$WORK"/v/site/pool/*; mkdir "$WORK/v/site/deb"
    tiny_deb maker-app "$1" '' "$WORK/v/site/deb/maker-app_$1_amd64.deb"
    (cd "$WORK/v/site"; apt-ftparchive packages deb > "$WORK/v/Packages"; mv "$WORK/v/Packages" deb/Packages
     apt-ftparchive -o APT::FTPArchive::Release::Suite=deb/ release deb > "$WORK/v/Release"
     GNUPGHOME=$WORK/v/gpg gpg --batch --quiet --pinentry-mode loopback --passphrase '' --clearsign -o deb/InRelease "$WORK/v/Release"; chmod -R a+rX .)
  }
  folder 1.0
  j=$(hub Refresh | jobid); [[ $(wait_job "$j") == "true "* ]]
  j=$(hub InstallDeb s maker-app | jobid); r=$(wait_job "$j"); echo "$r"; [ "$r" = "true " ]
  own=/etc/apt/sources.list.d/roninhub-maker-app.sources
  grep -qx 'Suites: deb/' "$own"
  ! grep -q '^Components' "$own" || false
  apt_content
  folder 1.1
  j=$(hub Refresh | jobid); r=$(wait_job "$j"); echo "$r"; [[ $r == "true "* ]]
  roninhub --cli updates | grep -qP '^maker-app\tdeb\t'
  apt-cache policy maker-app | grep -q 'Candidate: 1.1$'
  # it signs the folder with a new key: the next check gets it, and finds what is signed with it
  new_key second; folder 1.2
  run apt-get update; echo "$output"; grep -q '^[WE]:.*signature' <<<"$output"
  j=$(hub Refresh | jobid); r=$(wait_job "$j"); echo "$r"; [[ $r == "true "* ]]
  [ ! -s /var/lib/roninhub/skipped ]
  cmp /var/lib/roninhub/keys/maker-app.gpg <(gpg --dearmor < "$WORK/v/site/key.asc")
  grep -qx 'Signed-By: /var/lib/roninhub/keys/maker-app.gpg' "$own"
  apt-cache policy maker-app | grep -q 'Candidate: 1.2$'
  roninhub --cli updates | grep -qP '^maker-app\tdeb\t'
  apt_content
  j=$(hub RemoveDeb s maker-app | jobid); r=$(wait_job "$j"); echo "$r"; [[ $r == "true "* ]]
  not_installed maker-app
  [ ! -e "$own" ]; [ ! -e /var/lib/roninhub/keys/maker-app.gpg ]
  apt_content
}

@test "a maker's source stays while another installed package is updated from it" {
  helper_setup; vendor_repo; maker_list
  rm -f "$WORK"/v/site/pool/*; for p in maker-app maker-cli; do tiny_deb $p 1 '' "$WORK/v/site/pool/${p}_1_amd64.deb"; done; vendor_publish
  j=$(hub InstallDeb s maker-app | jobid); r=$(wait_job "$j"); echo "$r"; [ "$r" = "true " ]
  apt-get update -qq; apt-get install -y -qq maker-cli >/dev/null
  j=$(hub RemoveDeb s maker-app | jobid); r=$(wait_job "$j"); echo "$r"; [[ $r == "true "* ]]
  not_installed maker-app
  apt-cache policy maker-cli | grep -q 'http://127.0.0.4:8770'
  [ -e /etc/apt/preferences.d/roninhub-maker-app.pref ]
  [ -s /var/lib/roninhub/keys/maker-app.gpg ]
  apt_content
  # back again: its record names the source that was still there
  j=$(hub InstallDeb s maker-app | jobid); r=$(wait_job "$j"); echo "$r"; [ "$r" = "true " ]
  grep -qx /etc/apt/sources.list.d/roninhub-maker-app.sources /var/lib/roninhub/files/maker-app
  dpkg --purge maker-cli >/dev/null
}

# Steam (VM, 27 Dec): its source goes with its package, and steam-libs, which it recommends, stays.
@test "nothing of RoninHub's stays for a maker's source that went with its app, though a package from it stays" {
  helper_setup; vendor_repo; maker_list; vendor_deb 1.0 'Recommends: maker-libs\n'
  tiny_deb maker-libs 1 '' "$WORK/v/site/pool/maker-libs_1_amd64.deb"; vendor_publish
  j=$(hub InstallDeb s maker-app | jobid); r=$(wait_job "$j"); echo "$r"; [ "$r" = "true " ]
  dpkg -s maker-libs | grep -q '^Status: install ok installed'
  [ "$(grep -l 127.0.0.4 /etc/apt/sources.list.d/*)" = /etc/apt/sources.list.d/maker-app.list ]
  [ -e /etc/apt/preferences.d/roninhub-maker-app.pref ]
  install -D -m 644 "$WORK/v/maker.pgp" /var/lib/roninhub/keys/maker-app.gpg   # as a renewed key leaves it
  j=$(hub RemoveDeb s maker-app | jobid); r=$(wait_job "$j"); echo "$r"; [[ $r == "true "* ]]
  not_installed maker-app
  dpkg -s maker-libs | grep -q '^Status: install ok installed'
  [ ! -e /etc/apt/sources.list.d/maker-app.list ]
  ls /etc/apt/preferences.d /var/lib/roninhub/keys
  [ ! -e /etc/apt/preferences.d/roninhub-maker-app.pref ]
  [ ! -e /var/lib/roninhub/keys/maker-app.gpg ]
  apt_content
  dpkg --purge maker-libs >/dev/null
}

@test "an app that couldn't be removed keeps its maker's source, its limits and its key" {
  helper_setup; vendor_repo; maker_list
  d=$(mktemp -d); mkdir "$d/DEBIAN"; rm -f "$WORK"/v/site/pool/*
  printf 'Package: maker-app\nVersion: 1\nArchitecture: all\nMaintainer: Maker <m@example.org>\nDescription: test\n test\n' > "$d/DEBIAN/control"
  printf '#!/bin/sh\n[ ! -e /tmp/maker-app-stays ]\n' > "$d/DEBIAN/prerm"; chmod 755 "$d/DEBIAN/prerm"
  dpkg-deb --root-owner-group -b "$d" "$WORK/v/site/pool/maker-app_1_all.deb" >/dev/null; vendor_publish
  j=$(hub InstallDeb s maker-app | jobid); r=$(wait_job "$j"); echo "$r"; [ "$r" = "true " ]
  touch /tmp/maker-app-stays
  j=$(hub RemoveDeb s maker-app | jobid); r=$(wait_job "$j"); echo "$r"; [[ $r == "false "* ]]
  rm /tmp/maker-app-stays
  [ -s /etc/apt/sources.list.d/roninhub-maker-app.sources ]
  [ -s /etc/apt/preferences.d/roninhub-maker-app.pref ]
  [ -s /var/lib/roninhub/keys/maker-app.gpg ]
  apt_content
  j=$(hub RemoveDeb s maker-app | jobid); r=$(wait_job "$j"); echo "$r"; [[ $r == "true "* ]]
  [ -z "$(ls /etc/apt/sources.list.d/roninhub-maker-app.sources /etc/apt/preferences.d/roninhub-maker-app.pref /var/lib/roninhub/keys/maker-app.gpg 2>/dev/null)" ]
}

@test "a maker's source the person had before its app stays when the app is removed, and a second one never joins it" {
  helper_setup; vendor_repo; maker_list
  rm -f "$WORK"/v/site/pool/*; tiny_deb maker-app 1.0 '' "$WORK/v/site/pool/maker-app_1.0_amd64.deb"; vendor_publish
  cp "$WORK/v/maker.pgp" /usr/share/keyrings/mine.pgp
  echo "deb [arch=amd64 signed-by=/usr/share/keyrings/mine.pgp] http://127.0.0.4:8770 stable main" > /etc/apt/sources.list.d/mine.list
  apt_content
  j=$(hub InstallDeb s maker-app | jobid); r=$(wait_job "$j"); echo "$r"; [ "$r" = "true " ]
  [ "$(grep -l 127.0.0.4 /etc/apt/sources.list.d/*)" = /etc/apt/sources.list.d/mine.list ]
  apt_content
  # its server down: the rest of the system still checks for updates
  kill "$(cat "$WORK/vendor.pid")"
  j=$(hub Refresh | jobid); r=$(wait_job "$j"); echo "$r"; [[ $r == "true "* ]]
  grep -q '^/etc/apt/sources.list.d/mine.list' /var/lib/roninhub/skipped
  j=$(hub RemoveDeb s maker-app | jobid); r=$(wait_job "$j"); echo "$r"; [[ $r == "true "* ]]
  not_installed maker-app
  [ -s /etc/apt/sources.list.d/mine.list ]; [ -s /usr/share/keyrings/mine.pgp ]
  [ ! -e /var/lib/roninhub/sources-from-before/maker-app ]
  [ -z "$(ls /etc/apt/preferences.d/roninhub-* 2>/dev/null)" ]
}

# Owner, 26 Dec: a maker's key is renewed by itself, never by hand.
@test "a maker that signs with a new key: RoninHub gets it from its site, to install its app and to keep updating it" {
  helper_setup; vendor_repo; maker_list ', "keyUrl": "http://127.0.0.4:8770/key.asc"'
  rm -f "$WORK"/v/site/pool/*; tiny_deb maker-app 1.0 '' "$WORK/v/site/pool/maker-app_1.0_amd64.deb"
  other_key() {  # signs with a key of its own from here on; what the maker publishes is said apart
    rm -rf "$WORK/v/gpg"; install -d -m 700 "$WORK/v/gpg"
    GNUPGHOME=$WORK/v/gpg gpg --batch --quiet --pinentry-mode loopback --passphrase '' --quick-gen-key "Maker $1" ed25519 sign 1d
  }
  publishes() { GNUPGHOME=$WORK/v/gpg gpg --batch --armor --export > "$WORK/v/site/key.asc"; chmod 644 "$WORK/v/site/key.asc"; }
  publishes
  # someone else's signature, and the maker still publishes its own key: nothing goes in
  other_key someone; vendor_publish
  j=$(hub InstallDeb s maker-app | jobid); r=$(wait_job "$j"); echo "$r"; [[ $r == "false "*"isn't signed by Maker"* ]]
  not_installed maker-app; [ ! -e /var/lib/roninhub/keys/maker-app.gpg ]; [ ! -e /var/lib/roninhub/vendor ]
  # the maker's new key
  publishes
  j=$(hub InstallDeb s maker-app | jobid); r=$(wait_job "$j"); echo "$r"; [ "$r" = "true " ]
  cmp /var/lib/roninhub/keys/maker-app.gpg <(gpg --dearmor < "$WORK/v/site/key.asc")
  grep -qx 'Signed-By: /var/lib/roninhub/keys/maker-app.gpg' /etc/apt/sources.list.d/roninhub-maker-app.sources
  apt_content
  # another one, with the app installed: the next check gets it, and finds the update
  other_key third; publishes; tiny_deb maker-app 1.1 '' "$WORK/v/site/pool/maker-app_1.1_amd64.deb"; vendor_publish
  j=$(hub Refresh | jobid); r=$(wait_job "$j"); echo "$r"; [[ $r == "true "* ]]
  [ ! -s /var/lib/roninhub/skipped ]; [ ! -e /var/lib/roninhub/vendor ]
  roninhub --cli updates | grep -qP '^maker-app\tdeb\t'
  apt_content
  # and one nobody published: that source is left out, the rest of the system is checked
  other_key fourth; vendor_publish
  j=$(hub Refresh | jobid); r=$(wait_job "$j"); echo "$r"; [[ $r == "true "* ]]
  grep -qxP "/etc/apt/sources.list.d/roninhub-maker-app.sources\tits signature isn't valid" /var/lib/roninhub/skipped
  j=$(hub RemoveDeb s maker-app | jobid); r=$(wait_job "$j"); echo "$r"; [[ $r == "true "* ]]
  [ ! -e /var/lib/roninhub/keys/maker-app.gpg ]
  apt_content
}

# new_key <who>: the maker signs with another key from here on, and publishes it
new_key() {
  rm -rf "$WORK/v/gpg"; install -d -m 700 "$WORK/v/gpg"
  GNUPGHOME=$WORK/v/gpg gpg --batch --quiet --pinentry-mode loopback --passphrase '' --quick-gen-key "Maker $1" ed25519 sign 1d
  GNUPGHOME=$WORK/v/gpg gpg --batch --armor --export > "$WORK/v/site/key.asc"; chmod 644 "$WORK/v/site/key.asc"; vendor_publish
}

@test "a key an app's own scripts wrote is renewed too, as text or not, when the app missed the update that brought it" {
  helper_setup; vendor_repo; maker_list ', "keyUrl": "http://127.0.0.4:8770/key.asc"'
  for ext in gpg asc; do
    text=; [ $ext = gpg ] || text=--armor
    GNUPGHOME=$WORK/v/gpg gpg --batch --export > /usr/share/roninhub/keys/maker.pgp
    GNUPGHOME=$WORK/v/gpg gpg --batch $text --export > "$WORK/first.$ext"; chmod 644 "$WORK/first.$ext"
    d=$(mktemp -d); mkdir -p "$d/DEBIAN"
    printf 'Package: maker-app\nVersion: 1\nArchitecture: all\nMaintainer: Maker <m@example.org>\nDescription: test\n test\n' > "$d/DEBIAN/control"
    printf '#!/bin/sh\ncp %s /usr/share/keyrings/maker-app.%s\necho "deb [signed-by=/usr/share/keyrings/maker-app.%s] http://127.0.0.4:8770 stable main" > /etc/apt/sources.list.d/maker-app.list\n' "$WORK/first.$ext" $ext $ext > "$d/DEBIAN/postinst"
    chmod 755 "$d/DEBIAN/postinst"; rm -f "$WORK"/v/site/pool/*; dpkg-deb --root-owner-group -b "$d" "$WORK/v/site/pool/maker-app_1_all.deb" >/dev/null; vendor_publish
    j=$(hub InstallDeb s maker-app | jobid); r=$(wait_job "$j"); echo "$ext $r"; [ "$r" = "true " ]
    apt_content
    new_key "new $ext"
    j=$(hub Refresh | jobid); r=$(wait_job "$j"); echo "$ext $r"; [[ $r == "true "* ]]
    [ ! -s /var/lib/roninhub/skipped ]
    ! cmp -s "$WORK/first.$ext" /usr/share/keyrings/maker-app.$ext || false
    [ "$(head -c 10 /usr/share/keyrings/maker-app.$ext | grep -ac -- '-----BEGIN')" = $([ $ext = asc ] && echo 1 || echo 0) ]
    apt_content
    j=$(hub RemoveDeb s maker-app | jobid); r=$(wait_job "$j"); echo "$ext $r"; [[ $r == "true "* ]]
    [ ! -e /usr/share/keyrings/maker-app.$ext ]; [ ! -e /var/lib/roninhub/keys/maker-app.gpg ]
  done
}

# Vivaldi's, Element's and Opera's keys end in 2027: they are made longer, and the same key signs.
@test "a maker's key that ran out and was made longer is renewed, to install its app and to keep updating it" {
  helper_setup; vendor_repo; maker_list ', "keyUrl": "http://127.0.0.4:8770/key.asc"'
  rm -rf "$WORK/v/gpg"; install -d -m 700 "$WORK/v/gpg"
  g() { GNUPGHOME=$WORK/v/gpg gpg --batch --quiet --pinentry-mode loopback --passphrase '' "$@"; }
  g --faked-system-time "$(date -u -d '-3 days' +%Y%m%dT%H%M%S)!" --quick-gen-key Maker ed25519 sign 2d
  g --export > /usr/share/roninhub/keys/maker.pgp
  g --quick-set-expire "$(g --list-keys --with-colons | awk -F: '$1=="fpr"{print $10;exit}')" 30d
  g --export > "$WORK/v/longer.gpg"; g --armor --export > "$WORK/v/site/key.asc"; chmod 644 "$WORK/v/site/key.asc"
  rm -f "$WORK"/v/site/pool/*; tiny_deb maker-app 1.0 '' "$WORK/v/site/pool/maker-app_1.0_amd64.deb"; vendor_publish
  j=$(hub InstallDeb s maker-app | jobid); r=$(wait_job "$j"); echo "$r"; [ "$r" = "true " ]
  cmp /var/lib/roninhub/keys/maker-app.gpg "$WORK/v/longer.gpg"
  # the PC still has the one that ran out
  cp /usr/share/roninhub/keys/maker.pgp /var/lib/roninhub/keys/maker-app.gpg
  run apt-get update; echo "$output"; [[ "$output" == *"Expired on"* ]]
  j=$(hub Refresh | jobid); r=$(wait_job "$j"); echo "$r"; [[ $r == "true "* ]]
  [ ! -s /var/lib/roninhub/skipped ]
  apt_content
}

# Edge and VS Code: one maker, one server, one key file.
@test "two apps of one maker: a new key for one's source leaves the other's alone, and one stays updated without the other" {
  helper_setup; vendor_repo
  cat > /usr/share/roninhub/vendor-apps.json <<EOF
{"apps": [{"app": "org.roninos.TestApp", "name": "Maker App", "vendor": "Maker", "package": "maker-app", "keyUrl": "http://127.0.0.4:8770/key.asc",
           "url": "http://127.0.0.4:8770", "suite": "stable", "component": "main", "keyring": "maker.pgp"},
          {"app": "org.roninos.TestTwo", "name": "Maker Two", "vendor": "Maker", "package": "maker-two", "keyUrl": "http://127.0.0.4:8770/key.asc",
           "url": "http://127.0.0.4:8770/two", "suite": "stable", "component": "main", "keyring": "maker.pgp"}]}
EOF
  rm -f "$WORK"/v/site/pool/*; tiny_deb maker-two 1 '' "$WORK/v/site/pool/maker-two_1_amd64.deb"; vendor_publish
  mkdir "$WORK/v/site/two"; mv "$WORK/v/site/pool" "$WORK/v/site/dists" "$WORK/v/site/two/"; mkdir "$WORK/v/site/pool"
  tiny_deb maker-app 1 '' "$WORK/v/site/pool/maker-app_1_amd64.deb"; vendor_publish
  for p in maker-app maker-two; do j=$(hub InstallDeb s $p | jobid); r=$(wait_job "$j"); echo "$r"; [ "$r" = "true " ]; done
  apt_content
  tiny_deb maker-app 2 '' "$WORK/v/site/pool/maker-app_2_amd64.deb"; new_key other
  j=$(hub Refresh | jobid); r=$(wait_job "$j"); echo "$r"; [[ $r == "true "* ]]
  [ ! -s /var/lib/roninhub/skipped ]
  apt_content
  j=$(hub RemoveDeb s maker-two | jobid); r=$(wait_job "$j"); echo "$r"; [[ $r == "true "* ]]
  not_installed maker-two
  [ "$(ls /var/lib/roninhub/keys)" = maker-app.gpg ]
  [ "$(cd /etc/apt; ls sources.list.d/roninhub-* preferences.d/roninhub-* | xargs)" = "preferences.d/roninhub-maker-app.pref sources.list.d/roninhub-maker-app.sources" ]
  apt_content
  roninhub --cli updates | grep -qP '^maker-app\tdeb\t'
}

# VS Code's key file may be another Microsoft source's of the person too.
@test "a key file another source uses too is left as it is, and the app's source gets the new key in its own" {
  helper_setup; vendor_repo; maker_list ', "keyUrl": "http://127.0.0.4:8770/key.asc"'
  d=$(mktemp -d); mkdir -p "$d/DEBIAN"
  printf 'Package: maker-app\nVersion: 1\nArchitecture: all\nMaintainer: Maker <m@example.org>\nDescription: test\n test\n' > "$d/DEBIAN/control"
  printf '#!/bin/sh\ncp /usr/share/roninhub/keys/maker.pgp /usr/share/keyrings/maker-app.gpg; chmod 644 /usr/share/keyrings/maker-app.gpg\necho "deb [signed-by=/usr/share/keyrings/maker-app.gpg] http://127.0.0.4:8770 stable main" > /etc/apt/sources.list.d/maker-app.list\n' > "$d/DEBIAN/postinst"
  chmod 755 "$d/DEBIAN/postinst"; rm -f "$WORK"/v/site/pool/*; dpkg-deb --root-owner-group -b "$d" "$WORK/v/site/pool/maker-app_1_all.deb" >/dev/null; vendor_publish
  j=$(hub InstallDeb s maker-app | jobid); r=$(wait_job "$j"); echo "$r"; [ "$r" = "true " ]
  mkdir "$WORK/v/site/two"; cp -a "$WORK/v/site/dists" "$WORK/v/site/pool" "$WORK/v/site/two/"
  echo "deb [signed-by=/usr/share/keyrings/maker-app.gpg] http://127.0.0.4:8770/two stable main" > /etc/apt/sources.list.d/mine-two.list
  apt_content
  new_key other
  j=$(hub Refresh | jobid); r=$(wait_job "$j"); echo "$r"; [[ $r == "true "* ]]
  [ ! -s /var/lib/roninhub/skipped ]
  cmp /usr/share/keyrings/maker-app.gpg "$WORK/v/maker.pgp"
  grep -qx 'deb \[signed-by=/var/lib/roninhub/keys/maker-app.gpg\] http://127.0.0.4:8770 stable main' /etc/apt/sources.list.d/maker-app.list
  apt_content
  # another app's scripts delete its source and its key (VSCodium's do that to VS Code's)
  rm /etc/apt/sources.list.d/maker-app.list /etc/apt/sources.list.d/mine-two.list /usr/share/keyrings/maker-app.gpg
  j=$(hub Refresh | jobid); r=$(wait_job "$j"); echo "$r"; [[ $r == "true "* ]]
  [ "$(grep -l 127.0.0.4 /etc/apt/sources.list.d/*)" = /etc/apt/sources.list.d/roninhub-maker-app.sources ]
  apt_content
}

@test "a source the person had before its app: RoninHub leaves its key alone, and Updates says what to do" {
  helper_setup; vendor_repo; maker_list ', "keyUrl": "http://127.0.0.4:8770/key.asc"'
  rm -f "$WORK"/v/site/pool/*; tiny_deb maker-app 1.0 '' "$WORK/v/site/pool/maker-app_1.0_amd64.deb"; vendor_publish
  cp "$WORK/v/maker.pgp" /usr/share/keyrings/mine.gpg
  echo "deb [arch=amd64 signed-by=/usr/share/keyrings/mine.gpg] http://127.0.0.4:8770 stable main" > /etc/apt/sources.list.d/mine.list
  j=$(hub InstallDeb s maker-app | jobid); r=$(wait_job "$j"); echo "$r"; [ "$r" = "true " ]
  new_key other
  j=$(hub Refresh | jobid); r=$(wait_job "$j"); echo "$r"; [[ $r == "true "* ]]
  cmp /usr/share/keyrings/mine.gpg "$WORK/v/maker.pgp"
  grep -qxP "/etc/apt/sources.list.d/mine.list\tits signature isn't valid. You added this source, so RoninHub doesn't change its key. Set it up again from its maker's site" /var/lib/roninhub/skipped
}

# 1Password's scripts write its source and its key, and leave them when it is purged.
@test "the source and the key a maker's scripts wrote go when its app is removed" {
  helper_setup; vendor_repo; maker_list
  d=$(mktemp -d); mkdir -p "$d/DEBIAN" "$d/usr/share/maker-app"; cp "$WORK/v/maker.pgp" "$d/usr/share/maker-app/maker-new.gpg"
  printf 'Package: maker-app\nVersion: 2\nArchitecture: all\nMaintainer: Maker <m@example.org>\nDescription: test\n test\n' > "$d/DEBIAN/control"
  cat > "$d/DEBIAN/postinst" <<'EOF'
#!/bin/sh
cp /usr/share/maker-app/maker-new.gpg /usr/share/keyrings/maker-new.gpg
echo "deb [signed-by=/usr/share/keyrings/maker-new.gpg] http://127.0.0.4:8770 stable main" > /etc/apt/sources.list.d/maker-scripts.list
EOF
  chmod 755 "$d/DEBIAN/postinst"; rm -f "$WORK"/v/site/pool/*
  dpkg-deb --root-owner-group -b "$d" "$WORK/v/site/pool/maker-app_2_all.deb" >/dev/null; vendor_publish
  j=$(hub InstallDeb s maker-app | jobid); r=$(wait_job "$j"); echo "$r"; [ "$r" = "true " ]
  [ "$(grep -l 127.0.0.4 /etc/apt/sources.list.d/*)" = /etc/apt/sources.list.d/maker-scripts.list ]
  apt_content
  j=$(hub RemoveDeb s maker-app | jobid); r=$(wait_job "$j"); echo "$r"; [[ $r == "true "* ]]
  not_installed maker-app
  [ ! -e /etc/apt/sources.list.d/maker-scripts.list ]
  [ ! -e /usr/share/keyrings/maker-new.gpg ]
  apt_content
}

# The source the app's own scripts wrote before (a first try that failed halfway, the app taken out in a terminal)
# passed for one the person had: it stayed when the app went, and its key was never renewed.
@test "the source a maker's app wrote before is not taken for the person's when it is put in again" {
  helper_setup; vendor_repo; maker_list
  d=$(mktemp -d); mkdir -p "$d/DEBIAN" "$d/usr/share/maker-app"; cp "$WORK/v/maker.pgp" "$d/usr/share/maker-app/maker-new.gpg"
  printf 'Package: maker-app\nVersion: 2\nArchitecture: all\nMaintainer: Maker <m@example.org>\nDescription: test\n test\n' > "$d/DEBIAN/control"
  cat > "$d/DEBIAN/postinst" <<'SH'
#!/bin/sh
cp /usr/share/maker-app/maker-new.gpg /usr/share/keyrings/maker-new.gpg
echo "deb [signed-by=/usr/share/keyrings/maker-new.gpg] http://127.0.0.4:8770 stable main" > /etc/apt/sources.list.d/maker-scripts.list
[ ! -e /var/tmp/maker-app-fails ]
SH
  chmod 755 "$d/DEBIAN/postinst"; rm -f "$WORK"/v/site/pool/*
  dpkg-deb --root-owner-group -b "$d" "$WORK/v/site/pool/maker-app_2_all.deb" >/dev/null; vendor_publish
  for before in "a try that failed halfway" "the app taken out in a terminal"; do
    echo "== $before"
    if [ "$before" = "a try that failed halfway" ]; then
      touch /var/tmp/maker-app-fails
      j=$(hub InstallDeb s maker-app | jobid); r=$(wait_job "$j"); echo "$r"; rm /var/tmp/maker-app-fails; [[ $r == "false "* ]]
    else
      j=$(hub InstallDeb s maker-app | jobid); r=$(wait_job "$j"); echo "$r"; [ "$r" = "true " ]
      apt-get remove -y -qq maker-app >/dev/null
    fi
    [ -s /etc/apt/sources.list.d/maker-scripts.list ]
    j=$(hub InstallDeb s maker-app | jobid); r=$(wait_job "$j"); echo "$r"; [ "$r" = "true " ]
    echo "taken for the person's: $(cat /var/lib/roninhub/sources-from-before/maker-app 2>/dev/null)"
    j=$(hub RemoveDeb s maker-app | jobid); r=$(wait_job "$j"); echo "$r"; [[ $r == "true "* ]]
    not_installed maker-app
    [ ! -e /etc/apt/sources.list.d/maker-scripts.list ]
    [ ! -e /usr/share/keyrings/maker-new.gpg ]
    apt_content
  done
}

@test "an app whose extras can't live with what is installed goes in without them, and RoninHub says that, not that they couldn't be downloaded" {
  helper_setup; vendor_repo
  vendor_deb 1.0 'Recommends: maker-libs\n'
  # only the maker's source has it, known once the app is in
  tiny_deb maker-libs 1 '' "$WORK/v/site/pool/maker-libs_1_amd64.deb"; vendor_publish
  dpkg -P maker-libs >/dev/null 2>&1 || true      # an earlier test leaves it in
  tiny_deb solo-tool 1 'Conflicts: maker-libs\n' "$WORK/solo.deb"; dpkg -i "$WORK/solo.deb" >/dev/null
  j=$(hub Refresh | jobid); [[ $(wait_job "$j") == "true "* ]]
  j=$(hub InstallDeb s maker-app | jobid); r=$(wait_job "$j"); echo "$r"
  [ "$r" = "true maker-app is installed, without some extra software it recommends, because that doesn't get along with what you already have." ]
  dpkg -s maker-app | grep -q '^Status: install ok installed'
  dpkg -s solo-tool | grep -q '^Status: install ok installed'
  not_installed maker-libs
  dpkg -P maker-app solo-tool >/dev/null
}

@test "a maker's .deb with another key, unsigned, changed or unreachable is not installed, and RoninHub says why" {
  helper_setup; vendor_repo
  # whatever the system allows, RoninHub takes nothing unsigned
  printf 'Acquire::AllowInsecureRepositories "true";\nAPT::Get::AllowUnauthenticated "true";\n' > /etc/apt/apt.conf.d/99loose
  refused() {  # <the message>
    j=$(hub InstallDeb s maker-app | jobid); r=$(wait_job "$j"); echo "$r"
    [ "$r" = "false $1" ]
    not_installed maker-app
    [ ! -e /var/lib/roninhub/vendor ]
    [ -z "$(ls -A /var/lib/roninhub/spool 2>/dev/null)" ]
  }
  theirs="Couldn't install Maker App: what Maker's server sent isn't signed by Maker, so nothing was installed. Try again later."
  cp /usr/share/keyrings/roninos-archive-keyring.pgp /usr/share/roninhub/keys/maker.pgp
  refused "$theirs"
  install -m 644 "$WORK/v/maker.pgp" /usr/share/roninhub/keys/maker.pgp
  vendor_publish none
  refused "$theirs"
  # the file changed after the lists were signed: longer, then of the same length
  vendor_publish
  cp "$WORK/v/site/pool/maker-app_1.0_all.deb" "$WORK/v/good.deb"
  echo x >> "$WORK/v/site/pool/maker-app_1.0_all.deb"
  refused "$theirs"
  cp "$WORK/v/good.deb" "$WORK/v/site/pool/maker-app_1.0_all.deb"
  printf 'X' | dd of="$WORK/v/site/pool/maker-app_1.0_all.deb" bs=1 seek=300 conv=notrunc status=none
  refused "$theirs"
  kill "$(cat "$WORK/vendor.pid")"; sleep 0.5
  refused "Couldn't install Maker App: Maker's server isn't answering. Try again later."
  sed -i 's|http://127.0.0.4:8770|http://maker.invalid|' /usr/share/roninhub/vendor-apps.json
  refused "Couldn't install Maker App. Check your internet connection and try again."
  # the caller gives a name, nothing else: one that isn't in the list is refused
  run hub InstallDeb s maker-app-extra
  [ "$status" -ne 0 ]
  [[ "$output" == *"maker-app-extra isn't a RoninOS app."* ]]
}

@test "a maker's own .deb is what installs by default for an app Flathub's catalogue has, unless its Flatpak is there" {
  helper_setup; vendor_repo; flatpak_setup
  unset RONINHUB_DPKG_STATUS
  run roninhub --cli install org.roninos.TestApp
  echo "$output"
  [ "$status" -eq 0 ]
  dpkg -s maker-app | grep -q '^Status: install ok installed'
  roninhub --cli installed | grep -qP '^org.roninos.TestApp\tdeb\t1.0$'
  run roninhub --cli remove org.roninos.TestApp
  echo "$output"
  [ "$status" -eq 0 ]
  not_installed maker-app
  # the owner's case: the Flatpak, removed, then the .deb
  run roninhub --cli install org.roninos.TestApp flatpak
  [ "$status" -eq 0 ]
  roninhub --cli installed | grep -qP '^org.roninos.TestApp\tflatpak\t'
  run roninhub --cli remove org.roninos.TestApp
  [ "$status" -eq 0 ]
  not_installed maker-app
  run roninhub --cli install org.roninos.TestApp
  [ "$status" -eq 0 ]
  dpkg -s maker-app | grep -q '^Status: install ok installed'
}

# independent audit of main 2026-12-16: between a driver change's apt runs apt is idle but the job
# goes on; a call that looked only at apt (Refresh, InstallDeb...) slipped into that gap and took
# over apt's handler. Every call is turned away with Busy() (apt, a job, or a repair).
@test "no helper call checks only whether apt runs before taking apt" {
  run grep -n -A1 'if (m_apt.isRunning())' packages/roninhub/src/helper/service.cpp
  echo "$output"
  ! grep -q 'reject(QStringLiteral("Busy")' <<< "$output" || false
  grep -c 'if (Busy())' packages/roninhub/src/helper/service.cpp
  [ "$(grep -c 'if (Busy())' packages/roninhub/src/helper/service.cpp)" -ge 9 ]
}

# independent audit of main 2026-12-16: the staged update pointed at sources-ok.d as it is now; a
# refresh between the download and the restart rewrote it without the conflict's skip, so the
# restart's full-upgrade --no-download failed ("Part of the update couldn't be installed"), every
# cycle. The download keeps its own copy of the sources it used, as it does of the package lists.
@test "a refresh between the download and the restart doesn't undo a skipped source" {
  # this container's apt deletes the downloaded packages after every update; RoninOS's keeps them
  rm -f /etc/apt/apt.conf.d/docker-clean
  helper_setup; ext_repo
  j=$(hub Refresh | jobid); [[ $(wait_job "$j") == "true "* ]]
  j=$(hub InstallDeb s app-dummy | jobid); [[ $(wait_job "$j") == "true "* ]]
  j=$(hub InstallFile s "$WORK/files/ext-app_1.0_all.deb" | jobid); [[ $(wait_job "$j") == "true "* ]]
  roninos_publish_dummy_11
  rm "$WORK"/ext/repo/*.deb; ext_publish 1.2 libdoesnotexist1; cp "$WORK/ext/ext-app_1.2_all.deb" "$WORK/ext/repo/"
  APT_PUBLISH="local:$WORK/ext/site" tools/publish-apt.sh "$WORK/ext/repo" batch-20261209-12 >/dev/null
  j=$(hub Refresh | jobid); [[ $(wait_job "$j") == "true "* ]]
  # review of lab/roninhub-audit8: a copy of the sources that fails stops the download, never a
  # staged update missing a source (a file where the copy goes stands for a full disk)
  touch /var/lib/roninhub/staged-sources.d.new
  run hub DownloadUpgrades as 0
  echo "$output"
  [ "$status" -ne 0 ]
  [[ "$output" == *"Make some space on the disk"* ]]
  [ ! -s /var/lib/roninhub/staged ]
  rm -f /var/lib/roninhub/staged-sources.d.new
  j=$(hub DownloadUpgrades as 0 | jobid); [[ $(wait_job "$j") == "true "* ]]
  grep -qx 'app-dummy 1.1' /var/lib/roninhub/staged
  grep -qP "^/etc/apt/sources.list.d/ext-app.list\t" /var/lib/roninhub/skipped
  # the timer's check, before the restart
  j=$(hub Refresh | jobid); [[ $(wait_job "$j") == "true "* ]]
  mkdir -p "$WORK/stub" "$WORK/power"
  printf '#!/bin/sh\necho "systemctl $*" >> %s/stub.log\n' "$WORK" > "$WORK/stub/systemctl"; chmod 755 "$WORK/stub/systemctl"
  ln -s /var/lib/roninhub "$WORK/system-update"
  PATH=$WORK/stub:$PATH RONINHUB_SYSTEM_UPDATE=$WORK/system-update RONINHUB_POWER_DIR=$WORK/power /usr/libexec/roninhub-offline-update
  cat /var/lib/roninhub/offline-result
  [ "$(cat /var/lib/roninhub/offline-result)" = ok ]
  dpkg -s app-dummy | grep -q '^Version: 1.1$'
  dpkg -s ext-app | grep -q '^Version: 1.0$'
}

@test "external sources are listed and removing one asks for the password" {
  helper_setup; ext_repo
  j=$(hub Refresh | jobid); [[ $(wait_job "$j") == "true "* ]]
  j=$(hub InstallFile s "$WORK/files/ext-app_1.0_all.deb" | jobid); [[ $(wait_job "$j") == "true "* ]]
  mkdir -p /etc/apt/keyrings; cp "$WORK/key.pgp" /etc/apt/keyrings/other.pgp
  echo "deb [signed-by=/etc/apt/keyrings/other.pgp] http://127.0.0.1:9/other ./" > /etc/apt/sources.list.d/other.list
  roninhub --cli sources | grep -qP '^other\thttp://127.0.0.1:9/other\t/etc/apt/sources.list.d/other.list$'
  # same password rule as a downloaded .deb: every time (fifth audit)
  grep -A3 '<action id="org.roninos.hub.install-file">' /usr/share/polkit-1/actions/org.roninos.hub.policy | grep -q '<allow_active>auth_admin</allow_active>'
  run runuser -u tester -- busctl --system call org.roninos.Hub1 /org/roninos/Hub1 org.roninos.Hub1 RemoveSource s /etc/apt/sources.list.d/other.list
  [ "$status" -ne 0 ]
  [[ "$output" == *"This needs an administrator's password, which wasn't given."* ]]
  [ -f /etc/apt/sources.list.d/other.list ]
  # only external sources, only by their own path
  for p in /etc/apt/sources.list.d/roninos-test.list /etc/apt/sources.list.d/../sources.list.d/other.list /etc/passwd /etc/apt/sources.list.d/missing.list; do
    run hub RemoveSource s "$p"
    [ "$status" -ne 0 ]; [[ "$output" == *"This isn't an app source RoninHub can remove."* ]]
  done
  ln -s /etc/apt/sources.list.d/roninos-test.list /etc/apt/sources.list.d/link.list
  run hub RemoveSource s /etc/apt/sources.list.d/link.list
  [ "$status" -ne 0 ]; rm /etc/apt/sources.list.d/link.list
  [ -f /etc/apt/sources.list.d/roninos-test.list ]; [ -f /etc/passwd ]
  # an unowned keyring goes with its source; one a package owns stays
  j=$(hub RemoveSource s /etc/apt/sources.list.d/other.list | jobid); [[ $(wait_job "$j") == "true "* ]]
  [ ! -e /etc/apt/sources.list.d/other.list ]; [ ! -e /etc/apt/keyrings/other.pgp ]
  run roninhub --cli remove-source /etc/apt/sources.list.d/ext-app.list
  [ "$status" -eq 0 ]
  [ ! -e /etc/apt/sources.list.d/ext-app.list ]; [ -f /usr/share/keyrings/ext-app.pgp ]
  ! roninhub --cli sources | grep -q ext-app || false
  roninhub --cli library | grep -qP "^ext-app\t.*\tUpdates from the developer's website$"
}

@test "the offline update and the boot repair are installed and enabled" {
  apt-get install -y -qq "$(readlink -f "$DEBS"/roninhub_*_amd64.deb)" >/dev/null
  [ -x /usr/libexec/roninhub-offline-update ]
  [ -x /usr/libexec/roninhub-boot-repair ]
  u=/usr/lib/systemd/system/roninhub-offline-update.service
  grep -qx 'ExecStart=/usr/libexec/roninhub-offline-update' "$u"
  grep -qx 'WantedBy=system-update.target' "$u"
  grep -qx 'DefaultDependencies=no' "$u"
  grep -qx 'ConditionPathExists=/system-update' "$u"
  b=/usr/lib/systemd/system/roninhub-boot-repair.service
  grep -qx 'ExecStart=/usr/libexec/roninhub-boot-repair' "$b"
  grep -q '^Before=.*greetd.service' "$b"
  [ -L /etc/systemd/system/system-update.target.wants/roninhub-offline-update.service ]
  [ -L /etc/systemd/system/multi-user.target.wants/roninhub-boot-repair.service ]
}

@test "the looks: Frame (full bar and dock) is the default and first, Modern is the centre island; none turns Overview on" {
  # owner 23 Dec: Frame is the default, with a 3 px frame; the default until then is Modern, in its place.
  # owner 2026-12-11: no Overview, the Windows key opens the launcher.
  apt-get install -y -qq "$(readlink -f "$DEBS"/roninhub_*_amd64.deb)" jq >/dev/null
  L=/usr/share/roninhub/looks
  [ "$(jq -r .name $L/modern/look.json)" = Modern ]
  [ "$(jq -r .name $L/frame/look.json)" = Frame ]
  [ ! -e $L/ronin ]
  [ "$(for f in $L/*/look.json; do jq -r '"\(.order) \(.name)"' "$f"; done | sort -n | head -n 1)" = "0 Frame" ]
  [ "$(jq -r '.keys.frameThickness' $L/frame/look.json)" = 3 ]
  [ "$(jq -r '.keys.frameEnabled' $L/modern/look.json)" = false ]
  [ "$(jq -r '.keys.frameEnabled' $L/frame/look.json)" = true ]
  [ "$(jq -r '.keys["barConfigs/default"].island' $L/modern/look.json)" = true ]
  for l in $L/*/look.json; do
    [ "$(jq '[.keys | to_entries[] | select(.key | startswith("dockConfigs/")) | .value // {} | .openOnOverview] | any' "$l")" = false ] || { echo "$l"; false; }
  done
}

@test "every text RoninHub shows is plain text, never HTML: names come from files, sources and catalogues" {
  # (audit 2026-12-13: the message bar showed a name read from a file as HTML)
  run python3 - packages/roninhub/qml <<'PY'
import pathlib, re, sys
bad = []
for f in sorted(pathlib.Path(sys.argv[1]).rglob("*.qml")):
    src = f.read_text()
    for m in re.finditer(r"\bText\s*\{", src):
        depth, i = 0, m.end() - 1
        while True:
            c = src[i]
            depth += c == "{"
            depth -= c == "}"
            i += 1
            if depth == 0:
                break
        block = src[m.start():i]
        # nested items are checked on their own: look at this item's own lines only
        own = re.sub(r"\{[^{}]*\}", "", block[block.index("{") + 1:-1]) if block.count("{") > 1 else block
        fmt = re.search(r"textFormat:\s*Text\.(\w+)", own)
        if not fmt or (fmt.group(1) != "PlainText" and "// styled on purpose" not in block):
            bad.append(f"{f.name}:{src.count(chr(10), 0, m.start()) + 1}")
print("\n".join(bad))
sys.exit(1 if bad else 0)
PY
  [ "$status" -eq 0 ] || { echo "Text without textFormat: Text.PlainText: $output"; false; }
}

# Apps on another disk, with the real Flatpak: a folder stands for the disk (this container can't
# mount) and a mountinfo file says whether it is mounted.
@test "apps install, update and are removed on another disk, with their runtime, and wait for it when it is away" {
  apt-get install -y -qq "$(readlink -f "$DEBS"/roninhub_*_amd64.deb)" flatpak ostree busybox-static >/dev/null
  R=$(mktemp -d); tests/fixtures/make-flatpak-repo.sh "$R" 1.0
  D=$(mktemp -d); disk=$D/media/Games; mkdir -p "$disk/RoninOS-apps/flatpak" "$D/state"
  export HOME=$D/home XDG_CACHE_HOME=$D/cache FLATPAK_SYSTEM_DIR=$D/system FLATPAK_USER_DIR=$D/user FLATPAK_CONFIG_DIR=$D/etc
  export RONINHUB_FLATPAK_INSTALLATION=$FLATPAK_SYSTEM_DIR RONINHUB_FLATPAK_USER_INSTALLATION=$FLATPAK_USER_DIR
  export RONINHUB_APT_LISTS=$D/lists RONINHUB_DPKG_STATUS=/nonexistent RONINHUB_STATE_DIR=$D/state
  export RONINHUB_INSTALLATIONS_D=$D/etc/installations.d RONINHUB_MOUNTINFO=$D/mountinfo
  mkdir -p "$HOME" "$D/lists" "$RONINHUB_INSTALLATIONS_D"
  printf '[Installation "roninhub-games"]\nPath=%s\nDisplayName=Games\nStorageType=harddisk\n' "$disk/RoninOS-apps/flatpak" > "$RONINHUB_INSTALLATIONS_D/roninhub-games.conf"
  echo games > "$D/state/apps-disk"
  echo "1 1 8:1 / $disk rw - ext4 /dev/x rw" > "$D/mountinfo"
  flatpak --system remote-add --no-gpg-verify test "file://$R/repo"
  flatpak --installation=roninhub-games remote-add --no-gpg-verify test "file://$R/repo"
  flatpak --system update --appstream >/dev/null 2>&1
  on() { flatpak --installation=roninhub-games list --columns=application; }
  # an app on the main disk stays there, with the same runtime
  flatpak --system install -y --noninteractive test org.roninos.TestPlatform//master >/dev/null 2>&1
  run roninhub --cli install org.roninos.TestApp
  echo "$output"; [ "$status" -eq 0 ]
  on | grep -qx org.roninos.TestApp
  on | grep -qx org.roninos.TestPlatform
  ! flatpak --system list --app --columns=application | grep -q TestApp || false
  roninhub --cli installed | grep -qP '^org.roninos.TestApp\tflatpak\t1.0$'
  # in the app menu, through a link in the person's own folder
  link=$HOME/.local/share/applications/org.roninos.TestApp.desktop
  [ -L "$link" ]; grep -q '^Exec=.*flatpak run' "$link"
  tests/fixtures/make-flatpak-repo.sh "$R" 1.1
  roninhub --cli updates | grep -q '^org.roninos.TestApp'
  run roninhub --cli update-all
  echo "$output"; [ "$status" -eq 0 ]
  roninhub --cli installed | grep -qP '^org.roninos.TestApp\tflatpak\t1.1$'
  # the disk is away: Library still knows the app; nothing is written where the disk was
  mv "$disk" "$D/away"; mkdir "$disk"; : > "$D/mountinfo"
  roninhub --cli installed | grep -qP '^org.roninos.TestApp\tflatpak\t1.1$'
  run roninhub --cli install org.roninos.TestApp
  echo "$output"; [ "$status" -ne 0 ]; [[ "$output" == *"New apps install on Games, which isn't connected."* ]]
  run roninhub --cli updates; [ "$status" -eq 0 ]
  [ -z "$(ls -A "$disk")" ]
  # back: it is removed with the runtime only it used there; the main disk's runtime is not touched
  rmdir "$disk"; mv "$D/away" "$disk"; echo "1 1 8:1 / $disk rw - ext4 /dev/x rw" > "$D/mountinfo"
  run roninhub --cli remove org.roninos.TestApp
  echo "$output"; [ "$status" -eq 0 ]
  [ -z "$(on)" ]
  [ ! -L "$link" ]
  rm -rf "$D" "$R"
}
