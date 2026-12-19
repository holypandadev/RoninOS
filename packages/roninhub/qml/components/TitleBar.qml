import QtQuick
import QtQuick.Controls.Basic
import RoninHub

// RoninHub's own title bar, as in Discord: the window's top strip drags the window,
// a double click maximizes it, and minimize, maximize and close sit at the top right.
Item {
    id: root
    objectName: "titleBar"
    required property Window window
    readonly property bool maximized: window.visibility === Window.Maximized
    anchors.left: parent.left
    anchors.right: parent.right
    anchors.top: parent.top
    height: 36

    function toggleMaximized() {
        if (maximized)
            window.showNormal()
        else
            window.showMaximized()
    }

    DragHandler {
        target: null
        onActiveChanged: if (active) root.window.startSystemMove()
    }
    TapHandler {
        onDoubleTapped: root.toggleMaximized()
    }

    component WindowButton: AbstractButton {
        id: b
        property string iconName
        property bool danger: false
        width: 46
        height: root.height
        hoverEnabled: true
        Accessible.name: text
        background: Rectangle {
            color: b.danger && b.hovered ? Theme.accent : b.pressed ? Theme.line2 : b.hovered ? Theme.hover : "transparent"
        }
        contentItem: Item {
            Icon {
                anchors.centerIn: parent
                name: b.iconName
                size: 16
                color: b.danger && b.hovered ? Theme.textOnAccent : b.hovered ? Theme.text : Theme.muted
            }
        }
    }

    Row {
        anchors.right: parent.right
        anchors.top: parent.top
        WindowButton {
            objectName: "windowMinimize"
            text: "Minimize"
            iconName: "win-minimize"
            onClicked: root.window.showMinimized()
        }
        WindowButton {
            objectName: "windowMaximize"
            text: root.maximized ? "Restore" : "Maximize"
            iconName: root.maximized ? "win-restore" : "win-maximize"
            onClicked: root.toggleMaximized()
        }
        WindowButton {
            objectName: "windowClose"
            text: "Close"
            iconName: "win-close"
            danger: true
            onClicked: root.window.close()
        }
    }
}
