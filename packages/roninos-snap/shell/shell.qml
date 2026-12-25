// RoninOS Snap Assistant, like Windows 11's.
//  * Drag a window to the left or right edge: it snaps to that half. To a corner: to that quarter.
//    To the top edge: it fills the screen, or, over the layouts that open there, to a layout's cell.
//  * After a snap, the rest of the layout shows the other windows: click one to fill that part.
//  * Hover a window's maximize button (or press Super+Z) for the layouts of that window.
// The roninos-snap Hyprland plugin reports drags (and maximize-button hovers) on Hyprland's event
// socket as "roninossnap" events; everything else is done here.
import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland

ShellRoot {
    id: root

    // Layouts, in screen fractions [x, y, w, h], as Windows 11 offers them on a wide screen.
    readonly property var layouts: [
        [[0, 0, 0.5, 1], [0.5, 0, 0.5, 1]],
        [[0, 0, 2 / 3, 1], [2 / 3, 0, 1 / 3, 1]],
        [[0, 0, 1 / 3, 1], [1 / 3, 0, 1 / 3, 1], [2 / 3, 0, 1 / 3, 1]],
        [[0, 0, 0.5, 1], [0.5, 0, 0.5, 0.5], [0.5, 0.5, 0.5, 0.5]],
        [[0, 0, 0.5, 0.5], [0.5, 0, 0.5, 0.5], [0, 0.5, 0.5, 0.5], [0.5, 0.5, 0.5, 0.5]],
        [[0, 0, 0.25, 1], [0.25, 0, 0.5, 1], [0.75, 0, 0.25, 1]]
    ]
    readonly property int gap: 8        // between snapped windows and around them
    readonly property int edge: 3       // how close to the screen edge the pointer must get
    readonly property int cornerSize: 120

    // the drag in progress
    property string dragAddress: ""
    property var dragExtents: [0, 0, 0, 0]  // title bar etc. around the window: top, right, bottom, left
    property var zone: null                  // {monitor, layout, cell} or {monitor, maximize: true}
    property var flyoutMonitor: null         // monitor name whose top layouts flyout is open

    // the window picker after a snap: {monitor, layout, cells: [cell indexes still empty], used: [addresses]}
    property var picker: null
    // layouts opened from a maximize button or Super+Z: {monitor, address, x, y}
    property var menu: null

    // a monitor's place and size in layout coordinates. From its screen, which follows a new scale or position at
    // once: what Hyprland said of it when the session started stays as it was (VM, 25 Dec)
    function box(m) {
        const s = Quickshell.screens.find(s => s.name === m.name), o = m.lastIpcObject;
        return s ? {x: s.x, y: s.y, w: s.width, h: s.height} : {x: o.x, y: o.y, w: o.width / o.scale, h: o.height / o.scale};
    }

    function monitorAt(x, y) {
        for (const m of Hyprland.monitors.values) {
            const b = box(m);
            if (x >= b.x && x < b.x + b.w && y >= b.y && y < b.y + b.h)
                return m;
        }
        return Hyprland.focusedMonitor;
    }

    // the part of a monitor windows may use, in layout coordinates
    function workArea(m) {
        const b = box(m), r = m.lastIpcObject.reserved || [0, 0, 0, 0]; // left, top, right, bottom
        return {x: b.x + r[0], y: b.y + r[1], w: b.w - r[0] - r[2], h: b.h - r[1] - r[3]};
    }

    // a layout cell's frame (window plus title bar), in layout coordinates
    function cellRect(m, layout, cell) {
        const a = workArea(m), f = layouts[layout][cell];
        const x0 = Math.round(a.x + f[0] * a.w), y0 = Math.round(a.y + f[1] * a.h);
        const x1 = Math.round(a.x + (f[0] + f[2]) * a.w), y1 = Math.round(a.y + (f[1] + f[3]) * a.h);
        const half = gap / 2;
        return {
            x: x0 + (f[0] > 0 ? half : 0), y: y0 + (f[1] > 0 ? half : 0),
            w: x1 - x0 - (f[0] > 0 ? half : 0) - (f[0] + f[2] < 1 ? half : 0),
            h: y1 - y0 - (f[1] > 0 ? half : 0) - (f[1] + f[3] < 1 ? half : 0)
        };
    }

    function zoneRect(z) {
        if (!z) return null;
        if (z.maximize) { const a = workArea(z.monitor); return {x: a.x, y: a.y, w: a.w, h: a.h}; }
        return cellRect(z.monitor, z.layout, z.cell);
    }

    // the workspace a monitor shows, as Hyprland's dispatchers name it
    function workspaceFor(m) {
        const ws = m.activeWorkspace;
        return !ws ? "" : ws.id > 0 ? `${ws.id}` : `name:${ws.name}`;
    }

    // move and resize a window so its frame fills r
    function place(address, r, ext) {
        const e = ext || [0, 0, 0, 0];
        const x = r.x + e[3], y = r.y + e[0];
        const w = Math.max(r.w - e[1] - e[3], 100), h = Math.max(r.h - e[0] - e[2], 80);
        const sel = `window = "address:${address}"`;
        const m = monitorAt(r.x + r.w / 2, r.y + r.h / 2), a = workArea(m), ws = workspaceFor(m);
        const win = `(hl.get_window("address:${address}") or {})`, nothing = "hl.dsp.no_op()";
        // Hyprland neither moves nor resizes a maximized window: it is restored first
        Hyprland.dispatch(`${win}.fullscreen == 1 and hl.dsp.window.fullscreen({ mode = "maximized", action = "unset", ${sel} }) or ${nothing}`);
        // dropped at the edge between two screens, its middle may be on the other one and Hyprland gives it that
        // screen's workspace: moving it back by coordinates alone would leave it there (VM, 25 Dec). One on this
        // screen stays in its workspace, the special one too. Hyprland is asked: what is known here may be late
        if (ws) Hyprland.dispatch(`((${win}.workspace or {}).monitor or {}).id ~= ${m.id} and hl.dsp.window.move({ workspace = "${ws}", follow = false, ${sel} }) or ${nothing}`);
        Hyprland.dispatch(`hl.dsp.window.resize({ x = ${w}, y = ${h}, ${sel} })`);
        Hyprland.dispatch(`hl.dsp.window.move({ x = ${x}, y = ${y}, ${sel} })`);
        Hyprland.dispatch(`hl.dsp.window.alter_zorder({ mode = "top", ${sel} })`);
        lastPlaced = address;
        // an app with a minimum size bigger than the cell grows around its centre: once it has
        // answered, put its top-left corner back on the cell's (as Windows does)
        pendingFix[address] = {x: x, y: y, right: a.x + a.w - e[1], bottom: a.y + a.h - e[2], left: a.x + e[3], top: a.y + e[0]};
        fixTimer.restart();
    }

    property var pendingFix: ({})
    Timer {
        id: fixTimer
        interval: 250
        onTriggered: { Hyprland.refreshToplevels(); fixRead.restart(); }
    }
    Timer {
        id: fixRead
        interval: 150
        onTriggered: {
            for (const address in root.pendingFix) {
                const want = root.pendingFix[address];
                const t = Hyprland.toplevels.values.find(t => "0x" + t.address === address);
                const o = t && t.lastIpcObject, at = o ? o.at : null, size = o ? o.size : null;
                if (!at || !size) continue;
                // the cell's corner, but kept on the screen when the window is bigger than the cell
                const x = Math.max(want.left, Math.min(want.x, want.right - size[0]));
                const y = Math.max(want.top, Math.min(want.y, want.bottom - size[1]));
                if (Math.abs(at[0] - x) > 1 || Math.abs(at[1] - y) > 1)
                    Hyprland.dispatch(`hl.dsp.window.move({ x = ${x}, y = ${y}, window = "address:${address}" })`);
            }
            root.pendingFix = {};
        }
    }

    // windows on the monitor's active workspace, newest focus first, except the given ones
    function otherWindows(m, except) {
        const ws = m.activeWorkspace;
        return Hyprland.toplevels.values.filter(t => t.workspace === ws && t.address && !except.includes("0x" + t.address)
            && !(t.lastIpcObject && t.lastIpcObject.hidden));
    }

    // which zone is the pointer in while dragging
    function zoneAt(x, y) {
        const m = monitorAt(x, y), b = box(m), w = b.w, h = b.h;
        const lx = x - b.x, ly = y - b.y;

        // over the open layouts flyout: the cell under the pointer
        if (flyoutMonitor === m.name) {
            const hit = flyoutHit(m, lx, ly);
            if (hit) return {monitor: m, layout: hit.layout, cell: hit.cell};
            if (ly > flyoutBottom + 60) flyoutMonitor = null;
        }

        const left = lx <= edge, right = lx >= w - 1 - edge, top = ly <= edge, bottom = ly >= h - 1 - edge;
        const nearTop = ly < cornerSize, nearBottom = ly > h - cornerSize;
        const nearLeft = lx < cornerSize, nearRight = lx > w - cornerSize;
        if ((left && nearTop) || (top && nearLeft)) return {monitor: m, layout: 4, cell: 0};
        if ((right && nearTop) || (top && nearRight)) return {monitor: m, layout: 4, cell: 1};
        if ((left && nearBottom) || (bottom && nearLeft)) return {monitor: m, layout: 4, cell: 2};
        if ((right && nearBottom) || (bottom && nearRight)) return {monitor: m, layout: 4, cell: 3};
        if (left) return {monitor: m, layout: 0, cell: 0};
        if (right) return {monitor: m, layout: 0, cell: 1};
        if (top) { flyoutMonitor = m.name; return {monitor: m, maximize: true}; }
        return null;
    }

    // geometry of the layouts flyout, in monitor coordinates (shared with Flyout.qml)
    readonly property int thumbW: 96
    readonly property int thumbH: 60
    readonly property int thumbGap: 12
    readonly property int flyoutPad: 12
    readonly property int flyoutTop: 48
    readonly property int flyoutWidth: layouts.length * thumbW + (layouts.length - 1) * thumbGap + 2 * flyoutPad
    readonly property int flyoutBottom: flyoutTop + thumbH + 2 * flyoutPad
    function flyoutLeft(m) { return Math.round((box(m).w - flyoutWidth) / 2); }

    // the layout cell at monitor point (lx, ly) of a flyout whose top-left is (fx, fy)
    function thumbHit(fx, fy, lx, ly) {
        for (let i = 0; i < layouts.length; i++) {
            const tx = fx + flyoutPad + i * (thumbW + thumbGap), ty = fy + flyoutPad;
            if (lx < tx || lx >= tx + thumbW || ly < ty || ly >= ty + thumbH) continue;
            const u = (lx - tx) / thumbW, v = (ly - ty) / thumbH;
            for (let c = 0; c < layouts[i].length; c++) {
                const f = layouts[i][c];
                if (u >= f[0] && u < f[0] + f[2] && v >= f[1] && v < f[1] + f[3]) return {layout: i, cell: c};
            }
        }
        return null;
    }
    function flyoutHit(m, lx, ly) { return thumbHit(flyoutLeft(m), flyoutTop, lx, ly); }

    // snap a window into a layout cell, then offer the other windows for the rest of the layout
    function snap(address, ext, m, layout, cell) {
        place(address, cellRect(m, layout, cell), ext);
        const rest = [];
        for (let c = 0; c < layouts[layout].length; c++) if (c !== cell) rest.push(c);
        Hyprland.refreshToplevels();
        refreshExtents();
        picker = otherWindows(m, [address]).length > 0 ? {monitor: m, layout: layout, cells: rest, used: [address]} : null;
        focusLastPlaced();
    }

    // the picker: a window was chosen for the first empty cell
    function pick(toplevel) {
        const p = picker, address = "0x" + toplevel.address;
        place(address, cellRect(p.monitor, p.layout, p.cells[0]), extentsOf(toplevel));
        const cells = p.cells.slice(1), used = p.used.concat([address]);
        picker = cells.length > 0 && otherWindows(p.monitor, used).length > 0
            ? {monitor: p.monitor, layout: p.layout, cells: cells, used: used} : null;
    }

    // the decorations (title bar) around each window: top, right, bottom, left, from "hyprctl roninossnap"
    property var knownExtents: ({})
    function extentsOf(t) { return knownExtents["0x" + t.address] || [0, 0, 0, 0]; }
    function refreshExtents() { extentsProc.running = true; }
    Process {
        id: extentsProc
        command: ["hyprctl", "roninossnap"]
        stdout: StdioCollector {
            onStreamFinished: {
                const known = {};
                for (const line of text.split("\n")) {
                    const p = line.trim().split(" ");
                    if (p.length === 2) known[p[0]] = p[1].split(",").map(Number);
                }
                root.knownExtents = known;
            }
        }
    }

    // Hyprland is asked where the active window is: what is known here is from before it was maximized or moved,
    // and the layouts opened where the window had been (VM, 25 Dec)
    Process {
        id: activeProc
        command: ["hyprctl", "activewindow", "-j"]
        stdout: StdioCollector { onStreamFinished: root.menuFor(text) }
    }
    function menuFor(answer) {
        let o = {};
        try { o = JSON.parse(answer); } catch (e) { return; }
        const m = Hyprland.monitors.values.find(m => m.id === o.monitor);
        if (!o.address || !m) return;
        menu = {monitor: m, address: o.address, x: o.at[0] + o.size[0] / 2, y: o.at[1] + 40, hover: false};
    }

    // the picker closed: the last window placed gets the keyboard (the picker held it until now)
    property string lastPlaced: ""
    // after the overlay lets the keyboard go: Hyprland refuses focus while a layer holds it
    function focusLastPlaced() {
        if (picker === null && menu === null && lastPlaced) { focusTimer.tries = 0; focusTimer.restart(); }
    }
    Timer {
        id: focusTimer
        property int tries: 0
        interval: 120
        repeat: true
        onTriggered: {
            const t = Hyprland.activeToplevel;
            // asked for twice before looking: a window that changed screen lost the keyboard, and Quickshell
            // still has it as the active one
            if (root.picker !== null || root.menu !== null || !root.lastPlaced
                || (tries > 1 && t && "0x" + t.address === root.lastPlaced) || ++tries > 8) {
                stop();
                root.lastPlaced = "";
                return;
            }
            Hyprland.dispatch(`hl.dsp.focus({ window = "address:${root.lastPlaced}" })`);
        }
    }
    onPickerChanged: focusLastPlaced()

    // The layouts a resting pointer opened answer only inside their own box: the rest of the screen, the button
    // under the pointer first, works as if they were not there (VM, 25 Dec: the click on maximize only closed
    // them), and they leave the keyboard to the window. They close a moment after the pointer leaves the button
    // or the box, and with anything that changes the window or puts another one in front.
    function takesKeyboard(p, m) { return p !== null || (m !== null && !m.hover); }
    property bool pointerInMenu: false
    onMenuChanged: if (menu === null) pointerInMenu = false
    onPointerInMenuChanged: if (!pointerInMenu) hoverTimer.restart()
    Timer {
        id: hoverTimer
        interval: 300   // enough to go from the button to the box
        onTriggered: if (root.menu !== null && root.menu.hover && !root.pointerInMenu) root.menu = null
    }
    // the box goes under the button, or over it when it does not fit: never on it
    function menuTop(y, height, screenHeight) { return Math.max(8, y + 18 + height + 8 <= screenHeight ? y + 18 : y - 18 - height); }
    function endsHover(name, data) {
        if (menu === null || !menu.hover) return false;
        if (name === "activewindowv2") return data !== "" && data !== menu.active;   // also sent when its title changes
        return ["fullscreen", "closewindow", "movewindow", "workspace", "activespecial"].includes(name);
    }

    Connections {
        target: Hyprland
        function onRawEvent(event) {
            if (event.name === "roninossnap") root.handle(event.data);
            // as on Windows: another window opening ends the picker and the menu
            else if (event.name === "openwindow") { root.picker = null; root.menu = null; }
            else if (root.endsHover(event.name, event.data)) root.menu = null;
        }
    }

    // RoninHub's switch: Snap Assist is off while ~/.config/roninos/snap-assist.off exists. Read at
    // every drag, hover and Super+Z, so the switch works at once.
    FileView {
        id: snapOffFile
        path: Quickshell.env("HOME") + "/.config/roninos/snap-assist.off"
        blockAllReads: true
        printErrors: false
    }
    // dynamic tiling (RoninHub's Desktop switch) turns Snap Assist off while it is on; the person's
    // own Snap Assist choice (snap-assist.off) stays as it was for when tiling goes off again
    FileView {
        id: tilingFile
        path: Quickshell.env("HOME") + "/.config/roninos/tiling.on"
        blockAllReads: true
        printErrors: false
    }
    // reload() reads in the background and "loaded" would still be the previous answer (owner 19 Dec: no
    // Snap Assist for a while after turning dynamic tiling off): text() waits for the read (blockAllReads)
    function snapOff() { snapOffFile.reload(); tilingFile.reload(); snapOffFile.text(); tilingFile.text(); return snapOffFile.loaded || tilingFile.loaded; }

    function handle(data) {
            const a = data.split(",");
            if (a[0] === "start" && root.snapOff()) return;
            if (a[0] === "start") {
                root.picker = null;
                root.menu = null;
                Hyprland.refreshMonitors();   // the space the panel keeps: another look may have changed it
                root.dragAddress = a[1];
                root.dragExtents = [+a[2], +a[3], +a[4], +a[5]];
                root.zone = null;
            } else if (a[0] === "move") {
                if (root.dragAddress) root.zone = root.zoneAt(+a[1], +a[2]);
            } else if (a[0] === "end") {
                // where it was dropped: the last move may not have been told (VM, 25 Dec: dropped in the corner, not snapped)
                const z = root.dragAddress ? root.zoneAt(+a[2], +a[3]) : null;
                root.zone = null;
                root.flyoutMonitor = null;
                if (z && z.maximize) { root.place(a[1], root.zoneRect(z), root.dragExtents); root.focusLastPlaced(); }
                else if (z) root.snap(a[1], root.dragExtents, z.monitor, z.layout, z.cell);
                root.dragAddress = "";
            } else if (a[0] === "hovermax") {
                if (root.snapOff()) return;
                // the pointer rests on a window's maximize button: a[1] address, a[2..3] button centre
                const m = root.monitorAt(+a[2], +a[3]);
                Hyprland.refreshMonitors();
                root.refreshExtents();
                root.menu = {monitor: m, address: a[1], x: +a[2], y: +a[3], ext: [+a[4], 0, 0, 0], hover: true,
                             active: Hyprland.activeToplevel ? Hyprland.activeToplevel.address : ""};
                hoverTimer.stop();
            } else if (a[0] === "hoverend") {
                hoverTimer.restart();
            }
    }

    // Super+Z: the layouts for the active window, under the top of the window
    IpcHandler {
        target: "snap"
        function layouts(): void {
            if (root.snapOff()) return;
            Hyprland.refreshToplevels();
            Hyprland.refreshMonitors();
            root.refreshExtents();
            activeProc.running = true;
        }
        function close(): void { root.picker = null; root.menu = null; }
        // the plugin's events by hand, for tests: qs -p /usr/share/roninos/snap ipc call snap feed "move,10,300"
        function feed(data: string): void { root.handle(data); }
        function state(): string {
            return JSON.stringify({active: Hyprland.activeToplevel ? Hyprland.activeToplevel.address : null, drag: root.dragAddress, zone: root.zone ? root.zoneRect(root.zone) : null,
                flyout: root.flyoutMonitor, menu: root.menu !== null,
                picker: root.picker ? {layout: root.picker.layout, cells: root.picker.cells} : null});
        }
    }


    Variants {
        model: Quickshell.screens
        SnapScreen {
            required property var modelData
            screen: modelData
            snap: root
        }
    }
}
