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

    Card {
        anchors.top: top.bottom
        anchors.topMargin: 14
        anchors.bottom: parent.bottom
        width: parent.width - 14
        Text {
            visible: Hub.updateCount === 0
            anchors.centerIn: parent
            text: Hub.updatesState === "checking" ? "Checking..." : "No updates right now."
            color: Theme.muted; font.family: Theme.font; font.pixelSize: 14
        }
        ListView {
            id: list
            objectName: "updatesList"
            anchors.fill: parent
            clip: true
            boundsBehavior: Flickable.StopAtBounds
            model: Hub.updates
            ScrollBar.vertical: ScrollBar {}
            delegate: Item {
                required property int index
                required property string appId
                required property string name
                required property string icon
                required property string detail
                required property double size
                required property string status
                required property int percent
                width: list.width
                height: 64
                Rectangle { visible: index > 0; width: parent.width; height: 1; color: Theme.line }
                Row {
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 14
                    Item {
                        width: 40; height: 40
                        anchors.verticalCenter: parent.verticalCenter
                        Rectangle {
                            visible: appId === "system"
                            anchors.fill: parent; radius: 11; color: Theme.inner; border.color: Theme.line2
                            Logo { anchors.centerIn: parent; size: 22 }
                        }
                        AppIcon { visible: appId !== "system"; appId: parent.parent.parent.appId; name: parent.parent.parent.name; source: parent.parent.parent.icon; size: 40 }
                    }
                    Column {
                        anchors.verticalCenter: parent.verticalCenter
                        Text { text: name; color: Theme.text; font.family: Theme.font; font.pixelSize: 14; font.weight: Font.DemiBold }
                        Text { text: detail + (size > 0 ? " · " + Theme.size(size) : ""); color: Theme.muted; font.family: Theme.font; font.pixelSize: 12 }
                    }
                }
                Text {
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    text: status === "staged" ? "Ready at restart"
                        : status === "waiting" ? "Waiting"
                        : status === "running" ? percent + "%"
                        : ""
                    color: status === "staged" ? Theme.warn : Theme.accentText
                    font.family: Theme.font; font.pixelSize: 13; font.weight: Font.Medium
                }
            }
        }
    }
}
