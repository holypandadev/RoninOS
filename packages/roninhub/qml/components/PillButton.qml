import QtQuick
import QtQuick.Controls.Basic
import RoninHub

// RoninHub's button: "primary" (white on dark, black on light), "secondary" or "ghost". It gives a
// little under the pointer.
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
    font.weight: Font.DemiBold
    hoverEnabled: true
    Accessible.name: text
    scale: down && Theme.motion ? 0.96 : 1
    Behavior on scale { enabled: Theme.motion; NumberAnimation { duration: 120; easing.type: Easing.OutCubic } }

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
                color: !control.enabled ? Theme.meta
                     : control.kind === "primary" ? Theme.textOnMain
                     : control.kind === "ghost" && !control.hovered ? Theme.muted : Theme.text
                anchors.verticalCenter: parent.verticalCenter
            }
        }
    }
    background: Rectangle {
        radius: Theme.controlRadius
        // disabled: a plain surface under the muted label, never a faded colour (audit 20 Dec: "Opening..."
        // on a faded red was 1.8:1 in light mode)
        color: !control.enabled ? (control.kind === "ghost" ? "transparent" : Theme.control)
             : control.kind === "primary" ? (control.hovered ? Theme.mainHover : Theme.main)
             : control.kind === "ghost" ? (control.hovered ? Theme.hover : "transparent")
             : (control.hovered ? Theme.controlHover : Theme.control)
        border.width: control.visualFocus ? 2 : 0
        border.color: control.kind === "primary" ? Theme.accent : Theme.accentText
        Behavior on color { enabled: Theme.motion; ColorAnimation { duration: 120 } }
    }
}
