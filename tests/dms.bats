#!/usr/bin/env bats
# dms: Dux Modular Shell with danksearch and dgop, prebuilt by upstream. Needs DEBS=<dir with built .debs>.

setup() {
  [ -n "${DEBS:-}" ] || skip "set DEBS to a directory of built packages"
  x=$(mktemp -d)
  for p in dms danksearch dgop; do dpkg-deb -x "$DEBS"/${p}_*_amd64.deb "$x"; done
}

# versions.toml's version of an entry: the daily check moves it
pinned() { python3 -I -c 'import sys, tomllib; k, n = sys.argv[1].split("."); print(tomllib.load(open("versions.toml", "rb"))[k][n]["version"])' "$1"; }

@test "dms runs on trixie and is the version pinned" {
  chmod 755 "$x"   # dms refuses to run as root: run it as nobody
  run setpriv --reuid=65534 --regid=65534 --clear-groups env HOME=/tmp "$x/usr/bin/dms" version
  [[ "$output" == *"$(pinned files.dms)"* ]]
}

@test "the shell QML is installed without upstream's Go sources, packaging or tests" {
  [ -f "$x/usr/share/quickshell/dms/shell.qml" ]
  [ -d "$x/usr/share/quickshell/dms/DCommon" ]
  [ ! -e "$x/usr/share/quickshell/dms/core" ]
  [ ! -e "$x/usr/share/quickshell/dms/distro" ]
}

@test "the session unit, licences and helper binaries are there" {
  grep -q 'ExecStart=/usr/bin/dms run --session' "$x/usr/lib/systemd/user/dms.service"
  grep -q 'MIT License' "$x/usr/share/doc/dms/LICENSE"
  grep -q 'MIT License' "$x/usr/share/doc/danksearch/LICENSE"
  [ -x "$x/usr/bin/dsearch" ]; [ -x "$x/usr/bin/dgop" ]
  run "$x/usr/bin/dgop" --help
  [ "$status" -eq 0 ]
}

@test "dms depends on the UI runtime that RoninOS ships and on its helpers" {
  d=$(dpkg-deb -f "$DEBS"/dms_*_amd64.deb Depends)
  # DMS 2.2 runs its UI in dux-qt-runtime (quickshell as a library, dlopened by dms), not in qs
  # ...with RoninOS's patch: the requests for the administrator's password one at a time
  [[ "$d" == *"libdux-qt-runtime0 (>= $(pinned pkg.dux-qt-runtime)+roninos1)"* ]]
  [[ "$d" != *quickshell* ]]
  [[ "$d" == *danksearch* ]]; [[ "$d" == *dgop* ]]; [[ "$d" == *matugen* ]]
  # Qt's Wayland platform plugin: without it DMS aborts at start ("no Qt platform plugin")
  [[ "$d" == *qt6-wayland* ]]
  # quickshell used to bring these: Qt's SVG image plugin (the Hatter icons are SVG files) and hicolor
  [[ "$d" == *qt6-svg-plugins* ]]; [[ "$d" == *hicolor-icon-theme* ]]
}

@test "dux-qt-runtime ships only its library: no debug symbols or headers end up on every PC" {
  # live/select-debs.sh puts every built .deb into the ISO, and live-build installs them all
  ls "$DEBS"/libdux-qt-runtime0_*_amd64.deb >/dev/null
  ! ls "$DEBS" | grep -E '^libdux-qt-runtime(0-dbgsym|-dev)_' || false
  x=$(mktemp -d); dpkg-deb -x "$DEBS"/libdux-qt-runtime0_*_amd64.deb "$x"
  ls "$x"/usr/lib/x86_64-linux-gnu/libdux-qt-runtime.so.0* >/dev/null
  # built on Debian's Qt private API: pinned to that exact Qt
  dpkg-deb -f "$DEBS"/libdux-qt-runtime0_*_amd64.deb Depends | grep -q 'qt6-declarative-private-abi (= '
}

@test "Settings shows the icon theme's settings icon (Hatter), not the DMS logo" {
  s="$x/usr/share/quickshell/dms/Services/AppSearchService.qml"
  # DMS 2.2 picks its apps' icons in _builtInIcon(); the dock draws them only from an SVG file
  grep -q 'icon: _builtInIcon("settings"),' "$s"
  grep -A3 'function _builtInIcon(name) {' "$s" | grep -q 'settings: "preferences-system"'
  grep -A3 'function _builtInIcon(name) {' "$s" | grep -q 'return "svg:file:///usr/share/icons/Hatter-kde/apps/scalable/" + (hatter\[name\]'
  ! grep -q 'dev.duxlabs.shell." + name' "$s" || false
}

@test "DMS offers minimize on Hyprland (RoninOS floats windows and hides minimized ones)" {
  c="$x/usr/share/quickshell/dms/DCommon/Common/Compositor.qml"
  grep -q 'supportsMinimize: !tiling || Quickshell.env("HYPRLAND_INSTANCE_SIGNATURE")' "$c"
}

@test "the running Settings window shows the settings icon in the dock, not the DMS logo" {
  grep -qx 'Icon=preferences-system' "$x/usr/share/applications/dev.duxlabs.shell.desktop"
}

@test "the Material Symbols icon font DMS ships is visible to fontconfig (title bar icons)" {
  l="$x/usr/share/fonts/truetype/material-symbols/MaterialSymbolsRounded.ttf"
  [ -L "$l" ]
  # debhelper makes the link relative; it must land on the font DMS ships
  [ "$(cd "$(dirname "$l")" && realpath "$(readlink "$l")")" = "$x/usr/share/quickshell/dms/DCommon/assets/fonts/material-design-icons/variablefont/MaterialSymbolsRounded[FILL,GRAD,opsz,wght].ttf" ]
}

@test "DMS runs the packaged shell files, not the copy embedded in the dms binary" {
  # 2026-12-10: dms ran its embedded UI, so the RoninOS changes to the QML never showed.
  grep -qx 'Environment=DMS_SHELL_DIR=/usr/share/quickshell/dms' "$x/usr/lib/systemd/user/dms.service.d/roninos.conf"
  [ -f "$x/usr/share/quickshell/dms/shell.qml" ]
}

@test "DMS's other apps use Hatter's matching icons, not the DMS logo" {
  s="$x/usr/share/quickshell/dms/Services/AppSearchService.qml"
  f=$(grep -A3 'function _builtInIcon(name) {' "$s")
  for pair in dms_notepad:notepad:accessories-text-editor dms_sysmon:sysmon:utilities-system-monitor \
              dms_colorpicker:colorpicker:color-picker dms_qr_generator:qr:qr-creator; do
    IFS=: read -r id key icon <<< "$pair"
    sed -n "/\"$id\": {/,/}/p" "$s" | grep -q "icon: _builtInIcon(\"$key\")," || { echo "$id"; false; }
    [[ "$f" == *"$key: \"$icon\""* ]] || { echo "$key"; false; }
    [ -n "$icon" ]
  done
  grep -qx 'Icon=accessories-text-editor' "$x/usr/share/applications/dev.duxlabs.shell.notepad.desktop"
}

@test "DMS does not tint its own windows' icons red in the bar and dock" {
  q="$x/usr/share/quickshell/dms/Modules"
  ! grep -n 'layer.enabled: .*isDmsAppId' "$q/DBar/Widgets/RunningApps.qml" "$q/DBar/Widgets/FocusedApp.qml" "$q/Dock/DockAppButton.qml" || false
}

@test "the dock shows DMS's own apps in their own colours, not painted with the text colour" {
  # 2026-12-16: the dock painted the icons of DMS's own apps (Settings, Notepad...) with the theme's
  # text colour. DMS 2.2 draws them through AppIconRenderer with no colour unless one is given.
  b="$x/usr/share/quickshell/dms/Modules/Dock/DockAppButton.qml"
  block=$(sed -n '/^            Loader {$/,/^            }$/p' "$b" | sed -n '/id: coreIcon/,/^            }$/p')
  [[ "$block" == *"sourceComponent: AppIconRenderer {"* ]]
  [[ "$block" != *colorOverride* ]]
  grep -q 'property color colorOverride: "transparent"' "$x/usr/share/quickshell/dms/DCommon/Widgets/AppIconRenderer.qml"
  grep -q 'readonly property bool hasColorOverride: colorOverride.a > 0' "$x/usr/share/quickshell/dms/DCommon/Widgets/DSVGIcon.qml"
}

