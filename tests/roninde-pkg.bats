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
  ! echo "$output" | grep -qx "link .config/hypr/hyprland" || false
}

@test "running twice changes nothing" {
  "$sync"; a=$(cd "$HOME" && find . -printf '%p %l\n' | sort)
  "$sync"; b=$(cd "$HOME" && find . -printf '%p %l\n' | sort)
  [ "$a" = "$b" ]
}

@test "the built package shows the RoninOS logo on the top button and the RoninOS wallpaper, colours unchanged" {
  [ -n "${RONINDE_DEB:-}" ] || skip "set RONINDE_DEB to a built roninde .deb"
  x=$(mktemp -d); dpkg-deb -x "$RONINDE_DEB" "$x"
  q="$x/usr/share/roninde/home/.config/quickshell/ii"
  [ -f "$q/assets/icons/roninos-symbolic.svg" ]
  grep -q 'case "roninos": distroIcon = "roninos-symbolic"' "$q/services/SystemInfo.qml"
  grep -q 'property string topLeftIcon: "distro"' "$q/modules/common/Config.qml"
  grep -q 'property string wallpaperPath: "/usr/share/backgrounds/roninos/RoninOS-Wallpaper-4K-Ronin-Field.png"' "$q/modules/common/Config.qml"
  # Only the wallpaper and the icon: nothing regenerates the theme colours from the wallpaper.
  [ ! -e "$x/usr/bin/roninde-default-wallpaper" ]
  ! grep -q 'switchwall' "$x/usr/share/roninde/home/.config/hypr/hyprland/execs.lua" || false
  dpkg-deb -f "$RONINDE_DEB" Depends | grep -q 'roninos-branding'
}

@test "the built package draws plain circles instead of wavy ones (cookies, sunny, soft burst, flower)" {
  [ -n "${RONINDE_DEB:-}" ] || skip "set RONINDE_DEB to a built roninde .deb"
  x=$(mktemp -d); dpkg-deb -x "$RONINDE_DEB" "$x"
  w="$x/usr/share/roninde/home/.config/quickshell/ii/modules/common/widgets"
  ! grep -nE 'MaterialShapes\.get(Cookie[0-9]+Sided|Sunny|VerySunny|SoftBurst|Flower)\(' "$w/MaterialShape.qml" "$w/MaterialCookie.qml" || false
  grep -q 'roundedPolygon: MaterialShapes.getCircle()' "$w/MaterialCookie.qml"
}

@test "the logo button shows the red RoninOS logo alone, no circle behind it" {
  [ -n "${RONINDE_DEB:-}" ] || skip "set RONINDE_DEB to a built roninde .deb"
  x=$(mktemp -d); dpkg-deb -x "$RONINDE_DEB" "$x"
  b="$x/usr/share/roninde/home/.config/quickshell/ii/modules/ii/bar/widgets/policies/ExpressivePoliciesPanelButton.qml"
  grep -q 'colBackground: "transparent"' "$b"
  grep -q 'colBackgroundHover: "transparent"' "$b"
  grep -q 'RoninOS: red logo, no shape behind it' "$b"
  grep -qE '^ +color: "transparent" // RoninOS: red logo, no shape behind it' "$b"
  grep -qE '^ +colorize: false // RoninOS: the logo keeps its own red' "$b"
}

@test "bar buttons draw their icon straight on the button: no shape inside a circle, no random workspace shapes" {
  [ -n "${RONINDE_DEB:-}" ] || skip "set RONINDE_DEB to a built roninde .deb"
  x=$(mktemp -d); dpkg-deb -x "$RONINDE_DEB" "$x"
  w="$x/usr/share/roninde/home/.config/quickshell/ii/modules/ii/bar/widgets"
  grep -qE '^ +color: "transparent" // RoninOS: icon straight on the button' "$w/power/ExpressivePowerButton.qml"
  grep -qE '^ +colSymbol: palette.colOnBackground' "$w/power/ExpressivePowerButton.qml"
  grep -qE '^ +color: toggled \? "transparent" : Appearance.colors.colSecondaryContainerHover // RoninOS' "$w/dashboard/ExpressiveIconWrapper.qml"
  ! grep -q 'toggled ? widgetPalette.colBackground : Appearance.colors.colOnLayer0' "$w/dashboard/ExpressiveDashboardPanelButton.qml" || false
  c="$x/usr/share/roninde/home/.config/quickshell/ii/modules/common/Config.qml"
  grep -qE '^ +property bool useRandomShapeForActiveIndicator: false' "$c"
}

