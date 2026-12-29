#!/usr/bin/env bats
# roninos-snap: the Snap Assistant (Hyprland plugin + Quickshell overlay). Needs DEBS=<dir with built .debs>.

setup() {
  [ -n "${DEBS:-}" ] || skip "set DEBS to a directory of built packages"
  deb=$(ls "$DEBS"/roninos-snap_*_amd64.deb)
  x=$(mktemp -d)
  dpkg-deb -x "$deb" "$x"
}

@test "the plugin is a Hyprland plugin that reports drags and answers hyprctl" {
  so="$x/usr/lib/x86_64-linux-gnu/hyprland/plugins/libroninos-snap.so"
  [ -f "$so" ]
  syms=$(nm -D --defined-only "$so")
  grep -q 'pluginInit' <<<"$syms"
  grep -q 'pluginExit' <<<"$syms"
  grep -q 'pluginAPIVersion' <<<"$syms"
  # (short strings such as the event name are built into the code, not stored as text)
  for e in 'start,{},{}' 'hovermax,{},{},{},{}' '[roninos-snap] built for another Hyprland'; do strings "$so" | grep -qF "$e"; done
}

@test "it loads only into the Hyprland it was built against" {
  dep=$(dpkg-deb -f "$deb" Depends)
  echo "$dep"
  [[ "$dep" =~ hyprland\ \(=\ [0-9] ]]
  [[ "$dep" == *"quickshell (>= 0.3.2)"* ]]
}

@test "the overlay is installed and starts with the session" {
  [ -f "$x/usr/share/roninos/snap/shell.qml" ]
  [ -f "$x/usr/share/roninos/snap/SnapScreen.qml" ]
  grep -q 'ExecStart=/usr/bin/qs -p /usr/share/roninos/snap' "$x/usr/lib/systemd/user/roninos-snap.service"
  grep -q 'PartOf=graphical-session.target' "$x/usr/lib/systemd/user/roninos-snap.service"
  [ "$(readlink "$x/usr/lib/systemd/user/hyprland-session.target.wants/roninos-snap.service")" = ../roninos-snap.service ]
}

@test "the overlay is a user service only: no system unit, nothing stops it on upgrade" {
  # 2026-12-11: debhelper also installed it as a system unit (never enabled, but it does not belong there)
  [ ! -e "$x/usr/lib/systemd/system/roninos-snap.service" ]
  c=$(mktemp -d); dpkg-deb -e "$deb" "$c"
  ! grep -qs 'deb-systemd-invoke' "$c"/preinst "$c"/prerm "$c"/postinst "$c"/postrm || false
}

@test "the overlay offers Windows 11's snap layouts and the window picker" {
  q="$x/usr/share/roninos/snap/shell.qml"
  # halves, 2/3 + 1/3, thirds, half + two quarters, quarters, 1/4 + 1/2 + 1/4
  [ "$(grep -c '^        \[\[' "$q")" -eq 6 ]
  grep -q 'event.name === "roninossnap"' "$q"
  grep -q 'command: \["hyprctl", "roninossnap"\]' "$q"
  grep -q 'function layouts(): void' "$q"
  grep -q 'ScreencopyView' "$x/usr/share/roninos/snap/SnapScreen.qml"
  # it moves windows with Hyprland's Lua dispatchers
  grep -q 'hl.dsp.window.resize' "$q"
  grep -q 'hl.dsp.window.move' "$q"
}

@test "roninos-snap has no Overview (owner 2026-12-11: removed, fewer parts that can break)" {
  d="$x/usr/share/roninos/snap"
  [ ! -e "$d/Overview.qml" ]
  [ ! -e "$d/OverviewScreen.qml" ]
  ! grep -qi 'overview' "$d/shell.qml" || false
}

@test "Snap Assist turns off with a file RoninHub writes, read at every use" {
  d="$x/usr/share/roninos/snap"
  grep -q '"/.config/roninos/snap-assist.off"' "$d/shell.qml"
  # read again at each drag, hover and Super+Z: no restart needed
  grep -q 'if (a\[0\] === "start" && root.snapOff()) return;' "$d/shell.qml"
  grep -q 'if (root.snapOff()) return;' "$d/shell.qml"
  # owner 2026-12-11: dynamic tiling turns Snap Assist off; turning tiling off brings back the
  # person's own choice (snap-assist.off is left as it was)
  grep -q '"/.config/roninos/tiling.on"' "$d/shell.qml"
}

@test "turning dynamic tiling off gives Snap Assist back at once, not one drag later (owner 19 Dec)" {
  # Quickshell 0.3.2's reload() reads in the background: "loaded" still said what the file was at the
  # previous drag. The package's own snapOff(), run in real Quickshell (offscreen), answers at once.
  command -v qs >/dev/null || apt-get install -y -qq "$(realpath "$DEBS")"/quickshell_*_amd64.deb >/dev/null 2>&1 \
    || { apt-get update -qq >/dev/null 2>&1; apt-get install -y -qq "$(realpath "$DEBS")"/quickshell_*_amd64.deb >/dev/null 2>&1; }
  command -v qs >/dev/null
  d="$x/usr/share/roninos/snap"; p=$(mktemp -d); h=$(mktemp -d); mkdir -p "$h/.config/roninos"
  fn=$(grep -m1 '^ *function snapOff()' "$d/shell.qml")
  [ -n "$fn" ]
  cat > "$p/shell.qml" <<EOL
import QtQuick
import Quickshell
import Quickshell.Io
ShellRoot {
    id: root
    FileView { id: snapOffFile; path: Quickshell.env("HOME") + "/.config/roninos/snap-assist.off"; blockAllReads: true; printErrors: false }
    FileView { id: tilingFile; path: Quickshell.env("HOME") + "/.config/roninos/tiling.on"; blockAllReads: true; printErrors: false }
$fn
    Process { id: off; command: ["rm", "-f", Quickshell.env("HOME") + "/.config/roninos/tiling.on"]; onExited: console.log("SNAPOFF after-tiling-off " + root.snapOff()) }
    Process { id: on; command: ["touch", Quickshell.env("HOME") + "/.config/roninos/tiling.on"]; onExited: { console.log("SNAPOFF after-tiling-on " + root.snapOff()); off.running = true; } }
    Component.onCompleted: { console.log("SNAPOFF start " + root.snapOff()); on.running = true; }
    Timer { interval: 3000; running: true; onTriggered: Qt.quit() }
}
EOL
  out=$(HOME="$h" QT_QPA_PLATFORM=offscreen timeout 20 qs -p "$p" 2>&1 | grep -o 'SNAPOFF .*'); echo "$out"
  [ "$(printf '%s\n' "$out" | tr '\n' ,)" = "SNAPOFF start false,SNAPOFF after-tiling-on true,SNAPOFF after-tiling-off false," ]
}

@test "the layouts a resting pointer opens leave the rest of the screen and the keyboard alone" {
  # VM, 25 Dec: they covered the screen, so the click on the maximize button under the pointer only closed
  # them. The package's own functions and timer, run in real Quickshell (offscreen)
  command -v qs >/dev/null || apt-get install -y -qq "$(realpath "$DEBS")"/quickshell_*_amd64.deb >/dev/null 2>&1 \
    || { apt-get update -qq >/dev/null 2>&1; apt-get install -y -qq "$(realpath "$DEBS")"/quickshell_*_amd64.deb >/dev/null 2>&1; }
  command -v qs >/dev/null
  d="$x/usr/share/roninos/snap"; p=$(mktemp -d)
  fn=$(sed -n '/^    function takesKeyboard(/,/^    Connections {/p' "$d/shell.qml" | sed '$d')
  [ -n "$fn" ]
  cat > "$p/shell.qml" <<EOL
import QtQuick
import Quickshell
ShellRoot {
    id: root
    property var menu: null
    readonly property var hover: ({hover: true, active: "aa"})
    readonly property var superZ: ({hover: false})
$fn
    property int step: 0
    function said(what) { console.log("SNAP " + what + " " + (menu !== null)); }
    Timer {
        interval: 600; running: true; repeat: true; triggeredOnStart: true
        onTriggered: {
            switch (root.step++) {
            case 0:
                console.log("SNAP keyboard " + [takesKeyboard(null, hover), takesKeyboard(null, superZ), takesKeyboard({}, null), takesKeyboard(null, null)]);
                for (const m of [hover, superZ, null]) {
                    menu = m;
                    console.log("SNAP ends " + ["fullscreen", "closewindow", "movewindow", "workspace", "activespecial", "windowtitle"].map(n => endsHover(n, "")));
                    console.log("SNAP other window " + ["bb", "aa", ""].map(a => endsHover("activewindowv2", a)));
                }
                console.log("SNAP top " + [menuTop(300, 84, 1440), menuTop(1330, 84, 1440), menuTop(1331, 84, 1440), menuTop(50, 84, 120)]);
                menu = hover; hoverTimer.restart(); break;              // left the button, not in the box
            case 1: said("left"); menu = hover; hoverTimer.restart(); pointerInMenu = true; break;
            case 2: said("in the box"); pointerInMenu = false; break;
            case 3: said("left the box"); menu = superZ; hoverTimer.restart(); break;
            case 4: said("super+z"); menu = hover; pointerInMenu = true; menu = null; menu = hover; hoverTimer.restart(); break;   // chosen in the box, open again
            case 5: said("again"); Qt.quit();
            }
        }
    }
}
EOL
  out=$(HOME="$p" QT_QPA_PLATFORM=offscreen timeout 20 qs -p "$p" 2>&1 | grep -o 'SNAP .*'); echo "$out"
  [ "$(sed -n 1p <<<"$out")" = "SNAP keyboard false,true,true,false" ]
  [ "$(sed -n 2p <<<"$out")" = "SNAP ends true,true,true,true,true,false" ]
  [ "$(sed -n 3p <<<"$out")" = "SNAP other window true,false,false" ]
  [ "$(sed -n 4,7p <<<"$out" | grep -c true || true)" = 0 ]
  # under the button (its middle at 300 and 1330 on a screen of 1440), then over it: never on it
  [ "$(sed -n 8p <<<"$out")" = "SNAP top 318,1348,1229,8" ]
  [ "$(sed -n 9,13p <<<"$out" | tr '\n' ,)" = "SNAP left false,SNAP in the box true,SNAP left the box false,SNAP super+z true,SNAP again false," ]
  # and the overlay asks them (seen working in a VM: this only keeps the calls there)
  grep -q 'snap.takesKeyboard(snap.picker, snap.menu)' "$d/SnapScreen.qml"
  grep -q 'snap.menuTop(snap.menu.y - win.mon.y, height, win.height)' "$d/SnapScreen.qml"
  grep -q 'win.hoverMenu ? menuBox : catcher' "$d/SnapScreen.qml"
  grep -q 'root.endsHover(event.name, event.data)' "$d/shell.qml"
  strings "$x/usr/lib/x86_64-linux-gnu/hyprland/plugins/libroninos-snap.so" | grep -qF 'hoverend,{}'
}

@test "the Snap Assistant measures a screen as it is now, not as it was when the session started" {
  # VM, 25 Dec: after a new scale it put windows with the old size, and on the wrong screen. The package's own
  # functions, run in real Quickshell (offscreen: one screen of 800x800) against an old answer from Hyprland
  command -v qs >/dev/null || apt-get install -y -qq "$(realpath "$DEBS")"/quickshell_*_amd64.deb >/dev/null 2>&1 \
    || { apt-get update -qq >/dev/null 2>&1; apt-get install -y -qq "$(realpath "$DEBS")"/quickshell_*_amd64.deb >/dev/null 2>&1; }
  command -v qs >/dev/null
  d="$x/usr/share/roninos/snap"; p=$(mktemp -d)
  fn=$(sed -n '/^    function box(/,/^    }/p; /^    function workArea(/,/^    }/p' "$d/shell.qml")
  [ "$(grep -c 'function' <<<"$fn")" = 2 ]
  # and Super+Z the window: the layouts opened where it was before it was maximized
  z=$(sed -n '/^    function menuFor(/,/^    }/p' "$d/shell.qml" | sed 's/Hyprland\.monitors/monitors/'); [ -n "$z" ]
  cat > "$p/shell.qml" <<EOL
import QtQuick
import Quickshell
ShellRoot {
    property var menu: null
    readonly property var monitors: ({values: [{id: 0, name: "a"}, {id: 1, name: "b"}]})
$fn
$z
    Component.onCompleted: {
        for (const answer of ['', '{}', '{"address":"0xaa","monitor":5,"at":[1,2],"size":[3,4]}', '{"address":"0xaa","monitor":1,"at":[2563,70],"size":[1914,1007]}']) {
            menuFor(answer);
            console.log("SNAP super+z " + (menu ? [menu.monitor.name, menu.address, menu.x, menu.y, menu.hover] : "none"));
        }
        const s = Quickshell.screens[0], old = {x: 100, y: 50, width: 2560, height: 1440, scale: 1, reserved: [3, 40, 3, 3]};
        const here = workArea({name: s.name, lastIpcObject: old}), gone = workArea({name: "gone", lastIpcObject: old});
        console.log("SNAP here " + [here.x - s.x, here.y - s.y, s.width - here.w, s.height - here.h, s.width !== 2560]);
        console.log("SNAP gone " + [gone.x, gone.y, gone.w, gone.h]);
        Qt.quit();
    }
}
EOL
  out=$(HOME="$p" QT_QPA_PLATFORM=offscreen timeout 20 qs -p "$p" 2>&1 | grep -o 'SNAP .*'); echo "$out"
  [ "$out" = "SNAP super+z none
SNAP super+z none
SNAP super+z none
SNAP super+z b,0xaa,3520,110,false
SNAP here 3,40,6,43,true
SNAP gone 103,90,2554,1397" ]
}

@test "a window is restored, and moved to the screen it is snapped on, before it gets its place" {
  # VM, 25 Dec: dropped with its middle on the other screen, it was put back by coordinates alone and stayed in
  # that screen's workspace. And Hyprland does not move a maximized window. The package's own place(), run in real Quickshell (offscreen), says what it asks for
  command -v qs >/dev/null || apt-get install -y -qq "$(realpath "$DEBS")"/quickshell_*_amd64.deb >/dev/null 2>&1 \
    || { apt-get update -qq >/dev/null 2>&1; apt-get install -y -qq "$(realpath "$DEBS")"/quickshell_*_amd64.deb >/dev/null 2>&1; }
  command -v qs >/dev/null
  d="$x/usr/share/roninos/snap"; p=$(mktemp -d)
  fn=$(sed -n '/^    function workspaceFor(/,/^    }/p; /^    function place(/,/^    }/p' "$d/shell.qml" | sed 's/Hyprland\.dispatch(/said(/')
  grep -q 'function place' <<<"$fn"
  cat > "$p/shell.qml" <<EOL
import QtQuick
import Quickshell
ShellRoot {
    property string lastPlaced: ""
    property var pendingFix: ({})
    property var ws: ({id: 1, name: "1"})
    QtObject { id: fixTimer; function restart() {} }
    function said(what) { console.log("SNAP " + what); }
    function monitorAt(x, y) { return {id: 7, activeWorkspace: ws}; }
    function workArea(m) { return {x: 0, y: 40, w: 2560, h: 1400}; }
$fn
    Component.onCompleted: {
        const r = {x: 1284, y: 40, w: 1276, h: 700};
        place("0xaa", r, [30, 0, 0, 0]);
        ws = {id: -1337, name: "work"}; place("0xaa", r, [30, 0, 0, 0]);
        ws = null; place("0xaa", r, [30, 0, 0, 0]);
        Qt.quit();
    }
}
EOL
  out=$(HOME="$p" QT_QPA_PLATFORM=offscreen timeout 20 qs -p "$p" 2>&1 | grep -o 'SNAP .*'); echo "$out"
  # what it asks Hyprland for runs in Lua for each kind of window: restore, workspace, size, place
  [ "$(grep -c . <<<"$out")" = 14 ]
  command -v lua5.4 >/dev/null || apt-get install -y -qq lua5.4 >/dev/null 2>&1 || { apt-get update -qq >/dev/null 2>&1; apt-get install -y -qq lua5.4 >/dev/null 2>&1; }
  asks() {   # <fullscreen> <id of its workspace's monitor, or nil> <which place(): 0, 1 or 2>
    { cat <<EOL
local w = {fullscreen = $1, workspace = {monitor = $2 and {id = $2}}}
local function d(name) return function(t) return name .. (t and t.action or "") .. (t and t.workspace or "") end end
hl = {get_window = function(s) return s == "address:0xaa" and w or nil end,
      dsp = {no_op = d("-"), window = {fullscreen = d("fullscreen "), move = d("move "), resize = d("resize"), alter_zorder = d("top")}}}
local out = {}
EOL
      sed -n "$(($3 * 5 + 1)),$(($3 == 2 ? 14 : $3 * 5 + 5))p" <<<"$out" | sed 's/^SNAP \(.*\)$/out[#out + 1] = \1/'
      echo 'print(table.concat(out, ","))'; } | lua5.4 -; }
  [ "$(asks 0 7 0)" = "-,-,resize,move ,top" ]
  [ "$(asks 1 7 0)" = "fullscreen unset,-,resize,move ,top" ]
  [ "$(asks 2 7 0)" = "-,-,resize,move ,top" ]
  [ "$(asks 0 4 0)" = "-,move 1,resize,move ,top" ]
  [ "$(asks 0 nil 0)" = "-,move 1,resize,move ,top" ]
  [ "$(asks 0 4 1)" = "-,move name:work,resize,move ,top" ]
  [ "$(asks 1 4 2)" = "fullscreen unset,resize,move ,top" ]
  grep -qF 'SNAP hl.dsp.window.move({ x = 1284, y = 70, window = "address:0xaa" })' <<<"$out"
}

# It loads only into the Hyprland it was built against. With a new Hyprland and the same version of its
# own, installed PCs were offered nothing and apt held Hyprland back (found 23 Dec).
@test "a window is snapped where it is dropped, even if the last move was not told" {
  # VM, 25 Dec: dropped in the corner at 2559,0 with the last move at 2503,20, it stayed loose there. The
  # package's own handle() and zoneAt(), run in real Quickshell (offscreen)
  command -v qs >/dev/null || apt-get install -y -qq "$(realpath "$DEBS")"/quickshell_*_amd64.deb >/dev/null 2>&1 \
    || { apt-get update -qq >/dev/null 2>&1; apt-get install -y -qq "$(realpath "$DEBS")"/quickshell_*_amd64.deb >/dev/null 2>&1; }
  command -v qs >/dev/null
  d="$x/usr/share/roninos/snap"; p=$(mktemp -d)
  fn=$(sed -n '/^    function zoneAt(/,/^    }/p; /^    function handle(/,/^    }/p' "$d/shell.qml" | sed 's/Hyprland\.refreshMonitors()//')
  [ "$(grep -c '^    function' <<<"$fn")" = 2 ]
  cat > "$p/shell.qml" <<EOL
import QtQuick
import Quickshell
ShellRoot {
    id: root
    property var picker: null
    property var menu: null
    property var zone: null
    property string dragAddress: ""
    property var dragExtents: [0, 0, 0, 0]
    property var flyoutMonitor: null
    property bool off: false
    readonly property int edge: 3
    readonly property int cornerSize: 120
    function snapOff() { return off; }
    function box(m) { return m; }
    function monitorAt(x, y) { return x < 2560 ? {name: "a", x: 0, y: 0, w: 2560, h: 1440} : {name: "b", x: 2560, y: 0, w: 1920, h: 1080}; }
    function flyoutHit() { return null; }
    function zoneRect(z) { return z; }
    function focusLastPlaced() {}
    function place(address, r, ext) { console.log("SNAP fills " + r.monitor.name); }
    function snap(address, ext, m, layout, cell) { console.log("SNAP to " + [m.name, layout, cell]); }
$fn
    Component.onCompleted: {
        for (const d of [[2503, 20, 2559, 0], [2559, 540, 2560, 540], [1200, 300, 1000, 0], [2559, 0, 2400, 300]]) {
            handle("start,0xaa,30,0,0,0"); handle("move," + d[0] + "," + d[1]); handle("end,0xaa," + d[2] + "," + d[3]);
            console.log("SNAP done " + [dragAddress === "", zone, flyoutMonitor]);
        }
        off = true; handle("start,0xaa,30,0,0,0"); handle("end,0xaa,0,540");
        Qt.quit();
    }
}
EOL
  out=$(HOME="$p" QT_QPA_PLATFORM=offscreen timeout 20 qs -p "$p" 2>&1 | grep -o 'SNAP .*'); echo "$out"
  [ "$out" = "SNAP to a,4,1
SNAP done true,,
SNAP to b,0,0
SNAP done true,,
SNAP fills a
SNAP done true,,
SNAP done true,," ]
}

@test "a new Hyprland comes with a new roninos-snap, built against it" {
  v=$(sed -n '/^\[deb\.hyprland\]/,/^\[deb\.quickshell\]/s/^dsc = .*hyprland_\(.*\)\.dsc"$/\1/p' versions.toml)
  rev=$(sed -n '/^\[deb\.hyprland\]/,/^\[deb\.quickshell\]/s/^rev = //p' versions.toml)
  [ -n "$v" ]; [ -n "$rev" ]
  sed '/^ -- /q' packages/roninos-snap/debian/changelog | grep -qF "Hyprland $v~roninos13+$rev:"
  [ "$(dpkg-deb -f "$DEBS"/roninos-snap_*.deb Depends | grep -oE 'hyprland \(= [^)]*\)')" = "hyprland (= $v~roninos13+$rev)" ]
  # and its own number is above the one the last Hyprland came with
  dpkg --compare-versions "$(dpkg-parsechangelog -l packages/roninos-snap/debian/changelog -S Version)" gt 0.2.2
}

# g++ makes a class's or an inline function's static one for the whole process: every plugin would use the first
# one's, its ABI name included, so one built for another Hyprland would be accepted (26 Dec)
@test "each Hyprland plugin of ours keeps its own statics, its ABI name among them" {
  d=$(mktemp -d); n=0
  for f in "$DEBS"/hyprland-plugin-*.deb "$DEBS"/roninos-snap_*.deb; do
    case $f in *-dbgsym_*) continue;; esac
    dpkg-deb -x "$f" "$d"
  done
  for so in "$d"/usr/lib/x86_64-linux-gnu/hyprland/plugins/*.so; do
    n=$((n + 1)); echo "$so"
    nm -D "$so" > "$d/nm"
    grep -q ' W __hyprland_api_get_client_hash$' "$d/nm"
    [ "$(awk '$2 == "u"' "$d/nm" | tee /dev/stderr | wc -l)" = 0 ]
    # without them it would leave the memory when unloaded, which it never did
    readelf -d "$so" | grep -q NODELETE
  done
  [ "$n" = 5 ]
}

# Hyprland's plugins read its classes directly: with a class changed and the same ABI name, a plugin built
# before would load and end the session (review 23 Dec).
@test "a patch that changes what Hyprland's plugins see comes with a new ABI name" {
  # the lines the patches change in Hyprland's headers, but the ABI name itself
  headers=$(cat packages/hyprland/patches/*.patch | awk '/^--- /{next} /^\+\+\+ /{h=($2 ~ /\.hpp$/); if (h) print $2; next} h && /^[-+]/' | grep -v '_hlg_{}')
  names=$(grep -ohE '_roninos[0-9]+' packages/hyprland/patches/*.patch | sort | uniq -c | xargs)
  # one of these changed: raise the number in own-title-bar.patch (both places), rev of [deb.hyprland] and
  # [deb.hyprland-plugins] and roninos-snap's version, then write the new sum here. A header of our own that no
  # plugin reads (BarMargin.hpp) changes only the sum
  [ "$(sha256sum <<<"$headers" | cut -c1-16) $names" = "3916e84fa01f7e5e 3 _roninos2" ]
  for d in "$DEBS"/hyprland-plugin-*.deb; do
    dpkg-deb -f "$d" Depends | tr ',' '\n' | tr -d ' ' | grep -E '^hyprland-abi-' | grep -qxF "$(dpkg-deb -f "$DEBS"/hyprland_*_amd64.deb Provides | tr ',' '\n' | tr -d ' ' | grep '^hyprland-abi-')"
  done
  # not the name of Debian's own build, nor of ours before the change
  ! dpkg-deb -f "$DEBS"/hyprland_*_amd64.deb Provides | grep -q 'hyprland-abi-5f53af4' || false
}

# hyprland-dialog dies without 3D, and Hyprland crashes when the program it looked for at start is gone
@test "Hyprland asks its questions with roninos-dialog, which comes in its own package" {
  d=$(ls "$DEBS"/hyprland_*_amd64.deb)
  dpkg-deb -c "$d" | grep -qE '^-rwxr-xr-x root/root .* \./usr/bin/roninos-dialog$'
  # the three places that look for it, and the one that starts it
  [ "$(grep -cE '^\+.*(executableExistsInPath|CProcess proc)\("roninos-dialog"' packages/hyprland/patches/own-dialog.patch)" = 4 ]
  for p in python3-gi gir1.2-gtk-4.0; do
    dpkg-deb -f "$d" Depends | tr ',' '\n' | tr -d ' ' | grep -qxF "$p"
  done
}

@test "roninos-dialog reads only its own tags and never drops the rest" {
  dpkg-deb --fsys-tarfile "$(ls "$DEBS"/hyprland_*_amd64.deb)" | tar -xO ./usr/bin/roninos-dialog > "$BATS_TEST_TMPDIR/d"
  run python3 - "$BATS_TEST_TMPDIR/d" <<'P'
import sys
code = open(sys.argv[1]).read()
assert code.endswith("\n\nmain()\n")
exec(code[: -len("main()\n")])
for text in ("<b>a&b</b><br/>c", "<b>open", "</b>x<b>", "<b>a<i>b</b>c</i>", "<a href='x'>y</a>", r"C:\new\notes.txt"):
    print(markup(text).replace("\n", "|"))
print(options(["--title", b"bad \xff title".decode("utf-8", "surrogateescape")])["title"].encode())
print(markup("line\n" * 300 + "question").count("\n"), markup("line\u2028\u2029" * 300 + "question").count("\n"), markup("word " * 9000 + "\nquestion")[-8:], len(markup("w" * 9000)))
P
  [ "$output" = "<b>a&amp;b</b>|c
&lt;b&gt;open
&lt;/b&gt;x&lt;b&gt;
&lt;b&gt;a&lt;i&gt;b&lt;/b&gt;c&lt;/i&gt;
&lt;a href='x'&gt;y&lt;/a&gt;
C:\new\notes.txt
b'bad \xef\xbf\xbd title'
11 11 question 851" ]
  [ "$status" -eq 0 ]
}

@test "safe mode says in plain words what happened, in Spanish too, and hyprbars draws a title on one line" {
  dpkg-deb --fsys-tarfile "$(ls "$DEBS"/hyprland_*_amd64.deb)" | tar -xO ./usr/bin/Hyprland > "$BATS_TEST_TMPDIR/H"
  for t in 'The desktop crashed and started again.' 'Load my settings' 'El escritorio fall' 'Cargar mis ajustes' 'Abrir los informes del fallo'; do
    grep -qaF "$t" "$BATS_TEST_TMPDIR/H"
  done
  # Hyprland's own text, which named a terminal RoninOS does not have
  ! grep -qaF 'SUPER+Q for kitty' "$BATS_TEST_TMPDIR/H" || false
  # the other languages' texts get theirs when the window opens
  grep -qxF '+        Hyprutils::String::replaceInString(description, name, "GNOME Terminal");' packages/hyprland/patches/own-dialog.patch
  grep -qF 'replaceInString(TITLE, brk, " ")' packages/hyprland-plugins/patches/one-line-title.patch
}

# after a crash its shortcuts have to open something
@test "Hyprland's configuration after a crash calls programs RoninOS has" {
  dpkg-deb --fsys-tarfile "$(ls "$DEBS"/hyprland_*_amd64.deb)" | tar -xO ./usr/share/hypr/hyprland.lua > "$BATS_TEST_TMPDIR/h.lua"
  run grep -E '^local (terminal|fileManager|menu) ' "$BATS_TEST_TMPDIR/h.lua"
  [ "$output" = 'local terminal    = "xdg-terminal-exec"
local fileManager = "nautilus"
local menu        = "dms ipc call launcher open"' ]
}

# roninos-power-key keeps systemd from the button while the session lasts, and a crash does not end it: with nothing
# here for it, the button did nothing until the person's own configuration was back (29 Dec)
@test "after a crash the PC's power button does what it does in RoninOS's own configuration" {
  dpkg-deb --fsys-tarfile "$(ls "$DEBS"/hyprland_*_amd64.deb)" | tar -xO ./usr/share/hypr/hyprland.lua > "$BATS_TEST_TMPDIR/h.lua"
  ours=$(grep '^hl.bind("XF86PowerOff"' packages/roninos-session/files/home/.config/hypr/hyprland.lua)
  [ -n "$ours" ]
  grep -qxF -- "$ours" "$BATS_TEST_TMPDIR/h.lua"
}

# With the keyring closed (signing in without a password), an app that waits for it answers nothing: the notice that it
# does not respond opened over the password's window and took the keyboard (29 Dec)
@test "Hyprland knows the keyring's password window, which no notice may cover" {
  dpkg-deb --fsys-tarfile "$(ls "$DEBS"/hyprland_*_amd64.deb)" | tar -xO ./usr/bin/Hyprland > "$BATS_TEST_TMPDIR/hl"
  grep -qa gcr-prompter "$BATS_TEST_TMPDIR/hl"
}
