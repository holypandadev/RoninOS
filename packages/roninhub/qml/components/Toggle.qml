import QtQuick
import QtQuick.Controls.Basic
import RoninHub

// An on/off switch: red when on. `checked` follows the setting; a click asks for the other
// value through switched(), and the setting's change moves the knob.
AbstractButton {
    id: control
    signal switched(bool on)
    implicitWidth: 44
    implicitHeight: 26
    padding: 0
    opacity: enabled ? 1 : 0.4
    hoverEnabled: true
    focusPolicy: Qt.StrongFocus
    Accessible.role: Accessible.CheckBox
    onClicked: switched(!checked)
    Keys.onSpacePressed: switched(!checked)
    contentItem: Item {}
    background: Rectangle {
        radius: height / 2
        color: control.checked ? (control.down ? "#c50f16" : Theme.accent) : (control.hovered ? "#3a3a3a" : "#2f2f2f")
        border.width: control.visualFocus ? 2 : 0
        border.color: Theme.accentText
        Behavior on color { ColorAnimation { duration: 120 } }
        Rectangle {
            width: 20; height: 20; radius: 10
            y: 3
            x: control.checked ? parent.width - width - 3 : 3
            color: control.checked ? "#ffffff" : "#cfcfcf"
            Behavior on x { NumberAnimation { duration: 120; easing.type: Easing.OutCubic } }
        }
    }
}
