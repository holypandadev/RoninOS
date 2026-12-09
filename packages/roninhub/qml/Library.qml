import QtQuick
import QtQuick.Controls.Basic
import RoninHub
import RoninHub.Core

// Everything installed, with Open and Remove.
Item {
    id: root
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
                    Text { text: modelData.label; color: Theme.muted; font.family: Theme.font; font.pixelSize: 13 }
                    Icon { anchors.right: parent.right; name: modelData.icon; size: 16; color: Theme.muted }
                    Row {
                        anchors.bottom: parent.bottom
                        spacing: 8
                        Text { text: modelData.value; color: Theme.text; font.family: Theme.font; font.pixelSize: 30; font.weight: Font.Medium }
                        Text { text: modelData.unit; color: Theme.muted; font.family: Theme.font; font.pixelSize: 13; anchors.baseline: parent.children[0].baseline }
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
                        model: [{ k: "all", l: "All" }, { k: "apps", l: "Apps" }, { k: "addons", l: "Add-ons" }]
                        delegate: Rectangle {
                            required property var modelData
                            objectName: "filter-" + modelData.k
                            width: fl.implicitWidth + 22; height: 26; radius: 7
                            color: root.filter === modelData.k ? Theme.hover : "transparent"
                            Text { id: fl; anchors.centerIn: parent; text: modelData.l; color: root.filter === modelData.k ? Theme.text : Theme.muted; font.family: Theme.font; font.pixelSize: 13; font.weight: Font.Medium }
                            MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: root.filter = modelData.k }
                        }
                    }
                }
            }
        }
        Text {
            visible: Hub.library.count === 0
            anchors.top: head.bottom; anchors.topMargin: 30
            anchors.horizontalCenter: parent.horizontalCenter
            text: "Apps you install show up here."
            color: Theme.muted; font.family: Theme.font; font.pixelSize: 14
        }
        ListView {
            id: list
            objectName: "libraryList"
            anchors.top: head.bottom
            anchors.topMargin: 6
            width: parent.width
            height: parent.height - head.height - 6
            clip: true
            boundsBehavior: Flickable.StopAtBounds
            model: Hub.library
            ScrollBar.vertical: ScrollBar {}
            delegate: Item {
                required property string appId
                required property string name
                required property string summary
                required property string icon
                required property string kind
                required property string version
                required property string status
                required property int percent
                required property bool addon
                readonly property bool shown: root.filter === "all" || (root.filter === "addons") === addon
                width: list.width
                height: shown ? 61 : 0
                visible: shown
                Rectangle { width: parent.width; height: 1; color: Theme.line }
                Row {
                    x: 0
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 14
                    AppIcon { appId: parent.parent.appId; name: parent.parent.name; source: parent.parent.icon; size: 38; anchors.verticalCenter: parent.verticalCenter }
                    Column {
                        anchors.verticalCenter: parent.verticalCenter
                        width: list.width - 470
                        Text { text: name; elide: Text.ElideRight; width: parent.width; color: Theme.text; font.family: Theme.font; font.pixelSize: 14; font.weight: Font.DemiBold }
                        Text { text: summary + (addon ? " · add-on" : ""); elide: Text.ElideRight; width: parent.width; color: Theme.muted; font.family: Theme.font; font.pixelSize: 12 }
                    }
                }
                Row {
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 14
                    Chip { text: kind === "deb" ? ".deb" : "Flatpak"; anchors.verticalCenter: parent.verticalCenter }
                    Text { width: 80; horizontalAlignment: Text.AlignRight; elide: Text.ElideLeft; text: version; color: Theme.muted; font.family: Theme.font; font.pixelSize: 13; anchors.verticalCenter: parent.verticalCenter }
                    Item {
                        width: 160; height: 34
                        anchors.verticalCenter: parent.verticalCenter
                        Text {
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
                            PillButton { small: true; text: "Open"; visible: !addon; onClicked: Hub.open(appId, kind) }
                            PillButton { small: true; kind: "ghost"; text: "Remove"; onClicked: Hub.remove(appId, parent.parent.parent.kind) }
                        }
                    }
                }
            }
        }
    }
}
