import QtQuick
import QtQuick.Controls.Basic
import RoninHub
import RoninHub.Core

// One app: what it is, which package type to install, and install / open / remove.
Flickable {
    id: root
    property string appId
    signal back()
    readonly property var info: Hub.revision, Hub.app(appId)
    property string chosen: ""
    readonly property string kind: info.installedKind || chosen || info.preferredKind || ""
    readonly property bool installedChosen: info.installedKind !== "" && info.installedKind === kind
    readonly property var packages: info.packages || []
    readonly property var chosenPackage: {
        for (const p of packages) if (p.kind === kind) return p
        return packages.length ? packages[0] : {}
    }
    onAppIdChanged: chosen = ""
    contentHeight: column.height + 8
    clip: true
    boundsBehavior: Flickable.StopAtBounds
    ScrollBar.vertical: ScrollBar {}

    Column {
        id: column
        width: root.width - 14
        spacing: 16
        Entrance { page: root; column: column }
        Header {
            width: parent.width
            back: true
            readonly property string category: (info.categories || []).length ? info.categories[0] : ""
            title: category || "Discover"
            subtitle: category ? "Discover" : ""
            onBackClicked: root.back()
        }
        Frame {
            width: parent.width
            padding: 20
            Item {
                width: parent.width
                height: 80
                Row {
                    spacing: 20
                    AppIcon { appId: root.appId; name: info.name || ""; source: info.icon || ""; size: 80 }
                    Column {
                        spacing: 6
                        anchors.verticalCenter: parent.verticalCenter
                        width: Math.max(0, root.width - 14 - 50 - 100 - 20 - actions.width)   // all but the icon and the buttons
                        Text { textFormat: Text.PlainText; objectName: "appName"; text: info.name || ""; color: Theme.text; font.family: Theme.font; font.pixelSize: 26; font.weight: Font.DemiBold }
                        Text {
                            textFormat: Text.PlainText
                            width: parent.width
                            elide: Text.ElideRight
                            text: (info.summary || "") + (info.developer ? " · " + info.developer : "")
                            color: Theme.muted; font.family: Theme.font; font.pixelSize: 14
                        }
                        Row {
                            spacing: 6
                            Chip { visible: (info.license || "") !== ""; text: info.license || "" }
                            Chip { text: root.kind === "deb" ? ".deb" : "Flatpak" }
                            Chip {
                                visible: info.installedKind !== ""
                                text: "Installed"
                                iconName: "check"
                                textColor: Theme.ok
                                fill: Theme.okTint
                            }
                        }
                    }
                }
                Column {
                    id: actions
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 8
                    ProgressPill {
                        objectName: "progress"
                        visible: info.status === "running" || info.status === "waiting"
                        percent: info.percent || 0
                        text: info.status === "waiting" ? "Waiting..." : (info.installedKind ? "Removing" : "Installing") + " · " + (info.percent || 0) + "%"
                    }
                    PillButton {
                        objectName: "installButton"
                        visible: !info.status && !root.installedChosen
                        kind: "primary"
                        text: "Install"
                        width: 140
                        onClicked: Hub.install(root.appId, root.kind)
                    }
                    Row {
                        visible: !info.status && root.installedChosen
                        spacing: 8
                        PillButton { objectName: "openButton"; kind: "primary"; text: Hub.opening === root.appId ? "Opening…" : "Open"; enabled: Hub.opening !== root.appId; onClicked: Hub.open(root.appId, root.kind) }
                        PillButton { objectName: "removeButton"; kind: "ghost"; text: "Remove"; visible: Hub.removable(root.appId, root.kind); onClicked: window.askRemove(root.appId, root.kind, root.info.name || root.appId) }
                        // part of RoninOS (RoninHub itself): kept, never removed from here, as in the Library
                        // (audit 20 Dec: its Remove did nothing and said nothing)
                        Text {
                            objectName: "partOfRoninOS"
                            textFormat: Text.PlainText
                            visible: !Hub.removable(root.appId, root.kind)
                            anchors.verticalCenter: parent.verticalCenter
                            text: "Part of RoninOS"
                            color: Theme.meta; font.family: Theme.font; font.pixelSize: 13
                        }
                    }
                }
            }
        }
        ScreenshotGallery {
            width: parent.width
            appId: root.appId
            shots: info.screenshots || []
        }
        PackageTypeChoice {
            width: parent.width
            visible: root.packages.length > 1
            packages: root.packages
            chosen: root.kind
            locked: info.installedKind || ""
            onChoose: (k) => root.chosen = k
        }
        Frame {
            width: parent.width
            title: "About"
            Column {
                width: parent.width
                Text {
                    width: parent.width
                    padding: 16
                    text: info.description || info.summary || ""
                    textFormat: Text.StyledText   // styled on purpose: safeDescription keeps only p, ul, ol, li, em, code
                    wrapMode: Text.WordWrap
                    color: Theme.muted; font.family: Theme.font; font.pixelSize: 14
                    lineHeight: 1.35
                }
                Rectangle { width: parent.width; height: 1; color: Theme.line }
                Row {
                    width: parent.width
                    Repeater {
                        model: [
                            { label: "Version", value: root.chosenPackage.version || "—" },
                            { label: "Developer", value: info.developer || "—" },
                            { label: "Licence", value: info.license || "—" },
                            { label: "Category", value: (info.categories || []).length ? info.categories[0] : "—" }
                        ]
                        delegate: Item {
                            required property var modelData
                            required property int index
                            width: parent.width / 4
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
}