@test "the workspace switcher shows DMS's own windows in their own colours, not grey and painted" {
  # 2026-12-16: with "show workspace apps" on, the switcher drew DMS's windows (Settings, Notepad)
  # without colour and painted with one colour, made for DMS's one-colour logo, not Hatter's icons.
  w="$x/usr/share/quickshell/dms/Modules/DBar/Widgets/WorkspaceSwitcher.qml"
  [ "$(grep -Pzo 'visible: modelData\.isQuickshell\n *layer\.enabled: false' "$w" | tr '\0' '\n' | grep -c 'layer.enabled: false')" -eq 2 ]
  ! grep -Pzq 'visible: modelData\.isQuickshell\n *layer\.enabled: true' "$w" || false
}

@test "a hidden dock comes back when the pointer reaches the bottom edge (6 px strip, not 1)" {
  # 2026-12-10: in frame mode the 1 px strip never caught the pointer, so a dock hidden by a window
  # could not be brought back.
  b="$x/usr/share/quickshell/dms/Modules/Dock/DockBody.qml"
  [ "$(grep -c 'return dock.reveal ? Theme.px(dockGeometry.motionThickness, _dpr) : 6;' "$b")" -eq 2 ]
  ! grep -q 'motionThickness, _dpr) : 1;' "$b" || false
}

@test "DMS windows (Settings) show KDE-style minimize, maximize and close, like every other window" {
  h="$x/usr/share/quickshell/dms/DCommon/Widgets/DWindowHeader.qml"
  grep -q 'iconName: "expand_more"' "$h"
  grep -q 'iconName: "expand_less"' "$h"
  ! grep -q 'iconName: "minimize"' "$h" || false
  ! sed -n '/objectName: "closeWindow"/,/onClicked/p' "$h" | grep -q 'backgroundColor' || false
  # as big as the title bars' icons (owner: too small at 16 px)
  sed -n '/component WindowButton/,/}/p' "$h" | grep -q 'iconSize: Math.round(Style.iconSizeSmall \* 1.5)'
}

@test "the password window has the title RoninOS's rule that keeps it in front looks for, in every language" {
  # VM, 23 Dec: a click on RoninHub hid the question behind it, and RoninHub waited for good
  m="$x/usr/share/quickshell/dms/Modals/PolkitAuthModal.qml"
  title="$(sed -n 's/^    title: "\(.*\)"$/\1/p' "$m")"
  [ -n "$title" ]
  grep -qF "title = \"^($title)\$\" }, pin = true" packages/roninos-session/files/home/.config/hypr/roninos/windows.lua
}

@test "the hidden dock watches a 6 px edge strip with every bar style, not only Frame" {
  # owner 2026-12-11: with the Standard and Island bars the dock never came back
  b="$x/usr/share/quickshell/dms/Modules/Dock/DockBody.qml"
  grep -q 'dock.height - 6) : dock.height - 6;' "$b"
  grep -q 'dock.width - 6) : dock.width - 6;' "$b"
  ! grep -q 'dock.height - 1) : dock.height - 1;' "$b" || false
}

@test "defaults: foreground layers at 50% and the island bar's Dim palette" {
  q="$x/usr/share/quickshell/dms/Common/settings"
  sed -n '/^    foregroundLayerTransparency: {$/{n;p}' "$q/SettingsSpec.js" | grep -q 'def: 0.5,'
  grep -q '^    islandPalette: "dim",$' "$q/BarWidgetDefaults.js"
}

@test "RoninOS adds no overview to DMS (owner 2026-12-11: removed, fewer parts that can break)" {
  q="$x/usr/share/quickshell/dms"
  ! grep -rq 'roninosOverview' "$q" || false
}

@test "the bar's battery shows only on a computer with a battery, not on a desktop" {
  # (DMS 2.2 also lists other devices' batteries there, a controller's or a mouse's: those stay)
  grep -q 'readonly property var renderEntries: entries.filter(item => item.kind === "system" ? BatteryService.batteryAvailable : (item.entry.icon || item.entry.percent))$' "$x/usr/share/quickshell/dms/Modules/DBar/Widgets/Battery.qml"
}

@test "switching dark/light mode swaps Katana for its matching version and leaves any other wallpaper alone" {
  f="$x/usr/share/quickshell/dms/Common/SessionData.qml"
  grep -q 'const katana = "/usr/share/backgrounds/roninos/RoninOS-Wallpaper-4K-Katana";' "$f"
  # the rule itself, run as JavaScript: (current path, light mode) -> new path
  rule=$(sed -n '/^    function roninosKatanaFor(path, light) {$/,/^    }$/p' "$f" | sed 's/^    function/function/')
  [ -n "$rule" ]
  cat > /tmp/katana.js <<JS
$rule
const k = "/usr/share/backgrounds/roninos/RoninOS-Wallpaper-4K-Katana";
const ok = roninosKatanaFor(k + ".png", true) === k + "-Light.png"
  && roninosKatanaFor(k + "-Light.png", false) === k + ".png"
  && roninosKatanaFor(k + ".png", false) === k + ".png"
  && roninosKatanaFor("/usr/share/backgrounds/roninos/RoninOS-Wallpaper-4K-Asanoha.png", true) === "/usr/share/backgrounds/roninos/RoninOS-Wallpaper-4K-Asanoha.png"
  && roninosKatanaFor("#112233", false) === "#112233";
process.exit(ok ? 0 : 1);
JS
  command -v node >/dev/null || { apt-get update -qq; DEBIAN_FRONTEND=noninteractive apt-get install -y -qq nodejs >/dev/null; }
  node /tmp/katana.js
  # called when the mode switches, before the new mode applies
  grep -q 'wallpaperPath = roninosKatanaFor(wallpaperPath, lightMode);' "$f"
}

