#!/usr/bin/env bats
# dms: Dux Modular Shell with danksearch and dgop, prebuilt by upstream. Needs DEBS=<dir with built .debs>.

setup() {
  [ -n "${DEBS:-}" ] || skip "set DEBS to a directory of built packages"
  x=$(mktemp -d)
  for p in dms danksearch dgop; do dpkg-deb -x "$DEBS"/${p}_*_amd64.deb "$x"; done
}

@test "dms runs on trixie and is 2.1.2" {
  chmod 755 "$x"   # dms refuses to run as root: run it as nobody
  run setpriv --reuid=65534 --regid=65534 --clear-groups env HOME=/tmp "$x/usr/bin/dms" version
  [[ "$output" == *"2.1.2"* ]]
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

@test "dms depends on the quickshell that RoninOS ships and on its helpers" {
  d=$(dpkg-deb -f "$DEBS"/dms_*_amd64.deb Depends)
  # 0.3.2: older Quickshell collapses Hyprland 0.57's workspace addresses to workspace 0 (dms doctor)
  [[ "$d" == *"quickshell (>= 0.3.2)"* ]]
  [[ "$d" == *danksearch* ]]; [[ "$d" == *dgop* ]]; [[ "$d" == *matugen* ]]
  # Qt's Wayland platform plugin: without it DMS aborts at start ("no Qt platform plugin")
  [[ "$d" == *qt6-wayland* ]]
}

@test "Settings shows the icon theme's settings icon (Hatter), not the DMS logo" {
  s="$x/usr/share/quickshell/dms/Services/AppSearchService.qml"
  block=$(sed -n '/"dms_settings": {/,/}/p' "$s")
  # the dock draws built-in entries only from an SVG file (a plain icon name left it empty)
  [[ "$block" == *'icon: "svg:/usr/share/icons/Hatter-kde/apps/scalable/preferences-system.svg"'* ]]
  [[ "$block" != *dmsLogoPath* ]]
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
  for pair in dms_notepad:accessories-text-editor dms_sysmon:utilities-system-monitor \
              dms_colorpicker:color-picker dms_qr_generator:qr-creator; do
    id=${pair%%:*} icon=${pair#*:}
    block=$(sed -n "/\"$id\": {/,/}/p" "$s")
    [[ "$block" == *"icon: \"svg:/usr/share/icons/Hatter-kde/apps/scalable/$icon.svg\""* ]] || { echo "$id: $block"; false; }
  done
  ! grep -q 'icon: "svg+corner:" + dmsLogoPath' "$s" || false
  grep -qx 'Icon=accessories-text-editor' "$x/usr/share/applications/dev.duxlabs.shell.notepad.desktop"
}

@test "DMS does not tint its own windows' icons red in the bar and dock" {
  q="$x/usr/share/quickshell/dms/Modules"
  ! grep -n 'layer.enabled: .*isDmsAppId' "$q/DBar/Widgets/RunningApps.qml" "$q/DBar/Widgets/FocusedApp.qml" "$q/Dock/DockAppButton.qml" || false
}

@test "the dock shows DMS's own apps in their own colours, not painted with the text colour" {
  # 2026-12-16: the dock painted the icons of DMS's own apps (Settings, Notepad...) all over with
  # the theme's text colour, made for DMS's one-colour logo. Hatter's full-colour icons came out a
  # black tile in light mode and a flat pale grey one in dark. A colour the person picks still applies.
  b="$x/usr/share/quickshell/dms/Modules/Dock/DockAppButton.qml"
  block=$(sed -n '/readonly property color effectiveCoreIconColor: {/,/^    }/p' "$b")
  echo "$block"
  # no colour picked: nothing painted over the icon
  [ "$(grep -c 'return' <<< "$block")" -eq 4 ]
  [ "$(tail -n 2 <<< "$block" | head -n 1 | tr -d ' ')" = 'return"transparent";' ]
  ! grep -q 'return Theme.surfaceText;$' <<< "$(tail -n 2 <<< "$block")" || false
  # a picked colour, "primary" and "surface" still paint it
  grep -q 'return Theme.primary;' <<< "$block"
  grep -q 'return Theme.surfaceText;' <<< "$block"
  grep -q 'return coreIconColorOverride;' <<< "$block"
  # the icon goes to the renderer with that colour, and without a colour no effect layer is drawn
  grep -q 'colorOverride: effectiveCoreIconColor' "$b"
  grep -q 'readonly property bool hasColorOverride: colorOverride.a > 0' "$x/usr/share/quickshell/dms/DCommon/Widgets/DSVGIcon.qml"
  grep -q 'layer.enabled: root.hasColorEffect' "$x/usr/share/quickshell/dms/DCommon/Widgets/DSVGIcon.qml"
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
  grep -q '^    visible: BatteryService.batteryAvailable$' "$x/usr/share/quickshell/dms/Modules/DBar/Widgets/Battery.qml"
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
