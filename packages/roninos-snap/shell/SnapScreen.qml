// One screen of the Snap Assistant: the snap preview, the layouts flyout, the layouts menu of a
// maximize button and the window picker. Covers the whole screen above everything; takes the
// pointer only while the menu or the picker is open.
import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Wayland
import Quickshell.Widgets

PanelWindow {
    id: win
    required property var snap

    readonly property var monitor: Hyprland.monitorFor(screen)
    function mine(m) { return m && monitor && m.name === monitor.name; }
    readonly property var mon: ({x: screen ? screen.x : 0, y: screen ? screen.y : 0})
    readonly property bool showPicker: snap.picker !== null && mine(snap.picker.monitor)
    readonly property bool showMenu: snap.menu !== null && mine(snap.menu.monitor)
    readonly property bool interactive: showPicker || showMenu
    readonly property bool hoverMenu: !showPicker && showMenu && snap.menu.hover

    readonly property color panel: "#1c1c1f"
    readonly property color line: "#3a3a40"
    readonly property color accent: "#e0394a"
    readonly property color text: "#e8e8ea"

    anchors { left: true; right: true; top: true; bottom: true }
    exclusionMode: ExclusionMode.Ignore
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.namespace: "roninos-snap"
    WlrLayershell.keyboardFocus: interactive && snap.takesKeyboard(snap.picker, snap.menu) ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None
    color: "transparent"
    visible: true
    // the layouts of a resting pointer take only what falls on them
    mask: Region { item: !win.interactive ? nothing : win.hoverMenu ? menuBox : catcher }

    Item { id: nothing; width: 0; height: 0 }

    // takes clicks outside the menu or the picker's windows: they close them
    MouseArea {
        id: catcher
        anchors.fill: parent
        hoverEnabled: true
        enabled: win.interactive
        onClicked: { snap.picker = null; snap.menu = null; }
    }

    Item {
        anchors.fill: parent
        focus: win.interactive
        Keys.onEscapePressed: { snap.picker = null; snap.menu = null; }
    }

    // where the dragged window will go
    Rectangle {
        id: preview
        readonly property var r: snap.zone && win.mine(snap.zone.monitor) ? snap.zoneRect(snap.zone) : null
        visible: r !== null
        x: r ? r.x - win.mon.x : 0
        y: r ? r.y - win.mon.y : 0
        width: r ? r.w : 0
        height: r ? r.h : 0
        radius: 12
        color: Qt.rgba(0.88, 0.22, 0.29, 0.16)
        border.color: Qt.rgba(0.88, 0.22, 0.29, 0.7)
        border.width: 2
        Behavior on x { NumberAnimation { duration: 140; easing.type: Easing.OutCubic } }
        Behavior on y { NumberAnimation { duration: 140; easing.type: Easing.OutCubic } }
        Behavior on width { NumberAnimation { duration: 140; easing.type: Easing.OutCubic } }
        Behavior on height { NumberAnimation { duration: 140; easing.type: Easing.OutCubic } }
    }

    // the layouts, as small screens whose cells light up under the pointer
    component Layouts: Rectangle {
        id: lay
        property var hot: null   // {layout, cell} under the pointer
        property bool clickable: false
        signal chosen(int layout, int cell)
        width: snap.flyoutWidth
        height: snap.thumbH + 2 * snap.flyoutPad
        radius: 14
        color: win.panel
        border.color: win.line
        border.width: 1
        Row {
            x: snap.flyoutPad; y: snap.flyoutPad
            spacing: snap.thumbGap
            Repeater {
                model: snap.layouts.length
                Item {
                    id: thumb
                    required property int index
                    width: snap.thumbW; height: snap.thumbH
                    Repeater {
                        model: snap.layouts[thumb.index].length
                        Rectangle {
                            required property int index
                            readonly property var f: snap.layouts[thumb.index][index]
                            readonly property bool lit: lay.hot !== null && lay.hot.layout === thumb.index && lay.hot.cell === index
                            x: Math.round(f[0] * thumb.width) + 2
                            y: Math.round(f[1] * thumb.height) + 2
                            width: Math.round(f[2] * thumb.width) - 4
                            height: Math.round(f[3] * thumb.height) - 4
                            radius: 5
                            color: lit ? win.accent : "#2c2c31"
                            border.color: lit ? win.accent : "#4a4a52"
                            border.width: 1
                            Behavior on color { ColorAnimation { duration: 90 } }
                            MouseArea {
                                anchors.fill: parent
                                enabled: lay.clickable
                                hoverEnabled: true
                                onEntered: lay.hot = {layout: thumb.index, cell: parent.index}
                                onExited: if (lay.hot && lay.hot.layout === thumb.index && lay.hot.cell === parent.index) lay.hot = null
                                onClicked: lay.chosen(thumb.index, parent.index)
                            }
                        }
                    }
                }
            }
        }
    }

    // opens at the top while a window is dragged there; the pointer is tracked by the plugin
    Layouts {
        visible: monitor !== null && snap.flyoutMonitor === monitor.name && snap.dragAddress !== ""
        x: monitor ? snap.flyoutLeft(monitor) : 0
        y: snap.flyoutTop
        hot: snap.zone && !snap.zone.maximize && snap.zone.layout !== undefined && win.mine(snap.zone.monitor)
             ? {layout: snap.zone.layout, cell: snap.zone.cell} : null
    }

    // opened from a maximize button or Super+Z
    Layouts {
        id: menuBox
        visible: win.showMenu
        clickable: true
        HoverHandler { onHoveredChanged: snap.pointerInMenu = hovered }
        x: win.showMenu ? Math.max(8, Math.min(win.width - width - 8, snap.menu.x - win.mon.x - width / 2)) : 0
        y: win.showMenu ? snap.menuTop(snap.menu.y - win.mon.y, height, win.height) : 0
        onChosen: (layout, cell) => {
            const m = snap.menu;
            snap.menu = null;
            // Super+Z: the title bar's size had not arrived yet when the layouts opened
            snap.snap(m.address, m.ext || snap.extentsOf({address: m.address.slice(2)}), m.monitor, layout, cell);
        }
    }

    // after a snap: the empty part of the layout, with the other windows to fill it
    Repeater {
        model: win.showPicker ? snap.picker.cells : []
        Rectangle {
            id: slot
            required property int index
            required property int modelData
            readonly property var r: snap.cellRect(snap.picker.monitor, snap.picker.layout, modelData)
            readonly property bool current: index === 0
            x: r.x - win.mon.x; y: r.y - win.mon.y; width: r.w; height: r.h
            radius: 12
            color: Qt.rgba(0.07, 0.07, 0.08, current ? 0.82 : 0.5)
            border.color: current ? win.accent : win.line
            border.width: current ? 2 : 1

            clip: true
            readonly property var windows: current ? snap.otherWindows(snap.picker.monitor, snap.picker.used) : []
            // the biggest cards (up to 300 px wide, 10:7) that all fit in the cell
            readonly property int cardW: {
                const n = windows.length, W = width - 36, H = height - 36, sp = 14;
                let best = 60;
                for (let c = 1; c <= Math.max(n, 1); c++) {
                    const r = Math.ceil(n / c);
                    const w = Math.min((W - (c - 1) * sp) / c, (H - (r - 1) * sp) / r / 0.7, 300);
                    best = Math.max(best, Math.floor(w));
                }
                return best;
            }

            Flow {
                visible: slot.current
                anchors.fill: parent
                anchors.margins: 18
                spacing: 14
                Repeater {
                    model: slot.windows
                    Rectangle {
                        id: card
                        required property var modelData
                        width: slot.cardW; height: Math.round(slot.cardW * 0.7)
                        radius: 10
                        color: hover.hovered ? "#2a2a30" : win.panel
                        border.color: hover.hovered ? win.accent : win.line
                        border.width: hover.hovered ? 2 : 1
                        scale: tap.pressed ? 0.96 : 1
                        Behavior on scale { NumberAnimation { duration: 120; easing.type: Easing.OutBack } }
                        Row {
                            id: head
                            x: 10; y: 8; spacing: 8
                            IconImage {
                                implicitSize: 20
                                source: {
                                    // the app list loads after start: depend on it so the icon follows
                                    const apps = DesktopEntries.applications.values.length;
                                    const w = card.modelData.wayland;
                                    const c = (w && w.appId) || (card.modelData.lastIpcObject ? card.modelData.lastIpcObject.class : "");
                                    const e = apps && c ? (DesktopEntries.byId(c) || DesktopEntries.heuristicLookup(c)) : null;
                                    return Quickshell.iconPath(e ? e.icon : "", "application-x-executable");
                                }
                            }
                            Text {
                                width: card.width - 48
                                text: card.modelData.title || ""
                                color: win.text
                                font.pixelSize: 13
                                elide: Text.ElideRight
                                anchors.verticalCenter: parent.verticalCenter
                            }
                        }
                        ScreencopyView {
                            x: 8; y: head.y + 28
                            width: card.width - 16; height: card.height - y - 8
                            captureSource: card.modelData.wayland
                            live: true
                        }
                        HoverHandler { id: hover }
                        TapHandler { id: tap; onTapped: snap.pick(card.modelData) }
                    }
                }
            }
        }
    }
}