# audit 2026-12-15: a failed check showed a problem, but "hide when idle" hid it like "up to date"
# (fifth audit), and a state nobody refreshed (no system bus) stayed "up to date" for ever.
@test "the bar's updates icon: a failed or old check shows a problem, also with hide when idle" {
  command -v python3 >/dev/null || { apt-get update -qq && apt-get install -y -qq python3-minimal >/dev/null; }
  command -v node >/dev/null || { apt-get update -qq && apt-get install -y -qq nodejs >/dev/null; }
  run node tests/fixtures/updates-state-test.js "$x/usr/share/quickshell/dms/Modules/DBar/Widgets/roninos-updates-state.js"
  echo "$output"
  [ "$status" -eq 0 ]
  for w in awake woke; do
    [[ "$output" == *"fresh-none/$w icon=check_circle hidden=true shown=true"* ]]
    [[ "$output" == *"fresh-two/$w icon=system_update_alt hidden=false"* ]]
    [[ "$output" == *"failed/$w icon=sync_problem hidden=false"* ]]   # a failed check shows at once
    [[ "$output" == *"restart/$w icon=restart_alt hidden=false"* ]]
  done
  # no check for over a day (or ever) while the PC has been awake a while: a problem
  [[ "$output" == *"old/awake icon=sync_problem hidden=false"* ]]
  [[ "$output" == *"never/awake icon=sync_problem hidden=false"* ]]
  [[ "$output" == *"missing/awake icon=sync_problem hidden=false"* ]]
  # independent audit 2026-12-16: a check dated days ahead (clock wrong before NTP) is unknown, as
  # if there were none; a minute ahead is clock drift, still a good check
  [[ "$output" == *"future/awake icon=sync_problem hidden=false"* ]]
  [[ "$output" == *"future/woke icon=sync hidden=true shown=true"* ]]   # as "never": still to come
  [[ "$output" == *"future-near/awake icon=check_circle hidden=true"* ]]
  # audit 2026-12-16 (sixth): just after login or waking from sleep the check is still to come:
  # pending, not a problem (it runs at login and right after a wake, see roninhub-check.timer)
  [[ "$output" == *"old/woke icon=sync hidden=true shown=true"* ]]
  [[ "$output" == *"never/woke icon=sync hidden=true shown=true"* ]]
  [[ "$output" == *"missing/woke icon=sync hidden=true shown=true"* ]]
  # review of the sixth audit: awake time counts from the session's start (systemd's monotonic
  # clock, which stops while the PC sleeps), not from when DMS or the bar last started
  [[ "$output" == *"session-10min awake=600"* ]]
  [[ "$output" == *"session-2h awake=7200"* ]]
  # second audit of main 2026-12-16: the monotonic clock keeps the time awake before a sleep, so
  # the session counts from the later of its start and the last wake (also when DMS restarts after
  # a wake, or the user manager outlives a logout)
  [[ "$output" == *"resumed-5min awake=300"* ]]
  [[ "$output" == *"resumed-before-login awake=600"* ]]
  [[ "$output" == *"resume-future awake=600"* ]]
  [[ "$output" == *"session-bad awake=null"* ]]
  [[ "$output" == *"session-empty awake=null"* ]]
  [[ "$output" == *"session-zero awake=null"* ]]
  [[ "$output" == *"session-two-numbers awake=null"* ]]
  # audit of main 2026-12-16: a check that failed for want of internet is no problem while the last
  # good one is under a day old (the service tries again); with none for a day, awake, it is one
  for w in awake woke; do
    [[ "$output" == *"offline/$w icon=sync hidden=true shown=true"* ]]
    [[ "$output" == *"offline-two/$w icon=system_update_alt hidden=false"* ]]
  done
  # second audit of main 2026-12-16: a check that fails only for want of internet is a problem only
  # after more than a day awake without a good one (the 30 minutes after login or a wake are for a
  # check that can run): a PC off for two days that starts without Wi-Fi doesn't warn at 30 minutes
  for w in woke awake; do
    [[ "$output" == *"offline-old/$w icon=sync hidden=true shown=true"* ]]
  done
  [[ "$output" == *"offline-old/day icon=sync_problem hidden=false"* ]]
  # review 2026-12-16: a laptop that sleeps every night never gets a day awake; offline with no good
  # check for more than three days by the clock is a problem once settled (not in the first minutes)
  [[ "$output" == *"offline-week/awake icon=sync_problem hidden=false"* ]]
  [[ "$output" == *"offline-week/woke icon=sync hidden=true shown=true"* ]]
  # audit of main 16d13ae: a PC switched off every night (8 h since login) or that sleeps every
  # night (2 h since the wake) is never a day awake: it warns once the last good check is more than
  # three days old, and at once (past the first 30 minutes) when there never was a good one
  for w in workday evening; do
    [[ "$output" == *"offline-week/$w icon=sync_problem hidden=false"* ]]
    [[ "$output" == *"offline-old/$w icon=sync hidden=true shown=true"* ]]
    [[ "$output" == *"offline-never/$w icon=sync_problem hidden=false"* ]]
    [[ "$output" == *"offline-future/$w icon=sync_problem hidden=false"* ]]
  done
  [[ "$output" == *"offline-never/woke icon=sync hidden=true shown=true"* ]]
  [[ "$output" == *"offline/day icon=sync hidden=true shown=true"* ]]   # the last good one is an hour old
  [[ "$output" == *"old/day icon=sync_problem hidden=false"* ]]
  [[ "$output" == *"failed/day icon=sync_problem hidden=false"* ]]
  # the wake detection and sessionClock, run: a late tick means a wake; the clock gives a real
  # number of seconds from what systemctl says
  [[ "$output" == *"tick-1min awakeSince=kept"* ]]
  [[ "$output" == *"tick-4min awakeSince=kept"* ]]
  [[ "$output" == *"tick-10min awakeSince=now"* ]]
  [[ "$output" == *"tick-8h awakeSince=now"* ]]
  [[ "$output" =~ clock-fake\ awake=[0-9]+\  ]]
  # woken 2 s after the session started: 2 s less awake (1 to 2, as each is rounded down)
  [[ "$output" == *"since-login-minus-since-resume=2"* || "$output" == *"since-login-minus-since-resume=1"* ]]
  # where a user manager runs (systemd --user), the system's own systemctl gives a number too
  if [ "$(systemctl --user show -p ActiveEnterTimestampMonotonic --value graphical-session.target 2>/dev/null)" -gt 0 ] 2>/dev/null; then
    [[ "$output" =~ clock-real\ awake=[0-9]+\  ]]
  fi
  # the widget runs that same command and tick rule
  w="$x/usr/share/quickshell/dms/Modules/DBar/Widgets/SystemUpdate.qml"
  grep -q 'command: UpdatesState.sessionClockCommand' "$w"
  grep -q 'UpdatesState.awakeSeconds(' "$w"
  grep -q 'UpdatesState.awakeSinceAfterTick(root.awakeSince, root.lastTick, now)' "$w"
}

@test "DMS opens none of its own windows or notices: no welcome, no What's New, no updater (RoninHub updates the system)" {
  # owner 2026-12-11: "desactiva cualquiera de esas ventanas de dux shell, como What's New o cualquier cosa que no sea nuestra"
  q="$x/usr/share/quickshell/dms"
  grep -q '^    readonly property bool changelogEnabled: false' "$q/Services/ChangelogService.qml"
  grep -q '^        isFirstLaunch = false;' "$q/Services/FirstLaunchService.qml"
  # DMS's own updater would upgrade apt packages outside RoninHub's tested, at-restart updates
  grep -q '^        const has = false;' "$q/Services/SystemUpdateService.qml"
  # the bar's updates icon stays, and shows RoninHub's updates (owner 2026-12-11)
  w="$q/Modules/DBar/Widgets/SystemUpdate.qml"
  grep -q 'roninhub/updates.json' "$w"
  grep -q '"roninhub", "--page", "updates"' "$w"
  ! grep -q 'SystemUpdateService' "$w" || false
  # its state, icon and hiding come from roninos-updates-state.js, tested on its own below
  grep -q '^import "roninos-updates-state.js" as UpdatesState$' "$w"
  grep -q 'UpdatesState.barState(text, now, now - root.awakeSince)' "$w"
  grep -q 'UpdatesState.hidden(root.barState, root.hideWhenIdle)' "$w"
  grep -q 'UpdatesState.iconName(root.barState)' "$w"
  sed -n '/"id": "updater",/,/}/p' "$q/Common/SettingsTabs.qml" | grep -q '"hidden": true'
}

@test "DMS's own drawn wallpaper has no DMS mascot: not in its default, not among the shapes to pick (owner 17 Dec)" {
  # shown when no wallpaper is set; the owner saw the Dux mascot on it in a screenshot
  q="$x/usr/share/quickshell/dms"
  ! grep -q 'dankLogo' "$q/DCommon/Common/MaterialWallpaper.js" || false
  ! grep -q 'dankLogo' "$q/DCommon/Widgets/MaterialShapes.js" || false
  grep -q 'layer("softBurst", 0.842, 0.45, 1.5, 0, "primaryContainer"), layer("sunny"' "$q/DCommon/Common/MaterialWallpaper.js"
}

@test "Settings > Displays leaves room above and below the screens to drop one under or over another (owner 18-19 Dec)" {
  c="$x/usr/share/quickshell/dms/Modules/Settings/DisplayConfig/MonitorCanvas.qml"
  grep -q '^    height: 480$' "$c"
  grep -q 'return { minX: b.minX, minY: b.minY - tall, width: b.width, height: b.height + 2 \* tall };' "$c"
  ! grep -q 'property var bounds: root.filteredBounds$' "$c" || false
}

@test "a Main screen that is unplugged leaves the bar, dock and lock screen on the others, one copy of the rest (review 20 Dec)" {
  # three screens, the main one unplugged: DMS showed them on none of the two left (only on a last
  # single screen), so the lock screen had no password box. A bar or dock turned off stays off, and
  # notifications show once (second review, 20 Dec)
  command -v node >/dev/null || { apt-get update -qq && apt-get install -y -qq nodejs >/dev/null; }
  run node "$BATS_TEST_DIRNAME/fixtures/covers-screen-test.js" "$x/usr/share/quickshell/dms/Common"
  echo "$output"
  [ "$status" -eq 0 ]
  grep -qx 'main bar on DP-1: DP-1' <<<"$output"
  grep -qx 'main bar, main unplugged: DP-1 HDMI-A-1 DP-2' <<<"$output"
  grep -qx 'other bar, its screen unplugged: none' <<<"$output"
  grep -qx 'main bar turned off: none' <<<"$output"
  grep -qx 'dock on DP-1: DP-1' <<<"$output"
  grep -qx 'dock, main unplugged: DP-1 HDMI-A-1 DP-2' <<<"$output"
  grep -qx 'dock turned off: none' <<<"$output"
  grep -qx 'lock, main unplugged: DP-1 HDMI-A-1 DP-2' <<<"$output"
  grep -qx 'notifications, main unplugged: DP-1' <<<"$output"
  grep -qx 'notifications on DP-1: DP-1' <<<"$output"
  grep -qx 'wallpaper, its screen unplugged: none' <<<"$output"
}

