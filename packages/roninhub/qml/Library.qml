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
        Frame {
            width: parent.width
            Row {
                width: parent.width
                height: 82
                Repeater {
                    model: [
                        { label: "Apps", value: Hub.installedApps, unit: "installed" },
                        { label: "Add-ons", value: Hub.installedAddons, unit: "installed" },
                        { label: "Disk space", value: Theme.size(Hub.freeSpace), unit: "free" }
                    ]
                    delegate: Item {
                        required property var modelData
                        required property int index
                        width: parent.width / 3
                        height: parent.height
                        Rectangle { visible: index > 0; width: 1; height: parent.height; color: Theme.line }
                        Text { textFormat: Text.PlainText; x: 18; y: 13; text: modelData.label; color: Theme.muted; font.family: Theme.font; font.pixelSize: 13 }
                        Row {
                            x: 18
                            anchors.bottom: parent.bottom
                            anchors.bottomMargin: 11
                            spacing: 7
                            Text { textFormat: Text.PlainText; text: modelData.value; color: Theme.text; font.family: Theme.font; font.pixelSize: 26; font.weight: Font.DemiBold; font.letterSpacing: -0.5 }
                            Text { textFormat: Text.PlainText; text: modelData.unit; color: Theme.muted; font.family: Theme.font; font.pixelSize: 13; anchors.baseline: parent.children[0].baseline }
                        }
                    }
                }
            }
        }
        // Installed apps that get no more updates, and what each continues as.
        Rectangle {
            objectName: "abandonedApps"
            visible: Hub.abandoned.length > 0
            width: parent.width
            height: abandonedRows.height + 20
            radius: Theme.innerRadius
            color: Theme.warnTint
            border.color: Theme.warnLine
            Column {
                id: abandonedRows
                x: 18; y: 10
                width: parent.width - 30
                Repeater {
                    model: Hub.abandoned
                    delegate: Item {
                        id: gone
                        required property var modelData
                        width: abandonedRows.width
                        height: Math.max(44, goneText.height + 12)
                        Column {
                            id: goneText
                            anchors.verticalCenter: parent.verticalCenter
                            width: parent.width - (see.visible ? see.width + 16 : 0)
                            spacing: 2
                            Text { textFormat: Text.PlainText; width: parent.width; elide: Text.ElideRight; text: gone.modelData.name + " is no longer maintained"; color: Theme.text; font.family: Theme.font; font.pixelSize: 14; font.weight: Font.DemiBold }
                            Text { textFormat: Text.PlainText; width: parent.width; wrapMode: Text.WordWrap; text: gone.modelData.text; color: Theme.text; font.family: Theme.font; font.pixelSize: 13 }
                        }
                        PillButton {
                            id: see
                            objectName: "abandonedSee-" + gone.modelData.id
                            visible: gone.modelData.replacement !== ""
                            anchors.right: parent.right
                            anchors.verticalCenter: parent.verticalCenter
                            small: true
                            text: "See " + gone.modelData.replacementName
                            onClicked: root.openApp(gone.modelData.replacement)
                        }
                    }
                }
            }
        }
    }
    Entrance { page: root; column: top }

    Frame {
        fills: true
        anchors.top: top.bottom
        anchors.topMargin: 16
        anchors.bottom: parent.bottom
        width: parent.width - 14
        title: "Installed"
        trailing: Segmented {
            prefix: "filter-"
            // "App sources": apt sources that came with apps from outside RoninOS
            options: [{ key: "all", label: "All" }, { key: "apps", label: "Apps" }, { key: "addons", label: "Add-ons" },
                      { key: "sources", label: "App sources", visible: Hub.sources.length > 0 }]
            current: root.filter
            onPicked: (key) => root.filter = key
        }
        Text {
            textFormat: Text.PlainText
            visible: Hub.library.count === 0 && root.filter !== "sources"
            y: 30
            anchors.horizontalCenter: parent.horizontalCenter
            text: "Apps you install show up here."
            color: Theme.muted; font.family: Theme.font; font.pixelSize: 14
        }
        ListView {
            id: sourcesList
            objectName: "sourcesList"
            visible: root.filter === "sources"
            anchors.fill: parent
            clip: true
            boundsBehavior: Flickable.StopAtBounds
            model: Hub.sources
            ScrollBar.vertical: ScrollBar {}
            header: Text {
                textFormat: Text.PlainText
                width: sourcesList.width
                padding: 14
                leftPadding: 16
                wrapMode: Text.WordWrap
                text: "Some apps from outside RoninOS add their own source for updates. Removing a source stops those updates; the app stays installed."
                color: Theme.muted; font.family: Theme.font; font.pixelSize: 13
            }
            delegate: Item {
                required property var modelData
                width: sourcesList.width
                height: 62
                Rectangle { width: parent.width; height: 1; color: Theme.line }
                Column {
                    x: 16
                    anchors.verticalCenter: parent.verticalCenter
                    width: parent.width - 156
                    Text { textFormat: Text.PlainText; text: modelData.name; elide: Text.ElideRight; width: parent.width; color: Theme.text; font.family: Theme.font; font.pixelSize: 14; font.weight: Font.DemiBold }
                    Text { textFormat: Text.PlainText; text: modelData.url; elide: Text.ElideMiddle; width: parent.width; color: Theme.muted; font.family: Theme.font; font.pixelSize: 12 }
                }
                PillButton {
                    objectName: "sourceRemove"
                    visible: !sourceStop.visible
                    small: true; kind: "ghost"; text: "Remove"
                    anchors.right: parent.right
                    anchors.rightMargin: 12
                    anchors.verticalCenter: parent.verticalCenter
                    onClicked: Hub.removeSource(modelData.file)
                }
                StopWaiting {
                    id: sourceStop
                    objectName: "sourceCancel"
                    anchors.right: parent.right
                    anchors.rightMargin: 12
                    anchors.verticalCenter: parent.verticalCenter
                    job: "source:" + modelData.file
                    what: "removing " + modelData.name
                }
            }
        }
        ListView {
            id: list
            objectName: "libraryList"
            visible: root.filter !== "sources"
            anchors.fill: parent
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
                height: shown ? 66 : 0
                visible: shown
                Rectangle { visible: libraryRow.y > 1; width: parent.width; height: 1; color: Theme.line }
                Row {
                    x: 16
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 14
                    AppIcon { appId: parent.parent.appId; name: parent.parent.name; source: parent.parent.icon; size: 40; anchors.verticalCenter: parent.verticalCenter }
                    Column {
                        anchors.verticalCenter: parent.verticalCenter
                        width: list.width - 486
                        Text { textFormat: Text.PlainText; text: name; elide: Text.ElideRight; width: parent.width; color: Theme.text; font.family: Theme.font; font.pixelSize: 14; font.weight: Font.DemiBold }
                        Text { textFormat: Text.PlainText; text: summary + (addon ? " · add-on" : ""); elide: Text.ElideRight; width: parent.width; color: Theme.muted; font.family: Theme.font; font.pixelSize: 12 }
                    }
                }
                Row {
                    anchors.right: parent.right
                    anchors.rightMargin: 12
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 14
                    Chip { text: kind === "deb" ? ".deb" : kind === "appimage" ? "AppImage" : "Flatpak"; anchors.verticalCenter: parent.verticalCenter }
                    Text { textFormat: Text.PlainText; width: 80; horizontalAlignment: Text.AlignRight; elide: Text.ElideLeft; text: version; color: Theme.muted; font.family: Theme.font; font.pixelSize: 13; anchors.verticalCenter: parent.verticalCenter }
                    Item {
                        width: 160; height: 34
                        anchors.verticalCenter: parent.verticalCenter
                        StopWaiting {
                            id: libraryStop
                            objectName: "libraryCancel_" + appId
                            anchors.right: parent.right
                            job: libraryRow.appId
                            what: "removing " + libraryRow.name
                        }
                        Text {
                            textFormat: Text.PlainText
                            visible: status !== ""
                            anchors.right: libraryStop.visible ? libraryStop.left : parent.right
                            anchors.rightMargin: libraryStop.visible ? 12 : 0
                            anchors.verticalCenter: parent.verticalCenter
                            text: status === "waiting" ? "Waiting" : "Removing · " + percent + "%"
                            color: Theme.accentText; font.family: Theme.font; font.pixelSize: 13
                        }
                        Row {
                            visible: status === ""
                            anchors.right: parent.right
                            spacing: 8
                            PillButton { objectName: "libraryOpen_" + appId; small: true; text: Hub.opening === appId ? "Opening…" : "Open"; enabled: Hub.opening !== appId; visible: !addon; onClicked: Hub.open(libraryRow.appId, libraryRow.kind) }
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
