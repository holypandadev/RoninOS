import QtQuick
import QtQuick.Controls.Basic
import RoninHub

// RoninHub's button: a pill, "primary" (red), "secondary" or "ghost".
Button {
    id: control
    property string kind: "secondary"
    property bool small: false
    property string iconName: ""
    implicitHeight: small ? 34 : 40
    leftPadding: small ? 14 : 18
    rightPadding: leftPadding
    font.family: Theme.font
    font.pixelSize: small ? 13 : 14
    font.weight: Font.Medium
    hoverEnabled: true
    Accessible.name: text

    contentItem: Item {
        implicitWidth: row.implicitWidth
        implicitHeight: row.implicitHeight
        Row {
            id: row
            anchors.centerIn: parent
            spacing: 7
            Icon {
                visible: control.iconName !== ""
                name: control.iconName
                size: 16
                color: label.color
                anchors.verticalCenter: parent.verticalCenter
            }
            Text {
                textFormat: Text.PlainText
                id: label
                objectName: "pillLabel"
                text: control.text
                font: control.font
                color: !control.enabled ? Theme.meta : control.kind === "primary" ? Theme.textOnAccent : Theme.text
                anchors.verticalCenter: parent.verticalCenter
            }
        }
    }
    background: Rectangle {
        radius: height / 2
        // disabled: a plain surface under the muted label, never a faded colour (audit 20 Dec: "Opening..."
        // on a faded red was 1.8:1 in light mode)
        color: !control.enabled ? (control.kind === "ghost" ? "transparent" : Theme.inner)
             : control.kind === "primary" ? (control.down ? Theme.accentDown : Theme.accent)
             : control.kind === "ghost" ? (control.hovered ? Theme.hover : "transparent")
             : (control.hovered ? Theme.buttonHover : Theme.hover)
        border.width: 1
        border.color: control.kind === "primary" && control.enabled ? Theme.accent : Theme.line2
        Behavior on color { ColorAnimation { duration: 120 } }
    }
}
