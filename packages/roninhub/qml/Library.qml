import QtQuick
import QtQuick.Controls.Basic
import RoninHub
import RoninHub.Core

// Everything installed, with Open and Remove.
Item {
    id: root
    objectName: "libraryPage"
    signal openApp(string appId)
    property string filter: "all"

    Column {
        id: top
        width: parent.width - 14
        spacing: 18
        Header { width: parent.width; title: "Library"; subtitle: "Everything you installed" }
        Row {
            width: parent.width
            spacing: 14
            Repeater {
                model: [
                    { label: "Apps", value: Hub.installedApps, unit: "installed", icon: "library" },
                    { label: "Add-ons", value: Hub.installedAddons, unit: "installed", icon: "addons" },
                    { label: "Disk space", value: Theme.size(Hub.freeSpace), unit: "free", icon: "disk" }
                ]
                delegate: Card {
                    required property var modelData
                    width: (parent.width - 28) / 3
                    height: 104
                    Text { textFormat: Text.PlainText; text: modelData.label; color: Theme.muted; font.family: Theme.font; font.pixelSize: 13 }
                    Icon { anchors.right: parent.right; name: modelData.icon; size: 16; color: Theme.muted }
                    Row {
                        anchors.bottom: parent.bottom
                        spacing: 8
                        Text { textFormat: Text.PlainText; text: modelData.value; color: Theme.text; font.family: Theme.font; font.pixelSize: 30; font.weight: Font.Medium }
                        Text { textFormat: Text.PlainText; text: modelData.unit; color: Theme.muted; font.family: Theme.font; font.pixelSize: 13; anchors.baseline: parent.children[0].baseline }
                    }
                }
            }
        }
    }

    Card {
        anchors.top: top.bottom
        anchors.topMargin: 14
        anchors.bottom: parent.bottom
        width: parent.width - 14
        padding: 20
        Item {
            id: head
            width: parent.width
            height: 34
            SectionTitle { text: "Installed"; anchors.verticalCenter: parent.verticalCenter }
            Rectangle {
                anchors.right: parent.right
                height: 34; width: filters.implicitWidth + 8; radius: 10
                color: "transparent"; border.color: Theme.line2
                Row {
                    id: filters
                    anchors.centerIn: parent
                    spacing: 2
                    Repeater {
                        // "App sources": apt sources that came with apps from outside RoninOS
                        model: [{ k: "all", l: "All" }, { k: "apps", l: "Apps" }, { k: "addons", l: "Add-ons" }, { k: "sources", l: "App sources" }]
                        delegate: Rectangle {
                            required property var modelData
                            objectName: "filter-" + modelData.k
                            visible: modelData.k !== "sources" || Hub.sources.length > 0
                            width: fl.implicitWidth + 22; height: 26; radius: 7
                            color: root.filter === modelData.k ? Theme.hover : "transparent"
                            Text { textFormat: Text.PlainText; id: fl; anchors.centerIn: parent; text: modelData.l; color: root.filter === modelData.k ? Theme.text : Theme.muted; font.family: Theme.font; font.pixelSize: 13; font.weight: Font.Medium }
                            MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: root.filter = modelData.k }
                        }
                    }
                }
            }
        }
        Text {
            textFormat: Text.PlainText
            visible: Hub.library.count === 0 && root.filter !== "sources"
            anchors.top: head.bottom; anchors.topMargin: 30
            anchors.horizontalCenter: parent.horizontalCenter
            text: "Apps you install show up here."
            color: Theme.muted; font.family: Theme.font; font.pixelSize: 14
        }
        ListView {
            id: sourcesList
            objectName: "sourcesList"
            visible: root.filter === "sources"
            anchors.top: head.bottom
            anchors.topMargin: 6
            width: parent.width
            height: parent.height - head.height - 6
            clip: true
            boundsBehavior: Flickable.StopAtBounds
            model: Hub.sources
            ScrollBar.vertical: ScrollBar {}
            header: Text {
                textFormat: Text.PlainText
                width: sourcesList.width
                bottomPadding: 10
                wrapMode: Text.WordWrap
                text: "Some apps from outside RoninOS add their own source for updates. Removing a source stops those updates; the app stays installed."
                color: Theme.muted; font.family: Theme.font; font.pixelSize: 13
            }
            delegate: Item {
                required property var modelData
                width: sourcesList.width
                height: 61
                Rectangle { width: parent.width; height: 1; color: Theme.line }
                Column {
                    anchors.verticalCenter: parent.verticalCenter
                    width: parent.width - 140
                    Text { textFormat: Text.PlainText; text: modelData.name; elide: Text.ElideRight; width: parent.width; color: Theme.text; font.family: Theme.font; font.pixelSize: 14; font.weight: Font.DemiBold }
                    Text { textFormat: Text.PlainText; text: modelData.url; elide: Text.ElideMiddle; width: parent.width; color: Theme.muted; font.family: Theme.font; font.pixelSize: 12 }
                }
                PillButton {
                    objectName: "sourceRemove"
                    small: true; kind: "ghost"; text: "Remove"
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    onClicked: Hub.removeSource(modelData.file)
                }
            }
        }
        ListView {
            id: list
            objectName: "libraryList"
            visible: root.filter !== "sources"
            anchors.top: head.bottom
            anchors.topMargin: 6
            width: parent.width
            height: parent.height - head.height - 6
            clip: true
            boundsBehavior: Flickable.StopAtBounds
            model: Hub.library
            ScrollBar.vertical: ScrollBar {}
            delegate: Item {
                id: libraryRow
                required property string appId
                required property string name
                required property string summary
                required property string icon
                required property string kind
                required property string version
                required property string status
                required property int percent
                required property bool addon
                required property bool removable
                readonly property bool shown: root.filter === "all" || (root.filter === "addons") === addon
                width: list.width
                height: shown ? 70 : 0
                visible: shown
                Rectangle { width: parent.width; height: 1; color: Theme.line }
                Row {
                    x: 0
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 14
                    AppIcon { appId: parent.parent.appId; name: parent.parent.name; source: parent.parent.icon; size: 46; anchors.verticalCenter: parent.verticalCenter }
                    Column {
                        anchors.verticalCenter: parent.verticalCenter
                        width: list.width - 470
                        Text { textFormat: Text.PlainText; text: name; elide: Text.ElideRight; width: parent.width; color: Theme.text; font.family: Theme.font; font.pixelSize: 14; font.weight: Font.DemiBold }
                        Text { textFormat: Text.PlainText; text: summary + (addon ? " · add-on" : ""); elide: Text.ElideRight; width: parent.width; color: Theme.muted; font.family: Theme.font; font.pixelSize: 12 }
                    }
                }
                Row {
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 14
                    Chip { text: kind === "deb" ? ".deb" : kind === "appimage" ? "AppImage" : "Flatpak"; anchors.verticalCenter: parent.verticalCenter }
                    Text { textFormat: Text.PlainText; width: 80; horizontalAlignment: Text.AlignRight; elide: Text.ElideLeft; text: version; color: Theme.muted; font.family: Theme.font; font.pixelSize: 13; anchors.verticalCenter: parent.verticalCenter }
                    Item {
                        width: 160; height: 34
                        anchors.verticalCenter: parent.verticalCenter
                        Text {
                            textFormat: Text.PlainText
                            visible: status !== ""
                            anchors.right: parent.right
                            anchors.verticalCenter: parent.verticalCenter
                            text: status === "waiting" ? "Waiting" : "Removing · " + percent + "%"
                            color: Theme.accentText; font.family: Theme.font; font.pixelSize: 13
                        }
                        Row {
                            visible: status === ""
                            anchors.right: parent.right
                            spacing: 8
                            PillButton { objectName: "libraryOpen_" + appId; small: true; text: Hub.opening === appId ? "Opening…" : "Open"; enabled: Hub.opening !== appId; visible: !addon; onClicked: Hub.open(appId, kind) }
                            PillButton { objectName: "libraryRemove"; small: true; kind: "ghost"; text: "Remove"; visible: libraryRow.removable; onClicked: window.askRemove(libraryRow.appId, libraryRow.kind, libraryRow.name) }
                            // part of RoninOS (RoninHub itself): kept, never removed from here
                            Text {
                                objectName: "libraryPartOfRoninOS"
                                textFormat: Text.PlainText
                                visible: !libraryRow.removable
                                anchors.verticalCenter: parent.verticalCenter
                                text: "Part of RoninOS"
                                color: Theme.muted; font.family: Theme.font; font.pixelSize: 13
                            }
                        }
                    }
                }
            }
        }
    }
}
