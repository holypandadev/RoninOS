// RoninOS Overview, like GNOME's Activities: the Windows key shows every window of the desktop
// side by side over the wallpaper, the desktops in a strip above them and a search box on top.
//  * Click a window to go to it; drag it onto a desktop in the strip to move it there.
//  * Click a desktop in the strip to see its windows; the last one in the strip is a new, empty one.
//  * Type to search the apps; Enter starts the first one.
//  * The Windows key again, Esc or a click on the wallpaper goes back.
// Hyprland sends the Windows key here as the event "custom>>roninos:overview" (keys.lua). DMS shows
// its dock above the overview while it is open (RoninOS's "dock overview" IPC call).
import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io

Scope {
    id: overview

    property bool open: false      // the overview's windows exist
    property bool shown: false     // windows in their overview places (false: where they really are)
    property string query: ""
    property string wallpaper: "/usr/share/backgrounds/roninos/RoninOS-Wallpaper-4K-Katana.png"
    readonly property int duration: 260

    function show() {
        if (open) return;
        Hyprland.refreshMonitors();
        Hyprland.refreshWorkspaces();
        Hyprland.refreshToplevels();
        wallProc.running = true;
        query = "";
        open = true;
        shownTimer.restart();
        dock(true);
    }
    function hide() {
        if (!open || !shown && closeTimer.running) return;
        shown = false;
        dock(false);
        closeTimer.restart();
    }
    function toggle() { if (open && shown) hide(); else show(); }

    function dock(on) {
        dockProc.command = ["dms", "ipc", "call", "dock", "overview", on ? "true" : "false"];
        dockProc.running = true;
    }

    // go to a window: its desktop, then the window itself
    function activate(t) {
        Hyprland.dispatch(`hl.dsp.focus({ window = "address:0x${t.address}" })`);
        Hyprland.dispatch(`hl.dsp.window.alter_zorder({ mode = "top", window = "address:0x${t.address}" })`);
        hide();
    }
    function closeWindow(t) {
        Hyprland.dispatch(`hl.dsp.window.close({ window = "address:0x${t.address}" })`);
        refreshSoon.restart();
    }
    function switchTo(id) {
        Hyprland.dispatch(`hl.dsp.focus({ workspace = ${id} })`);
        refreshSoon.restart();
    }
    function moveTo(t, id) {
        Hyprland.dispatch(`hl.dsp.window.move({ workspace = ${id}, follow = false, window = "address:0x${t.address}" })`);
        refreshSoon.restart();
    }
    function launch(entry) {
        if (!entry) return;
        entry.execute();
        hide();
    }

    // the apps matching the search, best first: name starts with it, then name contains it,
    // then its generic name, keywords or description do
    function results(q) {
        q = q.trim().toLowerCase();
        if (!q) return [];
        const scored = [];
        for (const e of DesktopEntries.applications.values) {
            if (e.noDisplay) continue;
            const name = (e.name || "").toLowerCase();
            const more = [e.genericName || "", e.comment || "", (e.keywords || []).join(" ")].join(" ").toLowerCase();
            let s = name.startsWith(q) ? 0 : name.includes(q) ? 1 : more.includes(q) ? 2 : -1;
            if (s >= 0) scored.push({s: s, e: e});
        }
        scored.sort((a, b) => a.s - b.s || a.e.name.localeCompare(b.e.name));
        return scored.slice(0, 24).map(x => x.e);
    }

    // GNOME-like window layout: the windows in rows, in their left-to-right order, as big as fits
    // (at most 80% of their size, so that one window still reads as the overview). sizes: [[w, h], ...]; returns [{x, y, w, h}] inside areaW x areaH.
    function layout(sizes, areaW, areaH) {
        const n = sizes.length, gap = 28;
        if (n === 0) return [];
        let best = null;
        for (let rows = 1; rows <= n; rows++) {
            const per = Math.ceil(n / rows), split = [];
            for (let i = 0; i < n; i += per) split.push(sizes.slice(i, i + per).map((s, k) => i + k));
            // the gaps keep their size: only the windows shrink
            let scale = 0.8, tall = 0;
            for (const r of split) {
                scale = Math.min(scale, (areaW - gap * (r.length - 1)) / r.reduce((a, i) => a + sizes[i][0], 0));
                tall += Math.max(...r.map(i => sizes[i][1]));
            }
            scale = Math.min(scale, (areaH - gap * (split.length - 1)) / tall);
            if (!best || scale > best.scale + 0.001) best = {scale: scale, split: split};
        }
        const sc = best.scale, out = new Array(n);
        const heights = best.split.map(r => Math.max(...r.map(i => sizes[i][1])) * sc);
        let y = (areaH - heights.reduce((a, b) => a + b, 0) - gap * (best.split.length - 1)) / 2;
        best.split.forEach((r, k) => {
            const rowW = r.reduce((a, i) => a + sizes[i][0] * sc, 0) + gap * (r.length - 1);
            let x = (areaW - rowW) / 2;
            for (const i of r) {
                const w = sizes[i][0] * sc, h = sizes[i][1] * sc;
                out[i] = {x: x, y: y + (heights[k] - h) / 2, w: w, h: h};
                x += w + gap;
            }
            y += heights[k] + gap;
        });
        return out;
    }

    Timer { id: shownTimer; interval: 16; onTriggered: overview.shown = true }
    Timer { id: closeTimer; interval: overview.duration; onTriggered: { overview.open = false; overview.query = ""; } }
    Timer { id: refreshSoon; interval: 120; onTriggered: { Hyprland.refreshWorkspaces(); Hyprland.refreshToplevels(); } }

    Process { id: dockProc }
    Process {
        id: wallProc
        command: ["dms", "ipc", "call", "wallpaper", "get"]
        stdout: StdioCollector {
            onStreamFinished: {
                const p = text.trim();
                if (p.startsWith("/")) overview.wallpaper = p;
            }
        }
    }

    Connections {
        target: Hyprland
        function onRawEvent(event) {
            if (event.name === "custom" && event.data === "roninos:overview") {
                if (!overview.open && overview.overviewOff()) launcherProc.running = true;
                else overview.toggle();
            }
            else if (overview.open && (event.name === "openwindow" || event.name === "closewindow" || event.name === "movewindowv2"))
                refreshSoon.restart();
        }
    }

    // RoninHub's switch: the Overview is off while ~/.config/roninos/overview.off exists, and the
    // Windows key opens the app launcher instead. Read at every press.
    FileView {
        id: overviewOffFile
        path: Quickshell.env("HOME") + "/.config/roninos/overview.off"
        blockAllReads: true
        printErrors: false
    }
    function overviewOff() { overviewOffFile.reload(); return overviewOffFile.loaded; }
    Process {
        id: launcherProc
        command: ["dms", "ipc", "call", "spotlight", "toggle"]
    }

    IpcHandler {
        target: "overview"
        function toggle(): void { overview.toggle(); }
        function open(): void { overview.show(); }
        function close(): void { overview.hide(); }
        function search(text: string): void { overview.show(); overview.query = text; }
        function state(): string {
            return JSON.stringify({open: overview.open, shown: overview.shown, query: overview.query, wallpaper: overview.wallpaper});
        }
    }

    Variants {
        model: Quickshell.screens
        OverviewScreen {
            required property var modelData
            screen: modelData
            ov: overview
        }
    }
}
