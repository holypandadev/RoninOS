import QtQuick
import QtQuick.Controls.Basic
import RoninHub
import RoninHub.Core

// A downloaded file someone double-clicked: what it is, plain warnings, and Install (or Add to my apps).
Flickable {
    id: root
    readonly property var info: Hub.file
    readonly property bool busy: info.status === "running" || info.status === "waiting"
    readonly property bool ready: info.state === "ready"
    contentHeight: column.height + 8
    clip: true
    boundsBehavior: Flickable.StopAtBounds
    ScrollBar.vertical: ScrollBar {}

    Column {
        id: column
        width: root.width - 14
        spacing: 16
        Entrance { page: root; column: column }
        Header { width: parent.width; title: "Downloaded file"; subtitle: info.fileName || "" }
        Frame {
            width: parent.width
            padding: 20
            Item {
                width: parent.width
                height: 80
                Row {
                    spacing: 20
                    AppIcon { appId: info.id || ""; name: info.name || ""; source: info.icon || ""; size: 80 }
                    Column {
                        spacing: 6
                        anchors.verticalCenter: parent.verticalCenter
                        width: root.width - 480
                        Text {
                            objectName: "fileTitle"
                            width: parent.width
                            elide: Text.ElideRight
                            text: info.state === "checking" ? "Reading the file..." : (info.name || "")
                            textFormat: Text.PlainText   // from the file: never HTML
                            color: Theme.text; font.family: Theme.font; font.pixelSize: 26; font.weight: Font.DemiBold
                        }
                        Text {
                            width: parent.width
                            elide: Text.ElideRight
                            visible: text !== ""
                            text: info.summary || ""
                            textFormat: Text.PlainText   // from the file: never HTML
                            color: Theme.muted; font.family: Theme.font; font.pixelSize: 14
                        }
                        Row {
                            spacing: 6
                            Chip { visible: (info.typeLabel || "") !== ""; text: info.typeLabel || "" }
                            Chip {
                                visible: info.installed === true
                                text: "Installed"
                                iconName: "check"
                                textColor: Theme.ok
                                fill: Theme.okTint
                            }
                        }
                    }
                }
                Column {
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 8
                    Row {
                        anchors.right: parent.right
                        spacing: 8
                        visible: root.busy
                        ProgressPill {
                            objectName: "fileProgress"
                            width: fileStop.visible ? 220 - parent.spacing - fileStop.width : 220
                            percent: info.percent || 0
                            text: info.status === "waiting" ? "Waiting..." : (info.kind === "appimage" ? "Adding" : "Installing") + " · " + (info.percent || 0) + "%"
                        }
                        StopWaiting {
                            id: fileStop
                            objectName: "fileCancel"
                            height: 40   // the bar's
                            job: info.job || ""
                            what: "installing " + (info.name || "")
                        }
                    }
                    PillButton {
                        objectName: "fileInstallButton"
                        visible: root.ready && !root.busy && !info.installed
                        kind: "primary"
                        text: info.action || "Install"
                        width: 140
                        onClicked: Hub.installFile()
                    }
                    PillButton {
                        objectName: "fileOpenButton"
                        visible: info.installed === true && !root.busy
                        kind: "primary"
                        text: "Open"
                        width: 140
                        onClicked: Hub.openInstalledFile()
                    }
                }
            }
        }
        // Why it can't be installed.
        Frame {
            padding: 16
            objectName: "fileError"
            visible: info.state === "error"
            width: parent.width
            Row {
                width: parent.width
                spacing: 10
                Icon { name: "info"; size: 16; color: Theme.accentText; anchors.verticalCenter: parent.verticalCenter }
                Text { width: parent.width - 26; text: info.error || ""; wrapMode: Text.WordWrap; color: Theme.text; font.family: Theme.font; font.pixelSize: 14; textFormat: Text.PlainText }
            }
        }
        Frame {
            padding: 16
            objectName: "fileWarnings"
            visible: root.ready
            width: parent.width
            Column {
                width: parent.width
                spacing: 10
                Repeater {
                    model: info.warnings || []
                    delegate: Row {
                        required property string modelData
                        width: parent.width
                        spacing: 10
                        Icon { name: "info"; size: 16; color: Theme.warn }
                        Text { width: parent.width - 26; text: modelData; wrapMode: Text.WordWrap; color: Theme.text; font.family: Theme.font; font.pixelSize: 14; textFormat: Text.PlainText }
                    }
                }
                Text {
                    visible: (info.note || "") !== ""
                    leftPadding: 26
                    text: info.note || ""
                    textFormat: Text.PlainText   // from the file: never HTML
                    color: Theme.muted; font.family: Theme.font; font.pixelSize: 13
                }
            }
        }
        // A Flatpak app's permissions, in plain words.
        Frame {
            title: "What it can do"
            padding: 16
            objectName: "filePermissions"
            visible: root.ready && (info.kind === "flatpak" || info.kind === "flatpakref")
            width: parent.width
            Column {
                width: parent.width
                spacing: 10
                Repeater {
                    model: info.permissions || []
                    delegate: Row {
                        required property string modelData
                        spacing: 10
                        Icon { name: "check"; size: 14; color: Theme.muted; anchors.verticalCenter: parent.verticalCenter }
                        Text { text: modelData; color: Theme.text; font.family: Theme.font; font.pixelSize: 14; textFormat: Text.PlainText }
                    }
                }
                Text {
                    textFormat: Text.PlainText
                    visible: (info.permissions || []).length === 0
                    text: "Nothing beyond its own sandbox"
                    color: Theme.muted; font.family: Theme.font; font.pixelSize: 14
                }
            }
        }
        // What else a .deb brings with it.
        Frame {
            title: "Also installs"
            padding: 16
            objectName: "filePullsIn"
            visible: root.ready && info.kind === "deb"
            width: parent.width
            Column {
                width: parent.width
                spacing: 10
                Text {
                    width: parent.width
                    text: (info.pullsIn || []).length ? info.pullsIn.join(", ") : "Nothing else"
                    textFormat: Text.PlainText   // from the file: never HTML
                    wrapMode: Text.WordWrap
                    color: (info.pullsIn || []).length ? Theme.text : Theme.muted
                    font.family: Theme.font; font.pixelSize: 14
                }
            }
        }
        Frame {
            visible: root.ready
            width: parent.width
            title: "Details"
            Row {
                width: parent.width
                Repeater {
                    model: [
                        { label: "Version", value: info.version || (info.kind === "flatpakref" ? "Newest from its source" : "—") },
                        { label: "Publisher", value: info.publisher || "—" },
                        { label: "Size", value: Theme.size(info.size || 0) || "—" }
                    ]
                    delegate: Item {
                        required property var modelData
                        required property int index
                        width: parent.width / 3
                        height: 64
                        Rectangle { visible: index > 0; width: 1; height: parent.height; color: Theme.line }
                        Column {
                            x: 16
                            anchors.verticalCenter: parent.verticalCenter
                            width: parent.width - 28
                            spacing: 2
                            Text { textFormat: Text.PlainText; text: modelData.label; color: Theme.muted; font.family: Theme.font; font.pixelSize: 12 }
                            Text { textFormat: Text.PlainText; width: parent.width; elide: Text.ElideRight; text: modelData.value; color: Theme.text; font.family: Theme.font; font.pixelSize: 14; font.weight: Font.DemiBold }
                        }
                    }
                }
            }
        }
    }
}
