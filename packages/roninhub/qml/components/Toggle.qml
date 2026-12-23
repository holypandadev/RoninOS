import QtQuick
import QtQuick.Controls.Basic
import RoninHub

// An on/off switch: red when on. `checked` follows the setting; a click asks for the other
// value through switched(), and the setting's change moves the knob.
AbstractButton {
    id: control
    signal switched(bool on)
    implicitWidth: 42
    implicitHeight: 24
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
        color: control.checked ? Theme.accent : (control.hovered ? Theme.toggleOffHover : Theme.toggleOff)
        border.width: control.visualFocus ? 2 : 0
        border.color: Theme.accentText
        Behavior on color { enabled: Theme.motion; ColorAnimation { duration: 180 } }
        Rectangle {
            width: control.down && Theme.motion ? 22 : 18; height: 18; radius: 9
            y: 3
            x: control.checked ? parent.width - width - 3 : 3
            color: control.checked ? Theme.textOnAccent : Theme.knobOff
            Behavior on x { enabled: Theme.motion; NumberAnimation { duration: 280; easing.type: Easing.OutBack; easing.overshoot: 1.2 } }
            Behavior on width { enabled: Theme.motion; NumberAnimation { duration: 120 } }
        }
    }
}
