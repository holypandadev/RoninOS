import QtQuick
import RoninHub

// Page title, subtitle, optional back button and actions on the right.
Item {
    id: root
    property string title
    property string subtitle
    property bool back: false
    default property alias actions: actionRow.data
    signal backClicked()
    implicitHeight: 48
    Row {
        spacing: 14
        anchors.verticalCenter: parent.verticalCenter
        Rectangle {
            visible: root.back
            width: 34; height: 34; radius: 17
            color: backArea.containsMouse ? Theme.hover : "transparent"
            border.color: Theme.line2
            anchors.verticalCenter: parent.verticalCenter
            Icon { anchors.centerIn: parent; name: "back"; size: 16 }
            MouseArea {
                id: backArea
                objectName: "backButton"
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: root.backClicked()
            }
            Accessible.role: Accessible.Button
            Accessible.name: "Back"
        }
        Column {
            spacing: 2
            Text {
                textFormat: Text.PlainText
                text: root.title
                color: Theme.text
                font.family: Theme.font
                font.pixelSize: 22
                font.weight: Font.DemiBold
            }
            Text {
                textFormat: Text.PlainText
                text: root.subtitle
                visible: text.length > 0
                color: Theme.muted
                font.family: Theme.font
                font.pixelSize: 13
            }
        }
    }
    Row {
        id: actionRow
        spacing: 8
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
    }
}