@test "Settings > Displays has one Main screen choice: bars, dock, notifications, lock and Hyprland follow it (owner 18 Dec)" {
  q="$x/usr/share/quickshell/dms/Modules/Settings"
  grep -q '^ *RoninPrimaryScreenRow {}$' "$q/DisplayConfigTab.qml"
  r="$q/RoninPrimaryScreenRow.qml"
  # the names it calls exist in this DMS
  c="$x/usr/share/quickshell/dms/Common/SettingsData.qml"
  for f in getPrimaryBarConfig isScreenInPreferences getScreenDisplayName getScreenModelIndex updateBarConfig updateDockConfig; do
    grep -q "function $f(" "$c"
  done
  # what it does, run (audit 20 Dec: this test only looked for the lines)
  command -v node >/dev/null || { apt-get update -qq && apt-get install -y -qq nodejs >/dev/null; }
  run node "$BATS_TEST_DIRNAME/fixtures/primary-screen-row-test.js" "$r"
  echo "$output"
  [ "$status" -eq 0 ]
  grep -qx 'shown at first: All screens' <<<"$output"
  grep -qx 'shown: HDMI-A-1 (B)' <<<"$output"
  grep -qx 'bars: \[{"name":"HDMI-A-1","model":"B"}\] \[{"name":"HDMI-A-1","model":"B"}\]' <<<"$output"
  grep -qx 'dock: \[{"name":"HDMI-A-1","model":"B"}\]' <<<"$output"
  grep -qx 'lock screen: \[{"name":"HDMI-A-1","model":"B"}\]' <<<"$output"
  grep -qx 'notifications: \[{"name":"HDMI-A-1","model":"B"}\]' <<<"$output"
  grep -qx 'wallpaper: \["all"\]' <<<"$output"
  grep -qx 'after All screens: All screens \["all"\] \["all"\] \["all"\]' <<<"$output"
  # the command it starts: Hyprland's and the login screen's main screen, and back to none (never
  # where the real login screen's file can be written: it would change it)
  [ ! -w /var/lib/roninos/login-screen ] || skip "this machine's /var/lib/roninos/login-screen is writable"
  cmd=$(sed -n 's/^command: //p' <<<"$output" | head -n 1)
  h=$(mktemp -d); mkdir -p "$h/bin"; printf '#!/bin/sh\necho reload > "$HOME/reloaded"\n' > "$h/bin/hyprctl"; chmod +x "$h/bin/hyprctl"
  HOME="$h" PATH="$h/bin:$PATH" python3 -c 'import json,sys,subprocess; sys.exit(subprocess.call(json.loads(sys.argv[1])))' "$cmd"
  [ "$(cat "$h/.config/roninos/primary-screen")" = HDMI-A-1 ]
  [ -e "$h/reloaded" ]
  HOME="$h" PATH="$h/bin:$PATH" python3 -c 'import json,sys,subprocess; sys.exit(subprocess.call(json.loads(sys.argv[1])))' "$(sed -n 's/^command: //p' <<<"$output" | tail -n 1)"
  [ ! -e "$h/.config/roninos/primary-screen" ]
  rm -rf "$h"
}

@test "a pinned app that is removed leaves the dock and keeps its place in the settings" {
  # its icon stayed there as a dead letter tile (owner's PC, 23 Dec)
  command -v node >/dev/null || { apt-get update -qq && apt-get install -y -qq nodejs >/dev/null; }
  q="$x/usr/share/quickshell/dms"
  run node "$BATS_TEST_DIRNAME/fixtures/dock-pins-test.js" "$q/Common/settings"
  echo "$output"
  [ "$status" -eq 0 ]
  grep -qx 'shown: a b f1 d' <<<"$output"
  grep -qx 'all there: true' <<<"$output"
  grep -qx 'unchanged: a gone1 b f1 f2 gone2 d' <<<"$output"
  grep -qx 'd first: d gone1 a b f2 gone2 f1' <<<"$output"
  grep -qx 'one more: a gone1 b f1 f2 gone2 d new' <<<"$output"
  strip="$q/Modules/SurfaceWidgets/ApplicationStrip.qml"
  # it draws, and moves, only the pins it shows; and looks again when an app comes or goes
  grep -qF 'const pinnedApps = [...(root.shownPins || [])];' "$strip"
  grep -qF 'ApplicationModel.movePin(shownPins, items, fromDockIndex, toDockIndex)' "$strip"
  grep -qF 'onShownPinsChanged: modelUpdate.schedule()' "$strip"
  grep -qF 'DockConfig.reorderPins(strip.shownPins, apps, next)' "$q/Modules/Dock/DockBody.qml"
  # an empty list of apps is a shell still starting, not every app gone
  grep -qF 'if (!DesktopEntries.applications.values.length ||' "$strip"
}

@test "a window whose Wayland side comes late is put in the dock when it comes; every app the shell opens goes apart" {
  s="$x/usr/share/quickshell/dms/Services"
  grep -A9 'model: root.isHyprland ? Hyprland.toplevels : null' "$s/CompositorService.qml" | grep -A1 'function onWaylandHandleChanged' | grep -q 'root.scheduleSort();'
  grep -q 'function apart(command)' "$s/SessionService.qml"
  # the dock inside the frame reserves its room apart: Hyprland stops windows at the frame, not at a dock
  e="$s/../Modules/Frame/FrameExclusions.qml"
  [ "$(grep -oE 'layerNamespace: "[^"]*"' "$e" | tr -d '"' | xargs)" = 'layerNamespace: dms:frame-exclusion layerNamespace: dms:dock-exclusion' ]
  ! grep -q 'frameReservation + ' "$e" || false
  # by our own variable, before the one dms writes over with systemd-run; and with the app's name
  [ "$(grep -c 'Quickshell.env("RONINOS_LAUNCH_PREFIX") || Quickshell.env("DMS_DEFAULT_LAUNCH_PREFIX")' "$s/SessionService.qml")" = 3 ]
  [ "$(grep -c 'env("DMS_DEFAULT_LAUNCH_PREFIX")' "$s/SessionService.qml")" = 3 ]
  [ "$(grep -c 'userPrefix ? {} : { RONINOS_APP_ID: desktopEntry.id' "$s/SessionService.qml")" = 2 ]
  for f in Modals/OpenWithModal.qml Modals/BrowserPickerModal.qml Modals/DLauncherV2/Controller.qml Services/TrashService.qml; do
    grep -q 'SessionService.apart(\[' "$x/usr/share/quickshell/dms/$f"
  done
}

@test "logging out, restarting and powering off ask the open apps first, and the lock screen says which stay open" {
  command -v node >/dev/null || { apt-get update -qq && apt-get install -y -qq nodejs >/dev/null; }
  q="$x/usr/share/quickshell/dms"
  run node "$BATS_TEST_DIRNAME/fixtures/leave-test.js" "$q/Services/SessionService.qml"
  echo "$output"
  [ "$status" -eq 0 ]
  grep -qx 'logout: asks logout, then once' <<<"$output"
  grep -qx 'reboot: asks reboot, then once' <<<"$output"
  grep -qx 'softReboot: asks reboot, then once' <<<"$output"
  grep -qx 'rebootToFirmwareSetup: asks reboot, then once' <<<"$output"
  grep -qx 'poweroff: asks poweroff, then once' <<<"$output"
  grep -qx 'stays: nothing' <<<"$output"
  grep -qx 'another way out: the first stops, asks poweroff, then once' <<<"$output"
  grep -qx 'locked while it waits: poweroff --locked' <<<"$output"
  # the power button with the screen locked: the lock screen's own menu
  grep -qF 'SessionService.roninosLockPowerMenu();' "$q/DMSShellIPC.qml"
  grep -qF 'function onRoninosLockPowerMenu()' "$q/Modules/Lock/LockScreenContent.qml"
  grep -qx 'locked: --locked, says Writer, then nothing; again: once' <<<"$output"
  grep -qF 'SessionService.roninosStillOpen' "$q/Modules/Lock/Widgets/LockAuthWidget.qml"
  grep -qF 'x-roninos-leave' "$q/Services/NotificationService.qml"
  # IdleService needs SessionService to start: the other way round too, and the shell came up without its icons and
  # wallpaper (24 Dec)
  run grep -nE '(target|property[^:]*): *IdleService' "$q/Services/SessionService.qml"
  [ "$status" -eq 1 ]
}

@test "\"Reboot to Windows\" asks the open apps first: whoever stays does not find Windows at the next restart" {
  command -v node >/dev/null || { apt-get update -qq && apt-get install -y -qq nodejs >/dev/null; }
  run node "$BATS_TEST_DIRNAME/fixtures/boot-next-test.js" "$x/usr/share/quickshell/dms/Services"
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf '%s\n' 'Stay: stays' 'nothing unsaved: apps closed, efibootmgr --bootnext 0003, apps closed, systemctl reboot' \
    'an entry that changed: error Boot entry changed. Remove it and add it again. Ubuntu')" ]
}

