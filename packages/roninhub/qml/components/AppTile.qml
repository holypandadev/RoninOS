import QtQuick
import RoninHub
import RoninHub.Core

// An app in a grid: icon, name, summary, and its install state. Installing is on its page.
Rectangle {
    id: root
    objectName: "appTile"
    property string appId
    property string name
    property string summary
    property string icon
    property bool installed
    property string status
    property int percent
    signal openApp(string appId)
    color: area.containsMouse ? Theme.cardHover : Theme.card
    border.color: Theme.line
    radius: Theme.radius
    Behavior on color { ColorAnimation { duration: 120 } }

    MouseArea {
        id: area
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onClicked: root.openApp(root.appId)
    }
    Row {
        x: 16
        anchors.verticalCenter: parent.verticalCenter
        width: parent.width - 32
        spacing: 14
        AppIcon { id: ic; appId: root.appId; name: root.name; source: root.icon; size: 56; anchors.verticalCenter: parent.verticalCenter }
        Column {
            width: parent.width - ic.width - 14
            anchors.verticalCenter: parent.verticalCenter
            spacing: 3
            Text {
                textFormat: Text.PlainText
                width: parent.width - (badge.visible ? badge.width + 8 : 0)
                text: root.name
                elide: Text.ElideRight
                color: Theme.text
                font.family: Theme.font
                font.pixelSize: 15
                font.weight: Font.DemiBold
            }
            Text {
                textFormat: Text.PlainText
                width: parent.width
                text: root.summary
                elide: Text.ElideRight
                color: Theme.muted
                font.family: Theme.font
                font.pixelSize: 13
            }
        }
    }
    // Install state, small, in the top-right corner.
    Item {
        id: badge
        visible: root.installed || root.status !== ""
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.rightMargin: 12
        anchors.topMargin: 10
        width: childrenRect.width
        height: 16
        Row {
            visible: root.installed && root.status === ""
            spacing: 4
            Icon { name: "check"; size: 12; color: Theme.ok; anchors.verticalCenter: parent.verticalCenter }
            Text { textFormat: Text.PlainText; text: "Installed"; color: Theme.ok; font.family: Theme.font; font.pixelSize: 11; font.weight: Font.DemiBold }
        }
        Text {
            textFormat: Text.PlainText
            visible: root.status !== ""
            text: root.status === "waiting" ? "Waiting" : root.percent + "%"
            color: Theme.accentText
            font.family: Theme.font
            font.pixelSize: 11
            font.weight: Font.DemiBold
        }
    }
}
