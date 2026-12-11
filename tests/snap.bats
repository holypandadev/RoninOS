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

@test "the Overview opens on the Windows key's event, like GNOME's: windows, desktops strip, app search" {
  d="$x/usr/share/roninos/snap"
  grep -q '^    Overview {}$' "$d/shell.qml"
  grep -q 'event.name === "custom" && event.data === "roninos:overview"' "$d/Overview.qml"
  grep -q "blurEnabled: true" "$d/OverviewScreen.qml"
  grep -q 'target: "overview"' "$d/Overview.qml"
  # the dock shows above it (DMS's "dock overview" call, dms.bats)
  grep -q '"dms", "ipc", "call", "dock", "overview"' "$d/Overview.qml"
  grep -q 'ScreencopyView' "$d/OverviewScreen.qml"
  grep -q 'WlrLayershell.namespace: "roninos-overview"' "$d/OverviewScreen.qml"
  grep -q 'hl.dsp.window.move({ workspace' "$d/Overview.qml"
  grep -q 'DesktopEntries.applications.values' "$d/Overview.qml"
}

@test "Snap Assist and the Overview each turn off with a file RoninHub writes, read at every use" {
  d="$x/usr/share/roninos/snap"
  grep -q '"/.config/roninos/snap-assist.off"' "$d/shell.qml"
  grep -q '"/.config/roninos/overview.off"' "$d/Overview.qml"
  # read again at each drag, hover and Super+Z: no restart needed
  grep -q 'if (a\[0\] === "start" && root.snapOff()) return;' "$d/shell.qml"
  grep -q 'if (root.snapOff()) return;' "$d/shell.qml"
  # owner 2026-12-11: dynamic tiling turns Snap Assist off; turning tiling off brings back the
  # person's own choice (snap-assist.off is left as it was)
  grep -q '"/.config/roninos/tiling.on"' "$d/shell.qml"
  grep -q 'function snapOff() { snapOffFile.reload(); tilingFile.reload(); return snapOffFile.loaded || tilingFile.loaded; }' "$d/shell.qml"
  # with the Overview off, the Windows key opens the app launcher instead
  grep -q '"dms", "ipc", "call", "spotlight", "toggle"' "$d/Overview.qml"
}