@test "a PC that goes to sleep while the shell starts is locked by it at once, not after the 30 s the system waits" {
  command -v node >/dev/null || { apt-get update -qq && apt-get install -y -qq nodejs >/dev/null; }
  run node "$BATS_TEST_DIRNAME/fixtures/sleep-lock-test.js" "$x/usr/share/quickshell/dms/Services/SessionService.qml"
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf '%s\n' 'going to sleep: loginctl.lock' 'already locked: nothing' 'not to be locked: nothing' 'waking up: nothing' \
    'the setting comes while it goes to sleep: loginctl.lock' 'the setting turned on in use: nothing')" ]
}

@test "the power button with the screen locked opens its menu where the lock screen is drawn" {
  command -v node >/dev/null || { apt-get update -qq && apt-get install -y -qq nodejs >/dev/null; }
  run node "$BATS_TEST_DIRNAME/fixtures/lock-power-menu-test.js" "$x/usr/share/quickshell/dms"
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf '%s\n' 'one screen: eDP-1' 'on both, the second in use: HDMI-A-1' 'on the main one, in use: DP-1' \
    'on the main one, the other in use: DP-1')" ]
}

@test "a PC that goes to sleep again while still locked does not stay awake for 30 s" {
  command -v node >/dev/null || { apt-get update -qq && apt-get install -y -qq nodejs >/dev/null; }
  run node "$BATS_TEST_DIRNAME/fixtures/sleep-ready-test.js" "$x/usr/share/quickshell/dms/Modules/Lock/Lock.qml"
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf '%s\n' 'covered: loginctl.lockerReady' 'waking up: nothing' 'not covered yet: nothing' 'being opened: nothing' 'open: nothing')" ]
}

@test "a shell that dies while it is locking knows that it has to lock when it starts again" {
  # the mark it goes by came once the lock screen was drawn: the PC stayed closed, with nowhere to type the password (29 Dec)
  command -v node >/dev/null || { apt-get update -qq && apt-get install -y -qq nodejs >/dev/null; }
  run node "$BATS_TEST_DIRNAME/fixtures/lock-died-test.js" "$x/usr/share/quickshell/dms/Modules/Lock/Lock.qml"
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf '%s\n' 'asked for: locked' 'given up: open' 'logind is left out: nothing')" ]
  # and it is what the shell looks at as it starts
  grep -A1 'if (SessionService.locked || SessionService.lockedHint)' "$x/usr/share/quickshell/dms/Modules/Lock/Lock.qml" | grep -q 'followLoginctlLock();'
}

@test "the copy of the wallpaper that the lock screen shows is taken again if the screen changes meanwhile" {
  # its window gets the screen's size late: the copy was black, and so was every lock of that session (29 Dec)
  command -v node >/dev/null || { apt-get update -qq && apt-get install -y -qq nodejs >/dev/null; }
  run node "$BATS_TEST_DIRNAME/fixtures/lock-copy-test.js" copy "$x/usr/share/quickshell/dms"
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf '%s\n' 'nothing changes: kept' 'the wallpaper is loaded again: kept' 'twice: kept' \
    'another wallpaper: kept' 'it never loads again: nothing kept')" ]
}

@test "nothing is taken of the lock screen's wallpaper until its window is as big as the screen" {
  # one of another shape is shown stretched. At 1.25, 1.5 and 1.6 the window and the screen can be rounded apart
  command -v node >/dev/null || { apt-get update -qq && apt-get install -y -qq nodejs >/dev/null; }
  run node "$BATS_TEST_DIRNAME/fixtures/lock-copy-test.js" size "$x/usr/share/quickshell/dms"
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf '%s\n' 'copy: 500x500 waits, 1600x900 waits, 900x1600 waits, 2560x1440 taken, 1.25 taken, 1.5 taken, 1.6 taken, locked waits' \
    'sample: 500x500 waits, 1600x900 waits, 900x1600 waits, 2560x1440 taken, 1.25 taken, 1.5 taken, 1.6 taken, locked waits')" ]
}

@test "the sample that the lock screen's clock is placed by is taken again if the screen changes meanwhile" {
  # it is kept from one session to the next, so those of before are not used either
  command -v node >/dev/null || { apt-get update -qq && apt-get install -y -qq nodejs >/dev/null; }
  run node "$BATS_TEST_DIRNAME/fixtures/lock-copy-test.js" sample "$x/usr/share/quickshell/dms"
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf '%s\n' 'nothing changes: kept' 'the wallpaper is loaded again: kept' 'loaded again before it is read: kept' \
    'another scale before it is read: kept' 'another wallpaper: kept' 'it never loads again: nothing kept' 'one of before: not used')" ]
}

@test "the lock screen says that the password is wrong, also after it said which apps stay open" {
  command -v node >/dev/null || { apt-get update -qq && apt-get install -y -qq nodejs >/dev/null; }
  run node "$BATS_TEST_DIRNAME/fixtures/lock-message-test.js" "$x/usr/share/quickshell/dms/Modules/Lock/Widgets/LockAuthWidget.qml"
  echo "$output"
  [ "$status" -eq 0 ]
  grep -qx 'nothing: ' <<<"$output"
  grep -q '^an app stays open: Still open: Writer\.' <<<"$output"
  grep -qx 'wrong password: Incorrect password - try again' <<<"$output"
  grep -qx 'wrong password, an app stays open: Incorrect password - try again' <<<"$output"
  grep -qx 'too many, an app stays open: Too many attempts - locked out' <<<"$output"
  # both: which apps would lose something has to be read before leaving is chosen again
  grep -A1 '^the account is locked, an app stays open: The account is locked due to 3 failed logins\.$' <<<"$output" | grep -q '^Still open: Writer\.'
}

@test "the colours made for KDE apps are handed to them, and only the scheme in use" {
  python3 - "$x/usr/share/quickshell/dms/matugen/configs/kcolorscheme.toml" <<'PY'
import sys, tomllib
t = tomllib.load(open(sys.argv[1], "rb"))["templates"]
assert "/usr/libexec/roninos/kde-colors" in t["dmskcolorscheme"]["post_hook"], t
assert [n for n in t if "post_hook" in t[n]] == ["dmskcolorscheme"], t
PY
}

@test "open Qt 5 apps are told of new colours: qt5ct's settings file is touched, never made" {
  c="$BATS_TEST_TMPDIR/my config"; mkdir -p "$c/qt5ct"
  hook=$(python3 -c 'import sys, tomllib; print(tomllib.load(open(sys.argv[1], "rb"))["templates"]["dmsqt5ct"]["post_hook"])' "$x/usr/share/quickshell/dms/matugen/configs/qt5ct.toml")
  XDG_CONFIG_HOME="$c" sh -c "$hook"; [ ! -e "$c/qt5ct/qt5ct.conf" ]
  echo mine > "$c/qt5ct/qt5ct.conf"; touch -d 2020-01-01 "$c/qt5ct/qt5ct.conf"
  XDG_CONFIG_HOME="$c" sh -c "$hook"
  [ "$(stat -c %Y "$c/qt5ct/qt5ct.conf")" -gt 1700000000 ]; [ "$(cat "$c/qt5ct/qt5ct.conf")" = mine ]
}

@test "a notice keeps its text, colour and buttons until it is gone, and the next one is whole" {
  # its text went first and an icon alone was left for a moment (24 Dec)
  command -v node >/dev/null || { apt-get update -qq && apt-get install -y -qq nodejs >/dev/null; }
  run node "$BATS_TEST_DIRNAME/fixtures/toast-fade-test.js" "$x/usr/share/quickshell/dms/Services/ToastService.qml"
  echo "$output"
  [ "$status" -eq 0 ]
  grep -qx 'fading: false|Failed|2|why|cmd|cat|true' <<<"$output"
  grep -qx 'fading, folded: false, timer: false' <<<"$output"
  grep -qx 'new: true|Next|0||||false, folded: true, timer: true' <<<"$output"
  grep -qx 'queued: true|Waiting|1|||w|false' <<<"$output"
  grep -qx 'same category after it left: true|Failed again|2|||w|false' <<<"$output"
  # what keeps its surface while it fades is on before what kept it goes off, or it blinks
  grep -A4 'frozenWidth = toast.width;' "$x/usr/share/quickshell/dms/Modules/Toast.qml" | grep -v // | tr -d ' \n' | grep -qF 'frozenWidth=toast.width;closeTimer.restart();shouldBeVisible=false;'
}

@test "the menus of the desktop, the System Monitor and the Notepad get the keys" {
  q="$x/usr/share/quickshell/dms"
  # each patch in the file it is for: the desktop's own grab, the other two drawn inside their window
  grep -q 'ownFocusGrab: true' "$q/Modules/DesktopContextMenu.qml"
  grep -q 'inlineHost: targetWindow?.contentItem ?? null' "$q/Modules/ProcessList/ProcessContextMenu.qml"
  grep -q 'inlineHost: targetWindow?.contentItem ?? null' "$q/Modules/Notepad/NotepadTextEditor.qml"
  # inside its window nothing is blurred behind it, so it is opaque
  grep -q 'color: root.inlineHost ? Theme.withAlpha(Theme.cardSurface, 1) : Theme.readableSurfaceHigh' "$q/Widgets/DContextMenu.qml"
}

