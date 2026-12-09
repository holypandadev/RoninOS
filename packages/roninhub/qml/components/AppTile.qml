import QtQuick
import RoninHub
import RoninHub.Core

// An app in a grid: icon, name, summary, and its install state.
Rectangle {
    id: root
    property string appId
    property string name
    property string summary
    property string icon
    property bool installed
    property string status
    property int percent
    signal openApp(string appId)
    color: area.containsMouse ? "#1b1b1b" : Theme.card
    border.color: Theme.line
    radius: 14
    Behavior on color { ColorAnimation { duration: 120 } }

    MouseArea {
        id: area
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onClicked: root.openApp(root.appId)
    }
    Row {
        x: 14; y: 14
        width: parent.width - 28
        spacing: 12
        AppIcon { id: ic; appId: root.appId; name: root.name; source: root.icon; size: 40 }
        Column {
            width: parent.width - ic.width - 12
            spacing: 2
            Text {
                width: parent.width
                text: root.name
                elide: Text.ElideRight
                color: Theme.text
                font.family: Theme.font
                font.pixelSize: 14
                font.weight: Font.DemiBold
            }
            Text {
                width: parent.width
                text: root.summary
                elide: Text.ElideRight
                color: Theme.muted
                font.family: Theme.font
                font.pixelSize: 12
            }
        }
    }
    Item {
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.margins: 14
        width: childrenRect.width
        height: 34
        PillButton {
            visible: !root.installed && root.status === ""
            small: true
            text: "Install"
            onClicked: Hub.install(root.appId, Hub.app(root.appId).preferredKind)
        }
        Row {
            visible: root.installed && root.status === ""
            spacing: 5
            anchors.verticalCenter: parent.verticalCenter
            Icon { name: "check"; size: 14; color: Theme.ok; anchors.verticalCenter: parent.verticalCenter }
            Text { text: "Installed"; color: Theme.ok; font.family: Theme.font; font.pixelSize: 13; font.weight: Font.Medium }
        }
        Text {
            visible: root.status !== ""
            anchors.verticalCenter: parent.verticalCenter
            text: root.status === "waiting" ? "Waiting" : root.percent + "%"
            color: Theme.accentText
            font.family: Theme.font
            font.pixelSize: 13
            font.weight: Font.Medium
        }
    }
}