@test "new installs: glass bar on top with 3 workspaces; full-width glass dock at the bottom with search, apps, player, Shelf and calendar, no logo or pin button; no desktop music widget" {
  [ -n "${RONINDE_DEB:-}" ] || skip "set RONINDE_DEB to a built roninde .deb"
  x=$(mktemp -d); dpkg-deb -x "$RONINDE_DEB" "$x"
  ii="$x/usr/share/roninde/home/.config/quickshell/ii"
  c="$ii/modules/common/Config.qml"
  bar=$(awk '/^ {12}property JsonObject bar: JsonObject \{/{f=1} f&&/^ {12}\}/{exit} f' "$c")
  grep -qE '^ {16}property bool vertical: false' <<<"$bar"
  grep -qE '^ {16}property bool bottom: false' <<<"$bar"
  grep -qE '^ {16}property int barBackgroundStyle: 1' <<<"$bar"
  ws=$(awk '/^ {16}property JsonObject workspaces: JsonObject \{/{f=1} f&&/^ {16}\}/{exit} f' <<<"$bar")
  grep -qE '^ {20}property int shown: 3' <<<"$ws"
  dock=$(awk '/^ {12}property JsonObject dock: JsonObject \{/{f=1} f&&/^ {12}\}/{exit} f' "$c")
  grep -qE '^ {16}property bool enable: true' <<<"$dock"
  grep -qE '^ {16}property bool pinnedOnStartup: true' <<<"$dock"
  grep -qE '^ {16}property string position: "bottom"' <<<"$dock"
  grep -qE '^ {16}property bool showPinButton: false' <<<"$dock"
  grep -qE '^ {16}property bool enableShapeMask: false' <<<"$dock"   # app icons without a circle behind them
  # only apps in the dock (no logo button); Files and Settings are the shell's own windows,
  # pinned by their shell ids so an open one is not shown a second time
  grep -qE '^ {16}property list<string> pinnedApps: \["helium", "shell:filemanager", "org.gnome.Terminal", "shell:settings", "org.roninos.Hub"\]' <<<"$dock"
  grep -qE '^ {16}property string dockStyle: "full_width_concave"' <<<"$dock"   # rounded corners like the bar
  # the wallpaper stays centred: no sideways shift per workspace
  grep -qE '^ {20}property bool enableWorkspace: false' "$c"
  # the bar's circles are dark grey (neutral), not the theme's near-white accent
  [ "$(grep -c 'property string colorMode: "neutral" // RoninOS: dark grey circles' "$c")" -eq 11 ]
  grep -qE '^ {16}property list<string> order: \["util:search", "app:helium", "app:shell:filemanager", "app:org.gnome.Terminal", "app:shell:settings", "app:org.roninos.Hub", "runningApps", "media", "util:shelf", "util:calendar",' <<<"$dock"
  for w in phone sports util:favorites; do ! grep -E '^ {16}property list<string> order:' <<<"$dock" | grep -q "\"$w\"" || false; done
  [ "$(grep -E '^ {16}property list<string> order:' <<<"$dock" | grep -o '"overview"' | wc -l)" -eq 0 ]
  grep -q '"settings"\]$' <(grep 'readonly property var appIds' "$ii/modules/common/ShellActionRegistry.qml")
  # glass tray and bar (translucent, blurred by the compositor), no shadow through it
  d="$ii/modules/ii/dock/Dock.qml"
  grep -q ': Appearance.colors.colPanel // RoninOS: glass tray' "$d"
  grep -qE '^ {20}property bool panels: true' "$c"
  grep -q '&& false // RoninOS: no shadow under the translucent tray' "$d"
  grep -q 'namespace = "quickshell.\*" }, blur = true' "$x/usr/share/roninde/home/.config/hypr/hyprland/rules.lua"
  media=$(awk '/^ {12}property JsonObject background: JsonObject \{/{b=1} b&&/^ {20}property JsonObject media: JsonObject \{/{m=1} m&&/property bool enable:/{print; exit}' "$c")
  grep -q 'enable: false' <<<"$media"
}

