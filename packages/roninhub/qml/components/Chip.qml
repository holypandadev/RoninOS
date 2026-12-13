import QtQuick
import RoninHub

// A small label: outline by default, filled when a fill colour is given.
Rectangle {
    id: root
    property string text
    property color textColor: Theme.text
    property color fill: "transparent"
    property string iconName: ""
    implicitWidth: row.implicitWidth + 18
    implicitHeight: 24
    radius: 12
    color: fill
    border.width: 1
    border.color: fill === Qt.color("transparent") ? Theme.line2 : "transparent"
    Row {
        id: row
        anchors.centerIn: parent
        spacing: 5
        Icon {
            visible: root.iconName !== ""
            name: root.iconName
            size: 13
            color: root.textColor
            anchors.verticalCenter: parent.verticalCenter
        }
        Text {
            textFormat: Text.PlainText
            text: root.text
            color: root.textColor
            font.family: Theme.font
            font.pixelSize: 12
            font.weight: Font.Medium
            anchors.verticalCenter: parent.verticalCenter
        }
    }
}