# only a click outside closed them: on Hyprland none asked for the keyboard (26 Dec)
@test "Esc closes the menus of a notification, of the bar's buttons and of the dock" {
  q="$x/usr/share/quickshell/dms"
  for f in Notifications/NotificationContextMenu DBar/Widgets/ClipboardButton DBar/Widgets/NotepadButton DBar/Widgets/RunningApps; do
    echo "$f"
    grep -A2 'layerNamespace: "dms:.*-context-menu"' "$q/Modules/$f.qml" | tr -d ' \n' | grep -q 'keyboardNavigable:trueownFocusGrab:true$'
  done
  for f in DockContextMenu DockTrashContextMenu; do grep -q '^    ownFocusGrab: true$' "$q/Modules/Dock/$f.qml"; done
  b="$q/Modules/Dock/DockContextMenuBase.qml"
  grep -q 'Keys.onEscapePressed: root.close()' "$b"
  grep -q 'WlrLayershell.keyboardFocus: keyboardFocusState.focus' "$b"
  # the keyboard goes back before the menu's window leaves, or nobody has it
  awk '/function close\(\)/{f=1} f{print} f&&/^    }/{exit}' "$b" | tr -d ' \n' | grep -qF 'holdsKeyboard=false;ownGrab.releaseBeforeUnmap();visible=false;'
}

# its frame asked who had the focus before the window had the keyboard, saw nobody, and kept it (26 Dec)
@test "the System Monitor opened from the bar gives the focus to its search or its open row" {
  f="$x/usr/share/quickshell/dms/Modules/ProcessList/ProcessListPopout.qml"
  got=$(awk '/function focusInitial\(\)/{f=1} f&&/forceActiveFocus\(\);|focusSearch\(\);|focusOverview\(\);/{print $1} f&&/function focusOverview\(\)/{exit}' "$f" | xargs); echo "$got"
  [ "$got" = "forceActiveFocus(); styleLoader.item.focusSearch(); focusOverview();" ]
}

# the finger that unlocks the PC could also approve what was waiting, or came, behind the lock screen (26 Dec)
@test "no administrator's request is asked for or approved while the session is locked" {
  q="$x/usr/share/quickshell/dms"
  command -v node >/dev/null || { apt-get update -qq && apt-get install -y -qq nodejs >/dev/null; }
  run node "$BATS_TEST_DIRNAME/fixtures/polkit-locked-test.js" "$q/Services/PolkitService.qml"
  echo "$output"
  [ "$status" -eq 0 ]
  grep -qx 'state unknown: shown -; refused early; waiting -' <<<"$output"
  grep -qx 'unlocked: shown a; refused -; waiting a' <<<"$output"
  grep -qx 'locked: shown -; refused a b c; waiting -' <<<"$output"
  grep -qx 'while locked: shown -; refused d; waiting -' <<<"$output"
  grep -qx 'only the session says so: shown -; refused e; waiting -' <<<"$output"
  grep -qx 'unlocked again: shown f; refused -; waiting f' <<<"$output"
  # the two password windows open for the requests the service lets through, not for the agent's
  grep -A4 'target: PolkitService$' "$q/DMSShell.qml" | grep -q 'function onRequestStarted()'
  grep -A4 'target: PolkitService$' "$q/Modules/DBar/Popouts/SystemUpdatePopout.qml" | grep -q 'function onRequestStarted()'
  ! grep -rn 'onAuthenticationRequestStarted' "$q" --include='*.qml' | grep -v 'Services/PolkitService.qml' || false
}

# in a new account the shell went light and GTK 3 apps stayed dark, until "Apply GTK colors" was pressed (26 Dec)
@test "GTK 3 apps go light and dark with the shell from the first day, and a theme chosen by hand stays" {
  q="$x/usr/share/quickshell/dms"
  command -v node >/dev/null || { apt-get update -qq && apt-get install -y -qq nodejs >/dev/null; }
  for t in adw-gtk3 adw-gtk3-dark; do
    mkdir -p "$BATS_TEST_TMPDIR/data/themes/$t/gtk-3.0"
    touch "$BATS_TEST_TMPDIR/data/themes/$t/gtk-3.0/"{gtk,gtk-dark}.css
  done
  run node "$BATS_TEST_DIRNAME/fixtures/gtk-theme-test.js" "$q" "$BATS_TEST_DIRNAME/../packages/roninos-session/files/home" "$BATS_TEST_TMPDIR/data"
  echo "$output"
  [ "$status" -eq 0 ]
  grep -qx 'to light: adw-gtk3; set: adw-gtk3' <<<"$output"
  grep -qx 'to dark: adw-gtk3-dark; set: adw-gtk3-dark' <<<"$output"
  grep -qx 'light already: adw-gtk3; set: -' <<<"$output"
  grep -qx 'another theme, to light: Adwaita; set: -' <<<"$output"
  grep -qx 'another theme, to dark: Breeze; set: -' <<<"$output"
  # the colours go in the account's copy of the theme, which an open app reads again with the theme;
  # ~/.config/gtk-3.0/gtk.css is read once, and an open app kept the mode before (26 Dec)
  grep -qx 'light colours: adw-gtk3; set: adw-gtk3' <<<"$output"
  grep -qx 'in the light theme: window_bg_color #eeeeee;' <<<"$output"
  grep -qx 'dark colours: adw-gtk3-dark; set: adw-gtk3-dark' <<<"$output"
  grep -qx 'in the dark theme: window_bg_color #111111; and the light one keeps: window_bg_color #eeeeee;' <<<"$output"
  grep -qx 'the copy has the new version: true window_bg_color #111111;' <<<"$output"
  grep -qx 'gtk.css as shipped: true true' <<<"$output"
  grep -qx 'own gtk.css, to light: adw-gtk3; set: adw-gtk3' <<<"$output"
  grep -qxF 'own gtk.css: copies none - kept * { color: red; }' <<<"$output"
}

# with the mode left to the wallpaper, the colours are made first and the mode is known after them (26 Dec)
@test "title bars are told of a new mode once it is saved, also a wallpaper's" {
  command -v node >/dev/null || { apt-get update -qq && apt-get install -y -qq nodejs >/dev/null; }
  run node "$BATS_TEST_DIRNAME/fixtures/mode-saved-test.js" "$x/usr/share/quickshell/dms"
  echo "$output"
  [ "$status" -eq 0 ]
  r='hyprctl reload'
  grep -qx "by hand: saved light, $r" <<<"$output"
  grep -qx 'by hand, not in Hyprland: saved light' <<<"$output"
  grep -qx "a light wallpaper: saved light, $r" <<<"$output"
  grep -qx "a dark wallpaper: saved dark, $r" <<<"$output"
  grep -qx 'a wallpaper of the same mode: -' <<<"$output"
  grep -qx 'a wallpaper, the mode by hand: -' <<<"$output"
}

