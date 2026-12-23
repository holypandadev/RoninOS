import QtQuick
import RoninHub

// A line to paste somewhere else, with a button that copies it.
Rectangle {
    id: root
    property string line: ""
    implicitHeight: Math.max(40, shown.height + 16)
    radius: 8
    color: Theme.hover
    border { width: 1; color: Theme.line }
    TextEdit {
        id: shown
        objectName: "copyText"
        textFormat: TextEdit.PlainText
        anchors { left: parent.left; right: button.left; verticalCenter: parent.verticalCenter; leftMargin: 12; rightMargin: 8 }
        text: root.line
        readOnly: true
        selectByMouse: true
        wrapMode: TextEdit.WrapAnywhere
        color: Theme.text; font.family: "monospace"; font.pixelSize: 12
    }
    PillButton {
        id: button
        objectName: "copyButton"
        anchors { right: parent.right; rightMargin: 4; verticalCenter: parent.verticalCenter }
        small: true
        kind: "ghost"
        text: done.running ? "Copied" : "Copy"
        Accessible.name: "Copy " + root.line
        onClicked: { shown.selectAll(); shown.copy(); shown.deselect(); done.restart() }
        Timer { id: done; interval: 2000 }
    }
}
