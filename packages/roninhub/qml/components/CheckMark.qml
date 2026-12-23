import QtQuick
import QtQuick.Controls.Basic
import RoninHub

// A checkbox: red with a tick when checked. The owner sets `checked`; clicking only says so.
AbstractButton {
    id: control
    implicitWidth: 20
    implicitHeight: 20
    hoverEnabled: true
    focusPolicy: Qt.StrongFocus
    Accessible.role: Accessible.CheckBox
    Accessible.checkable: true
    Accessible.checked: checked
    background: Rectangle {
        radius: 6
        color: control.checked ? Theme.accent : (control.hovered ? Theme.hover : "transparent")
        border.width: control.visualFocus ? 2 : control.checked ? 0 : 1.5
        border.color: control.visualFocus ? Theme.accentText : Theme.muted
        opacity: control.enabled ? 1 : 0.5
    }
    contentItem: Item {
        Icon {
            anchors.centerIn: parent
            visible: control.checked
            name: "check"
            size: 14
            strokeWidth: 2.4
            color: Theme.textOnAccent
        }
    }
}
