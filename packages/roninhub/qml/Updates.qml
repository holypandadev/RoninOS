import QtQuick
import QtQuick.Controls.Basic
import RoninHub
import RoninHub.Core

// System and app updates: check, then Update all.
Item {
    id: root

    Column {
        id: top
        width: parent.width - 14
        spacing: 18
        Header {
            width: parent.width
            title: "Updates"
            subtitle: Hub.updatesState === "checking" ? "Checking for updates..."
                    : Hub.updateCount === 0 ? "Everything is up to date"
                    : Hub.updateCount + (Hub.updateCount === 1 ? " update" : " updates") + (Hub.updateSize > 0 ? " · " + Theme.size(Hub.updateSize) : "")
            PillButton {
                objectName: "checkButton"
                iconName: "restart"
                text: "Check now"
                enabled: Hub.updatesState === ""
                onClicked: Hub.checkUpdates()
            }
            PillButton {
                objectName: "updateAllButton"
                kind: "primary"
                text: Hub.updatesState === "updating" ? "Updating..." : "Update all"
                visible: Hub.updateCount > 0
                enabled: Hub.updatesState === "" || Hub.updatesState === "done"
                onClicked: Hub.updateAll()
            }
        }
        Rectangle {
            objectName: "restartBanner"
            visible: Hub.systemStaged
            width: parent.width
            height: 56
            radius: 14
            color: Theme.warnTint
            Row {
                x: 18
                anchors.verticalCenter: parent.verticalCenter
                spacing: 12
                Icon { name: "restart"; size: 18; color: Theme.warn; anchors.verticalCenter: parent.verticalCenter }
                Text {
                    text: "The system update is ready. It installs the next time you restart."
                    color: Theme.text; font.family: Theme.font; font.pixelSize: 14
                    anchors.verticalCenter: parent.verticalCenter
                }
            }
        }
        // App sources from outside RoninOS left out of this update, and why.
        Rectangle {
            objectName: "skippedSources"
            visible: Hub.skippedSources.length > 0
            width: parent.width
            height: skippedLines.implicitHeight + 28
            radius: 14
            color: Theme.warnTint
            Column {
                id: skippedLines
                x: 18; y: 14
                width: parent.width - 36
                spacing: 4
                Repeater {
                    model: Hub.skippedSources
                    delegate: Text {
                        required property string modelData
                        width: skippedLines.width
                        wrapMode: Text.WordWrap
                        text: modelData
                        color: Theme.text; font.family: Theme.font; font.pixelSize: 14
                    }
                }
            }
        }
    }

    // One card per group: RoninOS (installs at restart), Drivers, then Apps (right away).
    Flickable {
        objectName: "updatesList"
        anchors.top: top.bottom
        anchors.topMargin: 14
        anchors.bottom: parent.bottom
        width: parent.width
        contentHeight: groups.height + 8
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        ScrollBar.vertical: ScrollBar {}
        Column {
            id: groups
            width: parent.width - 14
            spacing: 14
            Card {
                objectName: "updatesEmpty"
                width: groups.width
                height: 90
                visible: Hub.updateCount === 0
                Item {
                    width: parent.width; height: 50
                    Text {
                        anchors.centerIn: parent
                        text: Hub.updatesState === "checking" ? "Checking..." : "No updates right now."
                        color: Theme.muted; font.family: Theme.font; font.pixelSize: 14
                    }
                }
            }
            Repeater {
                model: [
                    { group: "system", title: "RoninOS", note: "Installs the next time you restart" }
                ]
                delegate: Card {
                    required property var modelData
                    objectName: "updates-" + modelData.group
                    width: groups.width
                    padding: 0
                    visible: Hub.updateCount, Hub.updateRowsIn(modelData.group) > 0
                    implicitHeight: rows.height + 8
                    Column {
                        id: rows
                        x: 20
                        width: parent.width - 40
                        Item {
                            width: parent.width
                            height: 52
                            SectionTitle { text: modelData.title; anchors.verticalCenter: parent.verticalCenter }
                            Text {
                                anchors.right: parent.right
                                anchors.verticalCenter: parent.verticalCenter
                                text: modelData.note
                                color: Theme.meta; font.family: Theme.font; font.pixelSize: 12
                            }
                        }
                        Repeater {
                            model: Hub.updates
                            delegate: Item {
                                required property string appId
                                required property string name
                                required property string icon
                                required property string detail
                                required property string version
                                required property double size
                                required property string status
                                required property int percent
                                required property string group
                                readonly property bool mine: group === modelData.group
                                visible: mine
                                width: rows.width
                                height: mine ? 70 : 0
                                Rectangle { width: parent.width; height: 1; color: Theme.line }
                                Row {
                                    anchors.verticalCenter: parent.verticalCenter
                                    spacing: 14
                                    Item {
                                        width: 46; height: 46
                                        anchors.verticalCenter: parent.verticalCenter
                                        Rectangle {
                                            visible: appId === "system"
                                            anchors.fill: parent; radius: 12; color: Theme.accentTint
                                            Logo { anchors.centerIn: parent; size: 26 }
                                        }
                                        AppIcon { visible: appId !== "system"; appId: parent.parent.parent.appId; name: parent.parent.parent.name; source: parent.parent.parent.icon; size: 46 }
                                    }
                                    Column {
                                        anchors.verticalCenter: parent.verticalCenter
                                        spacing: 3
                                        Row {
                                            spacing: 8
                                            Text { text: name; color: Theme.text; font.family: Theme.font; font.pixelSize: 14; font.weight: Font.DemiBold }
                                            Rectangle {
                                                visible: group === "system"
                                                anchors.verticalCenter: parent.verticalCenter
                                                width: restartLabel.implicitWidth + 16; height: 20; radius: 10
                                                color: Theme.warnTint
                                                Text { id: restartLabel; anchors.centerIn: parent; text: "Restart"; color: Theme.warn; font.family: Theme.font; font.pixelSize: 11; font.weight: Font.Bold }
                                            }
                                        }
                                        Text { text: detail; color: Theme.muted; font.family: Theme.font; font.pixelSize: 13 }
                                    }
                                }
                                Row {
                                    anchors.right: parent.right
                                    anchors.verticalCenter: parent.verticalCenter
                                    spacing: 18
                                    Text {
                                        anchors.verticalCenter: parent.verticalCenter
                                        text: status === "staged" ? "Ready at restart"
                                            : status === "waiting" ? "Waiting"
                                            : status === "running" ? percent + "%"
                                            : version
                                        color: status === "staged" ? Theme.warn : status !== "" ? Theme.accentText : Theme.meta
                                        font.family: Theme.font; font.pixelSize: 12; font.weight: status !== "" ? Font.Medium : Font.Normal
                                    }
                                    Text {
                                        width: 64
                                        horizontalAlignment: Text.AlignRight
                                        anchors.verticalCenter: parent.verticalCenter
                                        text: Theme.size(size)
                                        color: Theme.meta; font.family: Theme.font; font.pixelSize: 12
                                    }
                                }
                            }
                        }
                    }
                }
            }
            // Graphics drivers: one row per card; a recommended driver gets Install.
            Card {
                objectName: "updates-drivers"
                width: groups.width
                padding: 0
                visible: Hub.drivers.length > 0
                implicitHeight: driverRows.height + 8
                Column {
                    id: driverRows
                    x: 20
                    width: parent.width - 40
                    Item {
                        width: parent.width
                        height: 52
                        SectionTitle { text: "Drivers"; anchors.verticalCenter: parent.verticalCenter }
                        Text {
                            anchors.right: parent.right
                            anchors.verticalCenter: parent.verticalCenter
                            text: "For this PC's graphics card"
                            color: Theme.meta; font.family: Theme.font; font.pixelSize: 12
                        }
                    }
                    Repeater {
                        model: Hub.drivers
                        delegate: Item {
                            required property var modelData
                            required property int index
                            width: driverRows.width
                            height: 70
                            Rectangle { width: parent.width; height: 1; color: Theme.line }
                            Row {
                                anchors.verticalCenter: parent.verticalCenter
                                spacing: 14
                                Rectangle {
                                    width: 46; height: 46; radius: 12
                                    anchors.verticalCenter: parent.verticalCenter
                                    color: modelData.vendor === "nvidia" ? "#13230f" : modelData.vendor === "amd" ? "#2a1012" : modelData.vendor === "intel" ? "#0f1c2a" : Theme.inner
                                    Text {
                                        anchors.centerIn: parent
                                        text: modelData.vendor === "nvidia" ? "NV" : modelData.vendor === "amd" ? "AMD" : modelData.vendor === "intel" ? "Intel" : "GPU"
                                        color: modelData.vendor === "nvidia" ? "#76b900" : modelData.vendor === "amd" ? "#ff5a5f" : modelData.vendor === "intel" ? "#4aa8ff" : Theme.muted
                                        font.family: Theme.font; font.pixelSize: modelData.vendor === "intel" ? 12 : 13; font.weight: Font.Black
                                    }
                                }
                                Column {
                                    anchors.verticalCenter: parent.verticalCenter
                                    spacing: 3
                                    Row {
                                        spacing: 8
                                        Text { text: modelData.title; color: Theme.text; font.family: Theme.font; font.pixelSize: 14; font.weight: Font.DemiBold }
                                        Rectangle {
                                            visible: modelData.recommended && modelData.state !== "restart"
                                            anchors.verticalCenter: parent.verticalCenter
                                            width: recLabel.implicitWidth + 16; height: 20; radius: 10
                                            color: Theme.accentTint
                                            Text { id: recLabel; anchors.centerIn: parent; text: "Recommended"; color: Theme.accentText; font.family: Theme.font; font.pixelSize: 11; font.weight: Font.Bold }
                                        }
                                    }
                                    Text {
                                        text: modelData.detail
                                        color: modelData.state === "secure-boot" || modelData.state === "restart" ? Theme.warn : Theme.muted
                                        font.family: Theme.font; font.pixelSize: 13
                                    }
                                }
                            }
                            Item {
                                anchors.right: parent.right
                                anchors.verticalCenter: parent.verticalCenter
                                width: childrenRect.width
                                height: 34
                                PillButton {
                                    objectName: "driverInstall" + index
                                    visible: modelData.state === "install" && modelData.status === ""
                                    small: true
                                    kind: "primary"
                                    text: "Install"
                                    onClicked: Hub.installDriver(index)
                                }
                                Text {
                                    visible: modelData.status !== "" || modelData.state === "in-use"
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: modelData.status === "waiting" ? "Waiting" : modelData.status === "running" ? modelData.percent + "%" : "In use"
                                    color: modelData.status !== "" ? Theme.accentText : Theme.ok
                                    font.family: Theme.font; font.pixelSize: 12; font.weight: Font.DemiBold
                                }
                            }
                        }
                    }
                }
            }
            Repeater {
                model: [
                    { group: "apps", title: "Apps", note: "Update right away, no restart" }
                ]
                delegate: Card {
                    required property var modelData
                    objectName: "updates-" + modelData.group
                    width: groups.width
                    padding: 0
                    visible: Hub.updateCount, Hub.updateRowsIn(modelData.group) > 0
                    implicitHeight: rows.height + 8
                    Column {
                        id: rows
                        x: 20
                        width: parent.width - 40
                        Item {
                            width: parent.width
                            height: 52
                            SectionTitle { text: modelData.title; anchors.verticalCenter: parent.verticalCenter }
                            Text {
                                anchors.right: parent.right
                                anchors.verticalCenter: parent.verticalCenter
                                text: modelData.note
                                color: Theme.meta; font.family: Theme.font; font.pixelSize: 12
                            }
                        }
                        Repeater {
                            model: Hub.updates
                            delegate: Item {
                                required property string appId
                                required property string name
                                required property string icon
                                required property string detail
                                required property string version
                                required property double size
                                required property string status
                                required property int percent
                                required property string group
                                readonly property bool mine: group === modelData.group
                                visible: mine
                                width: rows.width
                                height: mine ? 70 : 0
                                Rectangle { width: parent.width; height: 1; color: Theme.line }
                                Row {
                                    anchors.verticalCenter: parent.verticalCenter
                                    spacing: 14
                                    Item {
                                        width: 46; height: 46
                                        anchors.verticalCenter: parent.verticalCenter
                                        Rectangle {
                                            visible: appId === "system"
                                            anchors.fill: parent; radius: 12; color: Theme.accentTint
                                            Logo { anchors.centerIn: parent; size: 26 }
                                        }
                                        AppIcon { visible: appId !== "system"; appId: parent.parent.parent.appId; name: parent.parent.parent.name; source: parent.parent.parent.icon; size: 46 }
                                    }
                                    Column {
                                        anchors.verticalCenter: parent.verticalCenter
                                        spacing: 3
                                        Row {
                                            spacing: 8
                                            Text { text: name; color: Theme.text; font.family: Theme.font; font.pixelSize: 14; font.weight: Font.DemiBold }
                                            Rectangle {
                                                visible: group === "system"
                                                anchors.verticalCenter: parent.verticalCenter
                                                width: restartLabel.implicitWidth + 16; height: 20; radius: 10
                                                color: Theme.warnTint
                                                Text { id: restartLabel; anchors.centerIn: parent; text: "Restart"; color: Theme.warn; font.family: Theme.font; font.pixelSize: 11; font.weight: Font.Bold }
                                            }
                                        }
                                        Text { text: detail; color: Theme.muted; font.family: Theme.font; font.pixelSize: 13 }
                                    }
                                }
                                Row {
                                    anchors.right: parent.right
                                    anchors.verticalCenter: parent.verticalCenter
                                    spacing: 18
                                    Text {
                                        anchors.verticalCenter: parent.verticalCenter
                                        text: status === "staged" ? "Ready at restart"
                                            : status === "waiting" ? "Waiting"
                                            : status === "running" ? percent + "%"
                                            : version
                                        color: status === "staged" ? Theme.warn : status !== "" ? Theme.accentText : Theme.meta
                                        font.family: Theme.font; font.pixelSize: 12; font.weight: status !== "" ? Font.Medium : Font.Normal
                                    }
                                    Text {
                                        width: 64
                                        horizontalAlignment: Text.AlignRight
                                        anchors.verticalCenter: parent.verticalCenter
                                        text: Theme.size(size)
                                        color: Theme.meta; font.family: Theme.font; font.pixelSize: 12
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