# the list sorted itself between pressing and releasing a button, and the row that left lost the click (27 Dec)
@test "a click in the System Monitor is not lost when its list moves, with either button or a finger" {
  q="$x/usr/share/quickshell/dms"; f="$BATS_TEST_DIRNAME/fixtures/press-menu"; m="$BATS_TEST_TMPDIR/qs/DCommon"; v="$q/Modules/ProcessList/ProcessesView.qml"
  [ -x /usr/lib/qt6/bin/qmltestrunner ] || { apt-get update -qq && apt-get install -y -qq --no-install-recommends qt6-declarative-dev-tools qml6-module-qttest qml6-module-qtquick-templates >/dev/null; }
  # the package's own row and button; only the colours and the tooltip are made up
  mkdir -p "$m/Common" "$m/Widgets" "$BATS_TEST_TMPDIR/t"
  cp "$f"/{Style,I18n,DAnim}.qml "$m/Common"
  cp "$q"/DCommon/Widgets/{DListItem,StyledButton,StateLayer,DRipple}.qml "$f/DTooltipHost.qml" "$m/Widgets"
  printf '%s\n' 'module qs.DCommon.Common' 'singleton Style 1.0 Style.qml' 'singleton I18n 1.0 I18n.qml' 'DAnim 1.0 DAnim.qml' > "$m/Common/qmldir"
  { echo 'module qs.DCommon.Widgets'; for w in DListItem StyledButton StateLayer DRipple DTooltipHost; do echo "$w 1.0 $w.qml"; done; } > "$m/Widgets/qmldir"
  # when the order waits, in the package's own lines, with a sample every 200 ms
  { printf '%s\n' 'import QtQuick' 'Item {' 'property var contextMenu: null' 'property string expandedPid: ""' 'property var openGroups: ({})' 'property int forceRefreshCount: 0'
    # and what closing does to it
    printf '%s\n' 'function reconcileSort() {}' 'function updateProcesses() {}'
    grep '^    property bool active: visible$' "$v"
    sed -n '/^    onActiveChanged: {/,/^    }/p' "$v"
    grep '^    property Item heldRow' "$v" || true
    sed -n '/^    readonly property bool holdOrder:/,/^    Timer {/p' "$v"
    printf '%s\n' 'id: resumeHold' 'interval: 200' '}' '}'; } > "$BATS_TEST_TMPDIR/t/Hold.qml"
  cat "$BATS_TEST_TMPDIR/t/Hold.qml"
  cp "$f/tst_press_menu.qml" "$BATS_TEST_TMPDIR/t/"
  run env QT_QPA_PLATFORM=offscreen /usr/lib/qt6/bin/qmltestrunner -import "$BATS_TEST_TMPDIR" -input "$BATS_TEST_TMPDIR/t/tst_press_menu.qml"
  echo "$output"
  [ "$status" -eq 0 ]
  # fifteen cases, with the runner's start and end
  [[ "$output" == *'Totals: 17 passed, 0 failed, 0 skipped'* ]]
  # the rows of that list tell it
  grep -qxF '                        onHeldChanged: if (held) root.heldRow = this' "$v"
  grep -qE '^                        menuPressLimit: 0 ' "$v"
}

# it went down only if no button was held, and dragging holds one: the icon just moved stayed 8 px up (27 Dec)
@test "a dock icon comes down when the pointer leaves it, also while it is dragged" {
  q="$x/usr/share/quickshell/dms/Modules/Dock"; f="$BATS_TEST_DIRNAME/fixtures/dock-hover"; m="$BATS_TEST_TMPDIR/qs/Common"
  [ -x /usr/lib/qt6/bin/qmltestrunner ] || { apt-get update -qq && apt-get install -y -qq --no-install-recommends qt6-declarative-dev-tools qml6-module-qttest qml6-module-qtquick-templates >/dev/null; }
  mkdir -p "$m" "$BATS_TEST_TMPDIR/t"
  cp "$f"/{Theme,SettingsData}.qml "$m"
  printf '%s\n' 'module qs.Common' 'singleton Theme 1.0 Theme.qml' 'singleton SettingsData 1.0 SettingsData.qml' > "$m/qmldir"
  cp "$q/DockHoverBounce.qml" "$f/tst_dock_hover.qml" "$BATS_TEST_TMPDIR/t/"
  run env QT_QPA_PLATFORM=offscreen /usr/lib/qt6/bin/qmltestrunner -import "$BATS_TEST_TMPDIR" -input "$BATS_TEST_TMPDIR/t/tst_dock_hover.qml"
  echo "$output"
  [ "$status" -eq 0 ]
  # five cases, with the runner's start and end
  [[ "$output" == *'Totals: 7 passed, 0 failed, 0 skipped'* ]]
  # the three kinds of icon use it
  [ "$(grep -l 'DockHoverBounce {' "$q"/Dock{App,Trash,Launcher}Button.qml | wc -l)" = 3 ]
}

# put back where it was, it changed places with the next one, or made a folder with it if held (27 Dec)
@test "a dock icon put back in its place stays, and a neighbour gives way when its center is passed" {
  command -v node >/dev/null || { apt-get update -qq && apt-get install -y -qq nodejs >/dev/null; }
  run node "$BATS_TEST_DIRNAME/fixtures/dock-drag-test.js" "$x/usr/share/quickshell/dms"
  echo "$output"
  [ "$status" -eq 0 ]
  # every case, in the three directions of a dock
  [ "$output" = 'dock drags: 183, wrong: 0' ]
}

# the dock took the keyboard back from a folder it had just opened, and Esc reached nobody (28 Dec)
@test "the dock does not ask for the keyboard while one of its menus or folders is open" {
  command -v node >/dev/null || { apt-get update -qq && apt-get install -y -qq nodejs >/dev/null; }
  run node "$BATS_TEST_DIRNAME/fixtures/dock-keyboard-test.js" "$x/usr/share/quickshell/dms"
  echo "$output"
  [ "$status" -eq 0 ]
  # every state, in the frame and in its own window
  [ "$output" = 'dock states: 18, wrong: 0' ]
}

# Settings listed the whole registry, also what is made only for niri (27 Dec)
@test "Settings offers no plugin made only for another compositor, and keeps what is installed" {
  command -v node >/dev/null || { apt-get update -qq && apt-get install -y -qq nodejs >/dev/null; }
  run node "$BATS_TEST_DIRNAME/fixtures/plugins-here-test.js" "$x/usr/share/quickshell/dms"
  echo "$output"
  [ "$status" -eq 0 ]
  grep -qx 'in Hyprland: any none both hypr had' <<<"$output"
  grep -qx 'in niri: any none both niri two had' <<<"$output"
  grep -qx 'similar: BOTH gone' <<<"$output"
  grep -qx 'link to niri: NIRI: niri only' <<<"$output"
  grep -qx "link to both: asks: Install plugin 'BOTH' from the DMS registry?" <<<"$output"
  grep -qx 'link to nothing: Plugin not found: nothing' <<<"$output"
}

# with a panel of the bar open, a click on another button only closed it: 24 of 24 (28 Dec)
@test "the keyboard grab of an open panel lets the bar in, whatever comes first" {
  s="$x/usr/share/quickshell/dms"; f="$BATS_TEST_DIRNAME/fixtures/focus-grab"; t="$BATS_TEST_TMPDIR"
  [ -x /usr/lib/qt6/bin/qmltestrunner ] || { apt-get update -qq && apt-get install -y -qq --no-install-recommends qt6-declarative-dev-tools qml6-module-qttest >/dev/null; }
  mkdir -p "$t/qs" "$t/Quickshell" "$t/t/Widgets" "$t/t/Common"
  cp -r "$f/Common" "$t/qs/"
  cp -r "$f/Hyprland" "$f/Wayland" "$t/Quickshell/"
  cp "$s/Common/WorkspaceModel.js" "$t/t/Common/"
  cp "$s/Widgets/DFocusGrab.qml" "$t/t/Widgets/"
  cp "$f/tst_focus_grab.qml" "$t/t/"
  run env QT_QPA_PLATFORM=offscreen /usr/lib/qt6/bin/qmltestrunner -import "$t" -input "$t/t/tst_focus_grab.qml"
  echo "$output"
  [ "$status" -eq 0 ]
  # three cases, with the runner's start and end
  [[ "$output" == *'Totals: 5 passed, 0 failed, 0 skipped'* ]]
  # Qt stops following the list when it says this
  [[ "$output" != *'Binding loop'* ]]
}

# from one panel of the bar to another, what was typed went to the app: 18 of 25 with a shortcut (28 Dec)
@test "the keyboard stays with the panels while one takes over from another" {
  s="$x/usr/share/quickshell/dms"; f="$BATS_TEST_DIRNAME/fixtures/popout-handover"; t="$BATS_TEST_TMPDIR"
  [ -x /usr/lib/qt6/bin/qmltestrunner ] || { apt-get update -qq && apt-get install -y -qq --no-install-recommends qt6-declarative-dev-tools qml6-module-qttest >/dev/null; }
  mkdir -p "$t/qs" "$t/t/Widgets" "$t/t/Common"
  cp -r "$f/Common" "$f/Services" "$t/qs/"
  cp -r "$f/Quickshell" "$t/"
  cp "$s/Common/PopoutManager.qml" "$s/Common/KeyboardFocus.qml" "$t/qs/Common/"
  cp "$s/Common/WorkspaceModel.js" "$t/t/Common/"
  cp "$s/Widgets/DFocusGrab.qml" "$s/Widgets/KeyboardFocusState.qml" "$s/Widgets/PopoutHandOver.qml" "$t/t/Widgets/"
  cp "$f/Popout.qml" "$f/Shared.qml" "$f/tst_popout_handover.qml" "$t/t/"
  run env QT_QPA_PLATFORM=offscreen /usr/lib/qt6/bin/qmltestrunner -import "$t" -input "$t/t/tst_popout_handover.qml"
  echo "$output"
  [ "$status" -eq 0 ]
  # twelve cases, with the runner's start and end
  [[ "$output" == *'Totals: 14 passed, 0 failed, 0 skipped'* ]]
  [[ "$output" != *QWARN* ]]
  # the test plays the panels: these lines are what ties the real ones to it
  grep -q 'WlrLayershell.keyboardFocus: handOver.focus' "$s/Widgets/DPopoutSurface.qml"
  grep -q 'handingOver: !!PopoutManager.handOvers' "$s/Widgets/DPopout.qml"
  grep -q 'property bool keyboardSettled: shouldBeVisible && (_keyboardReady || !connected)' "$s/Widgets/DPopoutHost.qml"
  grep -A1 'function close()' "$s/Widgets/DPopoutHost.qml" | grep -q 'endHandOver(popoutHandle)'
  grep -A8 'function _finishClose()' "$s/Widgets/DPopoutHost.qml" | grep -q 'if (PopoutManager.handOvers\[_attachedScreenName\])'
}

