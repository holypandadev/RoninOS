// One screen of the Overview: the wallpaper, the search box, the desktops strip and this screen's
// windows (or the search results). Leaves the top bar uncovered; DMS draws its dock above it.
import QtQuick
import QtQuick.Effects
import Quickshell
import Quickshell.Hyprland
import Quickshell.Wayland
import Quickshell.Widgets

PanelWindow {
    id: win
    required property var ov

    readonly property var monitor: Hyprland.monitorFor(screen)
    readonly property var mon: monitor && monitor.lastIpcObject ? monitor.lastIpcObject : ({x: 0, y: 0, reserved: [0, 0, 0, 0]})
    readonly property int barH: mon.reserved ? mon.reserved[1] : 0
    readonly property bool focusedScreen: monitor && Hyprland.focusedMonitor && monitor.name === Hyprland.focusedMonitor.name
    readonly property int wsId: monitor && monitor.activeWorkspace ? monitor.activeWorkspace.id : 1
    readonly property bool searching: ov.query.trim() !== ""

    readonly property color panel: "#111113"
    readonly property color card: "#1d1d20"
    readonly property color line: "#3a3a40"
    readonly property color accent: "#e0394a"
    readonly property color text: "#ececee"
    readonly property color dim: "#a9a9b0"

    anchors { left: true; right: true; top: true; bottom: true }
    margins.top: barH
    exclusionMode: ExclusionMode.Ignore
    // the top layer: above the windows, below DMS's frame and dock, which rise to the overlay layer
    WlrLayershell.layer: WlrLayer.Top
    WlrLayershell.namespace: "roninos-overview"
    WlrLayershell.keyboardFocus: ov.open && focusedScreen ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None
    color: "transparent"
    visible: ov.open

    // where things go
    readonly property int pad: 64
    readonly property int searchY: 18
    readonly property int stripY: 74
    readonly property int thumbH: 72
    readonly property real thumbW: thumbH * (mon.width && mon.height ? mon.width / mon.height : 16 / 9)
    readonly property int areaTop: stripY + thumbH + 30
    readonly property int dockSpace: 120
    readonly property int areaH: height - areaTop - dockSpace
    readonly property int areaW: width - 2 * pad

    // this screen's desktops, and one empty desktop after them
    readonly property var desktops: {
        const all = Hyprland.workspaces.values;
        const mine = all.filter(w => w.id > 0 && w.monitor && monitor && w.monitor.name === monitor.name).map(w => w.id);
        mine.sort((a, b) => a - b);
        const next = Math.max(0, ...all.filter(w => w.id > 0).map(w => w.id)) + 1;
        return mine.concat([next]);
    }

    // the windows of a desktop, left to right
    function windowsOf(id) {
        const list = Hyprland.toplevels.values.filter(t => t.workspace && t.workspace.id === id && t.lastIpcObject && t.lastIpcObject.size && t.wayland);
        list.sort((a, b) => a.lastIpcObject.at[0] - b.lastIpcObject.at[0] || a.lastIpcObject.at[1] - b.lastIpcObject.at[1]);
        return list;
    }
    readonly property var windows: ov.open ? windowsOf(wsId) : []
    readonly property var places: ov.layout(windows.map(t => t.lastIpcObject.size), areaW, areaH)

    function iconOf(t) {
        const apps = DesktopEntries.applications.values.length;
        const c = t && t.lastIpcObject ? t.lastIpcObject.class : "";
        const e = apps && c ? (DesktopEntries.byId(c) || DesktopEntries.heuristicLookup(c)) : null;
        return Quickshell.iconPath(e ? e.icon : "", "application-x-executable");
    }

    // the desktop thumbnail under a point of this window, or -1
    function desktopAt(px, py) {
        for (let i = 0; i < stripRow.children.length; i++) {
            const c = stripRow.children[i];
            if (c.desk === undefined) continue;
            const p = c.mapFromItem(root, px, py);
            if (p.x >= 0 && p.y >= 0 && p.x < c.width && p.y < c.height) return c.desk;
        }
        return -1;
    }

    Item {
        id: root
        anchors.fill: parent
        focus: true

        // the wallpaper, blurred and darkened a little, fades in over the real desktop
        Item {
            anchors.fill: parent
            opacity: ov.shown ? 1 : 0
            Behavior on opacity { NumberAnimation { duration: ov.duration; easing.type: Easing.OutCubic } }
            Image {
                id: wallImage
                // the screen's wallpaper, placed as on the desktop (the bar's strip is above us)
                x: 0; y: -win.barH; width: win.width; height: win.height + win.barH
                source: ov.open ? "file://" + ov.wallpaper : ""
                fillMode: Image.PreserveAspectCrop
                asynchronous: true
                sourceSize.width: win.width
                visible: false
            }
            MultiEffect {
                source: wallImage
                anchors.fill: wallImage
                autoPaddingEnabled: false
                blurEnabled: true
                blurMax: 64
                blur: 1.0
            }
            Rectangle { anchors.fill: parent; color: "#000000"; opacity: 0.35 }
        }

        // a click on the wallpaper goes back
        MouseArea {
            anchors.fill: parent
            cursorShape: Qt.ArrowCursor
            onClicked: ov.hide()
        }

        // the search box
        Rectangle {
            id: searchBox
            width: 440; height: 42; radius: 21
            x: (parent.width - width) / 2; y: win.searchY
            color: win.panel
            border.width: 1
            border.color: input.activeFocus && win.searching ? win.accent : win.line
            opacity: ov.shown ? 1 : 0
            Behavior on opacity { NumberAnimation { duration: ov.duration } }
            visible: win.focusedScreen
            Text {
                x: 18; anchors.verticalCenter: parent.verticalCenter
                text: "⌕"
                color: win.dim; font.pixelSize: 20
            }
            TextInput {
                id: input
                x: 46; width: parent.width - 64; anchors.verticalCenter: parent.verticalCenter
                color: win.text; font.pixelSize: 15
                selectionColor: win.accent
                clip: true
                focus: ov.open && win.focusedScreen
                text: ov.query
                onTextEdited: ov.query = text
                Keys.onEscapePressed: { if (win.searching) ov.query = ""; else ov.hide(); }
                Keys.onReturnPressed: ov.launch(resultsView.count > 0 ? resultsView.model[resultsView.currentIndex] : null)
                Keys.onEnterPressed: ov.launch(resultsView.count > 0 ? resultsView.model[resultsView.currentIndex] : null)
                Keys.onDownPressed: resultsView.moveCurrentIndexDown()
                Keys.onUpPressed: resultsView.moveCurrentIndexUp()
                Keys.onRightPressed: event => { if (win.searching && cursorPosition === text.length) resultsView.moveCurrentIndexRight(); else event.accepted = false; }
                Keys.onLeftPressed: event => { if (win.searching && cursorPosition === text.length && resultsView.currentIndex > 0) resultsView.moveCurrentIndexLeft(); else event.accepted = false; }
                Keys.onTabPressed: resultsView.moveCurrentIndexRight()
                Text {
                    visible: !input.text
                    text: "Type to search"
                    color: win.dim; font.pixelSize: 15
                }
            }
        }

        // the desktops
        Row {
            id: stripRow
            spacing: 12
            x: (parent.width - width) / 2; y: win.stripY
            opacity: ov.shown && !win.searching ? 1 : 0
            visible: opacity > 0
            Behavior on opacity { NumberAnimation { duration: ov.duration } }
            Repeater {
                model: win.desktops
                Rectangle {
                    id: thumb
                    required property int modelData
                    readonly property int desk: modelData
                    readonly property bool current: desk === win.wsId
                    readonly property real sc: height / (win.mon.height || 1)
                    width: win.thumbW; height: win.thumbH; radius: 10
                    color: win.panel
                    clip: true
                    border.width: current ? 2 : (deskHover.hovered ? 1 : 0)
                    border.color: current ? win.accent : win.dim
                    Image {
                        anchors.fill: parent; anchors.margins: 2
                        source: ov.open ? "file://" + ov.wallpaper : ""
                        fillMode: Image.PreserveAspectCrop
                        asynchronous: true
                        sourceSize.width: 320
                        opacity: 0.8
                    }
                    Repeater {
                        model: ov.open ? win.windowsOf(thumb.desk) : []
                        ScreencopyView {
                            required property var modelData
                            readonly property var o: modelData.lastIpcObject
                            x: (o.at[0] - win.mon.x) * thumb.sc; y: (o.at[1] - win.mon.y) * thumb.sc
                            width: o.size[0] * thumb.sc; height: o.size[1] * thumb.sc
                            captureSource: modelData.wayland
                            live: false
                        }
                    }
                    Text {
                        visible: win.windowsOf(thumb.desk).length === 0 && thumb.desk === win.desktops[win.desktops.length - 1]
                        anchors.centerIn: parent
                        text: "+"; color: win.text; font.pixelSize: 26
                    }
                    HoverHandler { id: deskHover }
                    TapHandler { onTapped: ov.switchTo(thumb.desk) }
                }
            }
        }

        // the windows
        Item {
            id: area
            x: win.pad; y: win.areaTop; width: win.areaW; height: win.areaH
            opacity: win.searching ? 0 : 1
            visible: opacity > 0
            Behavior on opacity { NumberAnimation { duration: 160 } }
            Repeater {
                model: win.windows
                Item {
                    id: card
                    required property var modelData
                    required property int index
                    readonly property var o: modelData.lastIpcObject
                    readonly property var place: win.places[index] || ({x: 0, y: 0, w: 1, h: 1})
                    // where the window really is, in this item's coordinates
                    readonly property real realX: o.at[0] - win.mon.x - area.x
                    readonly property real realY: o.at[1] - win.mon.y - win.barH - area.y
                    property bool dragging: false
                    function rebind() {
                        x = Qt.binding(() => ov.shown ? card.place.x : card.realX);
                        y = Qt.binding(() => ov.shown ? card.place.y : card.realY);
                    }
                    x: ov.shown ? place.x : realX
                    y: ov.shown ? place.y : realY
                    width: ov.shown ? place.w : o.size[0]
                    height: ov.shown ? place.h : o.size[1]
                    z: dragging ? 10 : (hover.hovered ? 2 : 1)
                    Behavior on x { enabled: !card.dragging; NumberAnimation { duration: ov.duration; easing.type: Easing.OutCubic } }
                    Behavior on y { enabled: !card.dragging; NumberAnimation { duration: ov.duration; easing.type: Easing.OutCubic } }
                    Behavior on width { NumberAnimation { duration: ov.duration; easing.type: Easing.OutCubic } }
                    Behavior on height { NumberAnimation { duration: ov.duration; easing.type: Easing.OutCubic } }

                    ClippingRectangle {
                        anchors.fill: parent
                        radius: 12
                        color: win.card
                        ScreencopyView {
                            anchors.fill: parent
                            captureSource: card.modelData.wayland
                            live: true
                        }
                    }
                    // the hover outline, outside the window
                    Rectangle {
                        anchors.fill: parent; anchors.margins: -4
                        radius: 15; color: "transparent"
                        border.width: 3; border.color: win.accent
                        opacity: hover.hovered && ov.shown ? 1 : 0
                        Behavior on opacity { NumberAnimation { duration: 120 } }
                    }
                    // the app's icon on the bottom edge, its title under it on hover
                    IconImage {
                        width: 44; height: 44
                        anchors.horizontalCenter: parent.horizontalCenter
                        y: parent.height - 30
                        source: win.iconOf(card.modelData)
                        opacity: ov.shown ? 1 : 0
                        Behavior on opacity { NumberAnimation { duration: ov.duration } }
                    }
                    Rectangle {
                        visible: hover.hovered && ov.shown
                        anchors.horizontalCenter: parent.horizontalCenter
                        y: parent.height + 20
                        width: Math.min(title.implicitWidth + 24, Math.max(parent.width, 160)); height: 28; radius: 14
                        color: win.panel
                        Text {
                            id: title
                            anchors.centerIn: parent
                            width: Math.min(implicitWidth, parent.width - 24)
                            text: card.modelData.title
                            elide: Text.ElideRight
                            color: win.text; font.pixelSize: 13
                        }
                    }
                    // close, on hover
                    Rectangle {
                        visible: hover.hovered && ov.shown && !card.dragging
                        width: 30; height: 30; radius: 15
                        x: parent.width - width / 2 - 4; y: -width / 2 + 4
                        color: closeHover.hovered ? win.accent : win.panel
                        border.width: 1; border.color: win.line
                        Text { anchors.centerIn: parent; text: "✕"; color: win.text; font.pixelSize: 14 }
                        HoverHandler { id: closeHover }
                        TapHandler { onTapped: ov.closeWindow(card.modelData) }
                    }
                    HoverHandler { id: hover }
                    // click: go to the window; drag onto a desktop in the strip: move it there
                    MouseArea {
                        anchors.fill: parent
                        z: -1
                        drag.target: card
                        drag.threshold: 8
                        cursorShape: card.dragging ? Qt.ClosedHandCursor : Qt.PointingHandCursor
                        drag.onActiveChanged: if (drag.active) card.dragging = true
                        onReleased: mouse => {
                            if (!card.dragging) return;
                            const p = card.mapToItem(root, mouse.x, mouse.y);
                            const d = win.desktopAt(p.x, p.y);
                            card.dragging = false;
                            card.rebind();
                            if (d >= 0 && d !== win.wsId) ov.moveTo(card.modelData, d);
                        }
                        onClicked: if (!card.dragging) ov.activate(card.modelData)
                    }
                }
            }
        }

        // the search results
        GridView {
            id: resultsView
            readonly property int cols: Math.max(1, Math.min(6, Math.floor((win.width - 2 * win.pad) / cellWidth)))
            // centred: as wide as the results in the first row
            width: Math.max(1, Math.min(cols, count)) * cellWidth
            height: win.height - y - win.dockSpace
            x: (parent.width - width) / 2; y: win.stripY + 10
            cellWidth: 140; cellHeight: 130
            clip: true
            interactive: true
            keyNavigationEnabled: false
            model: win.focusedScreen ? ov.results(ov.query) : []
            onModelChanged: currentIndex = 0
            opacity: win.searching ? 1 : 0
            visible: opacity > 0
            Behavior on opacity { NumberAnimation { duration: 160 } }
            delegate: Item {
                id: app
                required property var modelData
                required property int index
                width: resultsView.cellWidth; height: resultsView.cellHeight
                Rectangle {
                    anchors.fill: parent; anchors.margins: 6
                    radius: 14
                    color: app.index === resultsView.currentIndex || appHover.hovered ? win.card : "transparent"
                    border.width: app.index === resultsView.currentIndex ? 1 : 0
                    border.color: win.accent
                }
                IconImage {
                    width: 56; height: 56
                    anchors.horizontalCenter: parent.horizontalCenter; y: 20
                    source: Quickshell.iconPath(app.modelData.icon, "application-x-executable")
                }
                Text {
                    x: 12; width: parent.width - 24; y: 86
                    horizontalAlignment: Text.AlignHCenter
                    text: app.modelData.name
                    elide: Text.ElideRight; maximumLineCount: 2; wrapMode: Text.WordWrap
                    color: win.text; font.pixelSize: 13
                }
                HoverHandler { id: appHover }
                TapHandler { onTapped: ov.launch(app.modelData) }
            }
        }
    }
}
