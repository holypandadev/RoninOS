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
        spacing: 14
        Header { width: parent.width; title: "Downloaded file"; subtitle: info.fileName || "" }
        Card {
            width: parent.width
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
                    ProgressPill {
                        objectName: "fileProgress"
                        visible: root.busy
                        percent: info.percent || 0
                        text: info.status === "waiting" ? "Waiting..." : (info.kind === "appimage" ? "Adding" : "Installing") + " · " + (info.percent || 0) + "%"
                    }
                    PillButton {
                        objectName: "fileInstallButton"
                        visible: root.ready && !root.busy && !info.installed
                        kind: "primary"
                        text: info.action || "Install"
                        width: 160
                        onClicked: Hub.installFile()
                    }
                    PillButton {
                        objectName: "fileOpenButton"
                        visible: info.installed === true && !root.busy
                        kind: "primary"
                        text: "Open"
                        width: 160
                        onClicked: Hub.openInstalledFile()
                    }
                }
            }
        }
        // Why it can't be installed.
        Card {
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
        Card {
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
        Card {
            objectName: "filePermissions"
            visible: root.ready && (info.kind === "flatpak" || info.kind === "flatpakref")
            width: parent.width
            Column {
                width: parent.width
                spacing: 10
                SectionTitle { text: "What it can do" }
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
        Card {
            objectName: "filePullsIn"
            visible: root.ready && info.kind === "deb"
            width: parent.width
            Column {
                width: parent.width
                spacing: 10
                SectionTitle { text: "Also installs" }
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
        Card {
            visible: root.ready
            width: parent.width
            Row {
                width: parent.width
                Repeater {
                    model: [
                        { label: "Version", value: info.version || (info.kind === "flatpakref" ? "Newest from its source" : "—") },
                        { label: "Publisher", value: info.publisher || "—" },
                        { label: "Size", value: Theme.size(info.size || 0) || "—" }
                    ]
                    delegate: Column {
                        required property var modelData
                        width: parent.width / 3
                        spacing: 4
                        Text { text: modelData.label; color: Theme.meta; font.family: Theme.font; font.pixelSize: 12; textFormat: Text.PlainText }
                        Text { width: parent.width - 12; elide: Text.ElideRight; text: modelData.value; color: Theme.text; font.family: Theme.font; font.pixelSize: 15; font.weight: Font.Medium; textFormat: Text.PlainText }
                    }
                }
            }
        }
    }
}