@test "the theme keeps RoninDE's own colours: only the logo is red" {
  [ -n "${RONINDE_DEB:-}" ] || skip "set RONINDE_DEB to a built roninde .deb"
  x=$(mktemp -d); dpkg-deb -x "$RONINDE_DEB" "$x"
  a="$x/usr/share/roninde/home/.config/quickshell/ii/modules/common/Appearance.qml"
  ! grep -qi '#e6121a' "$a" || false
  grep -qE 'property color m3primary: "#cbc4cb"' "$a"
}

@test "the built package ships RoninDE's helper programs and never downloads them or upstream updates" {
  [ -n "${RONINDE_DEB:-}" ] || skip "set RONINDE_DEB to a built roninde .deb"
  x=$(mktemp -d); dpkg-deb -x "$RONINDE_DEB" "$x"
  ii="$x/usr/share/roninde/home/.config/quickshell/ii"
  for h in scripts/osk/osk_autoshow scripts/touchGestures/touch_gestures scripts/appStats/app_stats \
           scripts/hyprland/workspace_arranger scripts/hyprland/workspace_profile_manager scripts/tray/sni_watcher \
           scripts/health/health_watch scripts/iiLink/ii_link \
           scripts/bluetooth/agent scripts/discordVoice/discord_voice_bridge scripts/hyprland/drag_monitor \
           scripts/kdeconnect/contacts_monitor scripts/kdeconnect/monitor scripts/privacy_probe scripts/tablet/tablet_scroll \
           scripts/videos/keypress_monitor services/jobview_monitor scripts/filemanager/fs_helper scripts/gallery/gallery_helper; do
    [ -x "$ii/$h" ] || { echo "missing helper $h"; false; }
    file "$ii/$h" | grep -q 'ELF 64-bit' || { echo "not a program: $h"; false; }
    [ -f "$(dirname "$ii/$h")/.$(basename "$h").stamp" ] || { echo "no stamp for $h"; false; }
  done
  grep -q "grep -qs '^ID=roninos\$' /etc/os-release" "$ii/scripts/rust-helpers.sh"
  grep -q "grep -qs '^ID=roninos\$' /etc/os-release" "$ii/scripts/cpp-helpers.sh"
  grep -q 'property string autoCheckInterval: "disabled"' "$ii/modules/common/Config.qml"
  ! ls -a "$ii" | grep -q '^\.active-' || false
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

@test "OpenCV comes from roninde-opencv, not Debian's large OpenCV stack" {
  [ -n "${RONINDE_DEB:-}" ] || skip "set RONINDE_DEB to a built roninde .deb"
  ! dpkg-deb -f "$RONINDE_DEB" Depends | grep -q 'python3-opencv' || false
  [ -x /usr/lib/roninde/venv/bin/python ] || skip "run after the install test"
  run /usr/lib/roninde/venv/bin/python -c 'import cv2; print(cv2.__file__); cv2.ximgproc.guidedFilter; cv2.CascadeClassifier("/usr/share/opencv4/haarcascades/haarcascade_frontalface_default.xml").empty() and exit(1)'
  [ "$status" -eq 0 ]
  [[ "$output" == /usr/lib/roninde/opencv/* ]]
}

@test "every QML module the shell imports is installed" {
  [ -x /usr/lib/roninde/venv/bin/python ] || skip "run after the install test"
  q=/usr/share/roninde/home/.config/quickshell
  # Left out: the shell's own modules (qs.*), upstream's tests/, and the optional MpvWallpaper and
  # SandTransition plugins (Settings offers to install them and probes for them first).
  missing=()
  for m in $(grep -rhoE '^\s*import\s+[A-Za-z][A-Za-z0-9_.]*' --include=*.qml --exclude-dir=tests "$q" | awk '{print $2}' | sort -u); do
    case $m in qs|qs.*|MpvWallpaper|SandTransition) continue ;; esac
    [ -f "/usr/lib/x86_64-linux-gnu/qt6/qml/${m//.//}/qmldir" ] || missing+=("$m")
  done
  echo "missing QML modules: ${missing[*]}"
  [ ${#missing[@]} -eq 0 ]
}

@test "every QML and JavaScript file the shell loads parses with Debian's Qt" {
  [ -x /usr/lib/roninde/venv/bin/python ] || skip "run after the install test"
  apt-get install -y -qq --no-install-recommends qt6-declarative-dev-tools >/dev/null
  q=/usr/share/roninde/home/.config/quickshell
  # QML files and the JavaScript they load; left out: empty files (Qt never loads them), upstream's
  # tests/, and scripts/ (programs for Node and GJS, not loaded by Qt).
  run bash -c "find '$q' \\( -name '*.qml' -o -name '*.js' -not -path '*/scripts/*' \\) -size +0 -not -path '*/tests/*' -print0 \
    | LC_ALL=C.UTF-8 xargs -0 -P \"\$(nproc)\" -n 1 sh -c '/usr/lib/qt6/bin/qmllint --bare \"\$0\" 2>&1 \
    | grep -E \":[0-9]+:[0-9]+: (Expected token|Syntax error|Unexpected token)\"' || true"
  echo "$output"
  [ -z "$output" ]
}

@test "every JavaScript file the shell's QML imports is there (git submodules included)" {
  [ -x /usr/lib/roninde/venv/bin/python ] || skip "run after the install test"
  q=/usr/share/roninde/home/.config/quickshell
  missing=()
  while IFS=: read -r f rel; do
    [ -f "$(dirname "$f")/$rel" ] || missing+=("${f#$q/} -> $rel")
  done < <(grep -rEo --include=*.qml --exclude-dir=tests '^\s*import\s+"[^":]+\.js"' "$q" | sed -E 's/:\s*import\s+"/:/; s/"$//')
  printf '%s\n' "${missing[@]}" | head -n 20
  [ ${#missing[@]} -eq 0 ]
}

@test "every QML type the shell uses exists on Debian 13 (its Qt, Quickshell and roninde-qtcompat)" {
  [ -x /usr/lib/roninde/venv/bin/python ] || skip "run after the install test"
  run python3 tools/check-qml-types.py /usr/share/roninde/home/.config/quickshell
  echo "$output"
  [ "$status" -eq 0 ]
}

@test "the app drawer replaces the overview, workspaces are minimal dots, apps are RoninDE's and the terminal is GNOME Terminal" {
  [ -n "${RONINDE_DEB:-}" ] || skip "set RONINDE_DEB to a built roninde .deb"
  x=$(mktemp -d); dpkg-deb -x "$RONINDE_DEB" "$x"
  ii="$x/usr/share/roninde/home/.config/quickshell/ii"
  c="$ii/modules/common/Config.qml"
  grep -qE '^ {16}property bool useAppDrawer: true' "$c"
  grep -qE '^ {20}property string workspaces: "minimal"' "$c"
  dock=$(awk '/^ {12}property JsonObject dock: JsonObject \{/{f=1} f&&/^ {12}\}/{exit} f' "$c")
  grep -qE '^ {16}property list<string> pinnedApps: \["helium", "shell:filemanager", "org.gnome.Terminal", "shell:settings", "org.roninos.Hub"\]' <<<"$dock"
  apps=$(awk '/^ {12}property JsonObject apps: JsonObject \{/{f=1} f&&/^ {12}\}/{exit} f' "$c")
  grep -qE 'property string terminal: "roninos-terminal"' <<<"$apps"
  grep -qE 'property string update: "roninhub"' <<<"$apps"
  ! grep -q 'pacman' <<<"$apps" || false
  ! grep -q 'kitty' <<<"$apps" || false
  v="$x/usr/share/roninde/home/.config/hypr/hyprland/variables.lua"
  grep -qE "^terminal = .*launch_first_available.sh 'roninos-terminal'" "$v"
  grep -qE "^fileManager = .*launch_first_available.sh 'roninde-app files'" "$v"
  # RoninDE's own apps have launcher entries
  for a in files gallery calendar email notes clock; do
    d="$x/usr/share/applications/roninde-$a.desktop"
    grep -qxE "Exec=roninde-app $a( %[fFuU])?" "$d"
    grep -q '^Icon=' "$d"
  done
  grep -q '^MimeType=inode/directory;' "$x/usr/share/applications/roninde-files.desktop"
  [ -x "$x/usr/bin/roninde-app" ] && [ -x "$x/usr/bin/roninos-terminal" ]
  ! dpkg-deb -f "$RONINDE_DEB" Depends | grep -qw kitty || false
  # RoninDE's own fastfetch theme uses the same 30x15 RoninOS logo
  t="$ii/scripts/colors/matugen-themes/fastfetch.jsonc"
  grep -q '"width": 30,' "$t"; grep -q '"height": 15,' "$t"
}

@test "roninde-app starts RoninDE's apps and refuses other names" {
  [ -n "${RONINDE_DEB:-}" ] || skip "set RONINDE_DEB to a built roninde .deb"
  x=$(mktemp -d); dpkg-deb -x "$RONINDE_DEB" "$x"
  b=$(mktemp -d); printf '#!/bin/sh\necho "qs $*"\n' > "$b/qs"; chmod +x "$b/qs"
  mkdir -p "$b/home/.config/quickshell/ii/scripts/filemanager"
  printf '#!/bin/sh\necho "fm $*"\n' > "$b/home/.config/quickshell/ii/scripts/filemanager/launch.sh"; chmod +x "$b/home/.config/quickshell/ii/scripts/filemanager/launch.sh"
  run env PATH="$b:$PATH" HOME="$b/home" "$x/usr/bin/roninde-app" gallery
  [ "$status" -eq 0 ]; [ "$output" = "qs -p $b/home/.config/quickshell/ii/apps/gallery.qml" ]
  run env PATH="$b:$PATH" HOME="$b/home" "$x/usr/bin/roninde-app" files /tmp
  [ "$status" -eq 0 ]; [ "$output" = "fm /tmp" ]
  run env PATH="$b:$PATH" HOME="$b/home" "$x/usr/bin/roninde-app" ../../etc/passwd
  [ "$status" -ne 0 ]
}

@test "roninos-terminal opens GNOME Terminal with kitty-style arguments" {
  [ -n "${RONINDE_DEB:-}" ] || skip "set RONINDE_DEB to a built roninde .deb"
  x=$(mktemp -d); dpkg-deb -x "$RONINDE_DEB" "$x"
  b=$(mktemp -d); printf '#!/bin/sh\nfor a; do printf "[%%s]" "$a"; done; echo\n' > "$b/gnome-terminal"; chmod +x "$b/gnome-terminal"
  t="$x/usr/bin/roninos-terminal"
  run env PATH="$b:$PATH" "$t";                  [ "$output" = "" ]
  run env PATH="$b:$PATH" "$t" -1 htop;          [ "$output" = "[--][htop]" ]
  run env PATH="$b:$PATH" "$t" -e bash /x.sh;    [ "$output" = "[--][bash][/x.sh]" ]
  run env PATH="$b:$PATH" "$t" --hold=yes fish -c passwd
  [[ "$output" == "[--][sh][-c]"*"[sh][fish][-c][passwd]" ]]
}

@test "every window gets a title bar with minimize, maximize and close" {
  [ -n "${RONINDE_DEB:-}" ] || skip "set RONINDE_DEB to a built roninde .deb"
  x=$(mktemp -d); dpkg-deb -x "$RONINDE_DEB" "$x"
  h="$x/usr/share/roninde/home/.config/hypr"
  grep -q 'safe_require("hyprland.titlebars")' "$h/hyprland.lua"
  t="$h/hyprland/titlebars.lua"
  grep -q 'hl.plugin.load(hyprbars)' "$t"
  grep -q '/usr/lib/x86_64-linux-gnu/hyprland/plugins/libhyprbars.so' "$t"
  [ "$(grep -c 'hl.plugin.hyprbars.add_button' "$t")" -eq 3 ]
  # plain coloured buttons: no glyphs on them
  [ "$(grep -c 'icon = ""' "$t")" -eq 3 ]
  grep -q "hl.dsp.window.close()" "$t"
  grep -q 'mode = "maximized"' "$t"
  grep -q 'special:minimized' "$t"
  dpkg-deb -f "$RONINDE_DEB" Depends | grep -qw hyprland-plugin-hyprbars || \
    grep -qw hyprland-plugin-hyprbars packages/roninde-deps/debian/control
}

@test "the session sends Hyprland's output to the journal, not to the screen" {
  [ -n "${RONINDE_DEB:-}" ] || skip "set RONINDE_DEB to a built roninde .deb"
  x=$(mktemp -d); dpkg-deb -x "$RONINDE_DEB" "$x"
  s="$x/usr/bin/roninde-session"
  grep -qE 'then exec systemd-cat -t roninde start-hyprland "\$@"; fi$' "$s"
  grep -qE '^exec systemd-cat -t roninde Hyprland "\$@"' "$s"
  sh -n "$s"
}

@test "app icons come from an installed theme, and system parts are left out of the launcher" {
  [ -n "${RONINDE_DEB:-}" ] || skip "set RONINDE_DEB to a built roninde .deb"
  x=$(mktemp -d); dpkg-deb -x "$RONINDE_DEB" "$x"
  ii="$x/usr/share/roninde/home/.config/quickshell/ii"
  # Papirus is not in Debian's default install: the shell asks for Hatter's dark KDE variant,
  # which roninos-themes brings
  grep -q 'property string iconTheme: "Hatter-kde-dark"' "$ii/modules/common/Config.qml"
  # AppSearch, which feeds Search and the app drawer, honours the hidden list and NoDisplay
  grep -q 'hiddenAppRegexes' "$ii/services/AppSearch.qml"
  grep -q 'app.noDisplay' "$ii/services/AppSearch.qml"
  line=$(grep 'property list<string> hiddenAppRegexes' "$ii/modules/common/Config.qml")
  list=$(sed 's/.*hiddenAppRegexes: //' <<<"$line")
  # The list hides KDE's settings modules and helpers but keeps apps people open
  python3 - "$list" <<'PY'
import json, re, sys
res = [re.compile(r) for r in json.loads(sys.argv[1])]
hide = ["kcm_bluetooth","systemsettings","kdesystemsettings","org.kde.kded6","org.kde.dolphin","breezestyleconfig","kitty","fish","org.quickshell"]
keep = ["helium","roninde-files","org.gnome.Terminal","org.roninos.Hub","org.kde.kdeconnect.app","pavucontrol-qt","scrcpy"]
bad = [i for i in hide if not any(r.search(i) for r in res)] + [i for i in keep if any(r.search(i) for r in res)]
sys.exit("wrong: %s" % bad if bad else 0)
PY
}

@test "RoninDE's own apps show the icon theme's icons (Hatter by default) in the launcher" {
  [ -n "${RONINDE_DEB:-}" ] || skip "set RONINDE_DEB to a built roninde .deb"
  x=$(mktemp -d); dpkg-deb -x "$RONINDE_DEB" "$x"
  for a in files:org.gnome.Nautilus gallery:org.gnome.Loupe calendar:office-calendar email:internet-mail notes:notes clock:clock; do
    app=${a%%:*}; icon=${a#*:}
    grep -qx "Icon=$icon" "$x/usr/share/applications/roninde-$app.desktop"
  done
  # and the same theme icons for the shell's own windows in the dock
  r="$x/usr/share/roninde/home/.config/quickshell/ii/modules/common/ShellActionRegistry.qml"
  grep -q 'settings: \["systemsettings", "preferences-system"\]' "$r"
  grep -q 'filemanager: \["org.gnome.Nautilus", "system-file-manager"\]' "$r"
}

@test "the preset store can download presets: roninde depends on git" {
  [ -n "${RONINDE_DEB:-}" ] || skip "set RONINDE_DEB to a built roninde .deb"
  dpkg-deb -f "$RONINDE_DEB" Depends | tr ',' '\n' | sed 's/^ *//; s/ .*//' | grep -qx git
}

@test "everything RoninDE marks as required is installed with it, fd included (launcher file search)" {
  [ -n "${RONINDE_DEB:-}" ] || skip "set RONINDE_DEB to a built roninde .deb"
  command -v /usr/lib/roninde/venv/bin/python >/dev/null || skip "runs after the install test above"
  deps=/usr/share/roninde/home/.config/quickshell/ii/scripts/deps/deps.py
  [ "$(python3 "$deps" env | cut -f1)" = debian ]
  missing=$(python3 "$deps" status | awk -F '\t' '$1 == "required" && $3 != "installed" {print $2 ": " $6}')
  [ -z "$missing" ] || { echo "required but missing: $missing"; return 1; }
  fd --version
}

@test "system updates and missing features go through RoninHub and apt, not pacman" {
  [ -n "${RONINDE_DEB:-}" ] || skip "set RONINDE_DEB to a built roninde .deb"
  x=$(mktemp -d); dpkg-deb -x "$RONINDE_DEB" "$x"
  ii="$x/usr/share/roninde/home/.config/quickshell/ii"
  grep -q 'roninhub --cli updates | awk' "$ii/services/Updates.qml"           # system packages plus apps, as RoninHub counts them
  grep -qF '["roninhub", "--page", "updates"]' "$ii/services/Updates.qml"   # the click opens RoninHub on its Updates page
  grep -q 'Updates.checker === "roninhub"' "$ii/modules/ii/bar/widgets/indicators/ShellUpdateIndicator.qml"
  grep -q 'Updates.openCommand' "$ii/modules/ii/bar/widgets/indicators/ShellUpdateIndicator.qml"
  grep -q 'sudo apt-get install' "$ii/services/maintenance/FeatureDeps.qml"
  grep -q 'command -v pacman >/dev/null || exit 0' "$ii/services/maintenance/QuickshellRebuild.qml"
  grep -q 'apt-file search' "$ii/scripts/health/install-missing-libs.sh"
  II_DEPS_DISTRO=debian python3 "$ii/scripts/deps/deps.py" plan --features google-drive | grep -qP '^repo\tgoogle-drive\trclone\t'
  # Help texts pick the Debian command on RoninOS
  grep -q '"debian", "roninos", "ubuntu"' "$ii/modules/settings/configs/network/HotspotTab.qml"
  [ -L "$x/usr/bin/fd" ] && [ "$(readlink "$x/usr/bin/fd")" = fdfind ]
}

@test "locking through logind (power menu, SUPER+L, idle) asks the shell's lock screen" {
  [ -n "${RONINDE_DEB:-}" ] || skip "set RONINDE_DEB to a built roninde .deb"
  x=$(mktemp -d); dpkg-deb -x "$RONINDE_DEB" "$x"
  c="$x/usr/share/roninde/home/.config/hypr/hypridle.conf"
  grep -qx '\$lock_cmd = qs -c ii ipc call lock activate || pidof hyprlock || hyprlock' "$c"
  ! grep -q '^\$lock_cmd = hyprctl dispatch' "$c"
}