# a click beside the buttons of "Text Editor is still open" was "Log out anyway": what was not saved was lost (29 Dec)
@test "a click on a notice does not press its buttons, and one that waits for an answer shows its whole text" {
  s="$x/usr/share/quickshell/dms"
  command -v node >/dev/null || { apt-get update -qq && apt-get install -y -qq nodejs >/dev/null; }
  run node "$BATS_TEST_DIRNAME/fixtures/notice-click-test.js" "$s/Modules/Notifications/NotificationActions.qml" \
    "$s/Modules/Notifications/Popup/NotificationPopup.qml" "$s/Services/NotificationService.qml" \
    "$s/Modules/Notifications/Center/NotificationKeyboardController.qml" "$s/Modules/Notifications/Center/NotificationCard.qml"
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf '%s\n' 'log out anyway, stay: nothing' 'one button: nothing' 'its own answer to a click: default gone' \
    'no buttons: closed' 'a cut text: opened' 'by keyboard, log out anyway, stay: nothing' 'by keyboard, its own answer: default' \
    'Enter, log out anyway, stay: nothing' 'Enter, its own answer: default' \
    'in the centre, log out anyway, stay: nothing' 'in the centre, its own answer: default')" ]
  # the ones inside a group of notices, by the same rule
  grep -q 'onBodyClicked: root.invokeAction(contextActions.defaultAction(notificationData))' "$s/Modules/Notifications/Center/NotificationCard.qml"
  grep -q 'collapsedLines: win.notificationData?.urgency === NotificationUrgency.Critical ? 8 : NotificationMetrics.collapsedLines' "$s/Modules/Notifications/Popup/NotificationPopup.qml"
  grep -q 'maximumLineCount: root.descriptionExpanded ? -1 : root.collapsedLines$' "$s/Modules/Notifications/NotificationCard.qml"
}

# a click on the other screen left the panel of the bar open, and the first one on the dock only closed it (28 Dec)
@test "a click outside a panel closes it on any screen, and one on the dock does its thing too" {
  s="$x/usr/share/quickshell/dms"; f="$BATS_TEST_DIRNAME/fixtures/popout-outside"; t="$BATS_TEST_TMPDIR"
  [ -x /usr/lib/qt6/bin/qmltestrunner ] || { apt-get update -qq && apt-get install -y -qq --no-install-recommends qt6-declarative-dev-tools qml6-module-qttest >/dev/null; }
  mkdir -p "$t/qs" "$t/t"
  cp -r "$f/Common" "$f/Services" "$f/Widgets" "$t/qs/"
  cp -r "$f/Quickshell" "$t/"
  cp "$s/Common/PopoutManager.qml" "$s/Common/KeyboardFocus.qml" "$s/Common/WorkspaceModel.js" "$s/Common/PopoutBounds.js" "$t/qs/Common/"
  for w in DFocusGrab KeyboardFocusState PopoutHandOver TransientSurfaceTracker DPopout DIdleSurface DPopoutSurface DockHole PanelDismisser; do
    cp "$s/Widgets/$w.qml" "$t/qs/Widgets/"
  done
  # attached properties, which a stand-in written in QML cannot have
  sed -i '/WlrLayershell\.\|BackgroundEffect\./d' "$t/qs/Widgets/DIdleSurface.qml" "$t/qs/Widgets/DPopoutSurface.qml"
  cp "$f"/*.qml "$t/t/"
  run env QT_QPA_PLATFORM=offscreen /usr/lib/qt6/bin/qmltestrunner -import "$t" -input "$t/t/tst_popout_outside.qml"
  echo "$output"
  [ "$status" -eq 0 ]
  # twenty-six cases, with the runner's start and end
  [[ "$output" == *'Totals: 28 passed, 0 failed, 0 skipped'* ]]
  [[ "$output" != *QWARN* ]]
  # the test plays the host, the bars and the docks: these lines are what ties the real ones to it
  grep -q 'readonly property bool sparesDock: shouldBeVisible && backgroundInteractive && !dragPassthrough && !overlayContent' "$s/Widgets/DPopoutHost.qml"
  grep -q 'readonly property Item contentMaskItem: contentMaskRect' "$s/Widgets/DPopoutHost.qml"
  grep -q 'KeyboardFocus.registerDock(dock)' "$s/Modules/Dock/DockBody.qml"
  grep -q 'readonly property rect clickBounds: reveal && hasApps && visible && (usesOverlayLayer || !fullscreenOnScreen) ? surfaceBounds : ' "$s/Modules/Dock/DockBody.qml"
  grep -A1 'PanelDismisser {' "$s/Modules/Dock/DockBody.qml" | grep -q 'anchors.fill: dockBackground'
  for w in Dock/Dock DBar/DBarWindow Frame/FrameWindow DIsland/IslandFreeHostWindow; do
    grep -A1 'PanelDismisser {' "$s/Modules/$w.qml" | grep -q 'screenName: '
  done
}

@test "the label of an item in the bar never covers an open panel, its own or another (28 Dec)" {
  # "CPU · Load 12%" stayed over the control centre and covered its Settings button
  command -v node >/dev/null || { apt-get update -qq && apt-get install -y -qq nodejs >/dev/null; }
  q="$x/usr/share/quickshell/dms"
  run node "$BATS_TEST_DIRNAME/fixtures/bar-label-test.js" "$q/Modules/DBar/Widgets/PillTooltip.qml"
  echo "$output"
  [ "$status" -eq 0 ]
  grep -qx 'no panel: shown' <<<"$output"
  grep -qx 'its own panel: held' <<<"$output"
  grep -qx 'another panel: held' <<<"$output"
  grep -qx 'a panel closing: shown' <<<"$output"
  grep -qx 'a panel on another screen: shown' <<<"$output"
  grep -qx 'panels that open by hovering: held' <<<"$output"
  # it looks again when a panel opens or closes: DMS tells it with this signal, not with a property
  grep -A4 '^        target: PopoutManager$' "$q/Modules/DBar/Widgets/PillTooltip.qml" | grep -q 'function onPopoutChanged()'
  grep -q '^    signal popoutChanged$' "$q/Common/PopoutManager.qml"
}

@test "the keyboard chosen in Settings does not keep the variant of the one chosen when installing (29 Dec)" {
  # installed in Catalan, "latam" in Settings: latam has no "cat", and Hyprland typed in English
  command -v node >/dev/null || { apt-get update -qq && apt-get install -y -qq nodejs >/dev/null; }
  run node "$BATS_TEST_DIRNAME/fixtures/keyboard-variant-test.js" "$x/usr/share/quickshell/dms/Services/HyprlandService.qml"
  [ "$status" -eq 0 ]
  grep -qx 'layout: kb_layout = "latam", kb_variant = "",' <<<"$output"
  grep -qx 'both: kb_layout = "es", kb_variant = "cat",' <<<"$output"
  grep -qx 'variant: kb_variant = "cat",' <<<"$output"
  # nothing chosen: the one chosen when installing, whole
  grep -qx 'none: ' <<<"$output"
  grep -qx 'model: ' <<<"$output"
}

@test "an urgent notice is not dropped while its window takes long to be drawn (29 Dec)" {
  # the question whether to keep an earlier version was taken for lost after a second, and nobody saw it
  command -v node >/dev/null || { apt-get update -qq && apt-get install -y -qq nodejs >/dev/null; }
  m="$x/usr/share/quickshell/dms/Modules/Notifications/Popup/NotificationPopupManager.qml"
  run node "$BATS_TEST_DIRNAME/fixtures/notice-late-test.js" "$m"
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf '%s\n' 'urgent, not drawn yet: stays' 'another, not drawn: gone at turn 2' 'drawn: stays' \
    'urgent, answered before it was drawn: gone at turn 1' 'urgent, closed: gone at turn 1')" ]
  grep -qx 'import Quickshell.Services.Notifications' "$m"   # where the urgencies are named
}
