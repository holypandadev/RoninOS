import QtQuick
import RoninHub
import RoninHub.Core

// An app in Discover's list: icon, name, summary, and Install or Open. The rest of the row opens its page.
Item {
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

    Rectangle {
        anchors.fill: parent
        anchors.margins: 4
        radius: 9
        color: area.containsMouse ? Theme.rowHover : "transparent"
        Behavior on color { enabled: Theme.motion; ColorAnimation { duration: 120 } }
    }
    MouseArea {
        id: area
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onClicked: root.openApp(root.appId)
    }
    AppIcon { id: ic; x: 14; appId: root.appId; name: root.name; source: root.icon; size: 42; anchors.verticalCenter: parent.verticalCenter }
    Column {
        anchors.left: ic.right
        anchors.leftMargin: 14
        anchors.right: button.left
        anchors.rightMargin: 14
        anchors.verticalCenter: parent.verticalCenter
        spacing: 2
        Text {
            textFormat: Text.PlainText
            width: parent.width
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
    AppButton {
        id: button
        objectName: "tileButton"
        anchors.right: parent.right
        anchors.rightMargin: 14
        anchors.verticalCenter: parent.verticalCenter
        appId: root.appId
        installed: root.installed
        status: root.status
        percent: root.percent
    }
}
