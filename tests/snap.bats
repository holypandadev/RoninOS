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
  [ "$(readlink "$x/usr/lib/systemd/user/graphical-session.target.wants/roninos-snap.service")" = ../roninos-snap.service ]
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

# It loads only into the Hyprland it was built against. With a new Hyprland and the same version of its
# own, installed PCs were offered nothing and apt held Hyprland back (found 23 Dec).
@test "a new Hyprland comes with a new roninos-snap, built against it" {
  v=$(sed -n '/^\[deb\.hyprland\]/,/^\[deb\.quickshell\]/s/^dsc = .*hyprland_\(.*\)\.dsc"$/\1/p' versions.toml)
  rev=$(sed -n '/^\[deb\.hyprland\]/,/^\[deb\.quickshell\]/s/^rev = //p' versions.toml)
  [ -n "$v" ]; [ -n "$rev" ]
  sed '/^ -- /q' packages/roninos-snap/debian/changelog | grep -qF "Hyprland $v~roninos13+$rev:"
  [ "$(dpkg-deb -f "$DEBS"/roninos-snap_*.deb Depends | grep -oE 'hyprland \(= [^)]*\)')" = "hyprland (= $v~roninos13+$rev)" ]
  # and its own number is above the one the last Hyprland came with
  dpkg --compare-versions "$(dpkg-parsechangelog -l packages/roninos-snap/debian/changelog -S Version)" gt 0.2.2
}

# Hyprland's plugins read its classes directly: with a class changed and the same ABI name, a plugin built
# before would load and end the session (review 23 Dec).
@test "a patch that changes what Hyprland's plugins see comes with a new ABI name" {
  # the lines the patches change in Hyprland's headers, but the ABI name itself
  headers=$(cat packages/hyprland/patches/*.patch | awk '/^--- /{next} /^\+\+\+ /{h=($2 ~ /\.hpp$/); if (h) print $2; next} h && /^[-+]/' | grep -v '_hlg_{}')
  names=$(grep -ohE '_roninos[0-9]+' packages/hyprland/patches/*.patch | sort | uniq -c | xargs)
  # one of these changed: raise the number in own-title-bar.patch (both places), rev of [deb.hyprland] and
  # [deb.hyprland-plugins] and roninos-snap's version, then write the new sum here
  [ "$(sha256sum <<<"$headers" | cut -c1-16) $names" = "98d3bf9a513a1a15 3 _roninos1" ]
  for d in "$DEBS"/hyprland-plugin-*.deb; do
    dpkg-deb -f "$d" Depends | tr ',' '\n' | tr -d ' ' | grep -E '^hyprland-abi-' | grep -qxF "$(dpkg-deb -f "$DEBS"/hyprland_*_amd64.deb Provides | tr ',' '\n' | tr -d ' ' | grep '^hyprland-abi-')"
  done
  # not the name of Debian's own build, nor of ours before the change
  ! dpkg-deb -f "$DEBS"/hyprland_*_amd64.deb Provides | grep -q 'hyprland-abi-5f53af4' || false
}
