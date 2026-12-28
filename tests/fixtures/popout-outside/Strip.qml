import QtQuick
import qs.Common

// A bar or a dock: a button that does something, one that opens a panel, one that can be dragged, and nothing in the rest
Item {
    id: strip

    property string screenName: ""
    property var panel: null
    property var done: []

    width: 400
    height: 40

    Loader {
        z: item?.z ?? 0
        anchors.fill: parent
        Component.onCompleted: setSource("../qs/Widgets/PanelDismisser.qml", { screenName: strip.screenName })
    }

    MouseArea {
        width: 40
        height: 40
        acceptedButtons: Qt.AllButtons
        onClicked: mouse => strip.done = strip.done.concat([mouse.button])
    }
    MouseArea {
        x: 100
        width: 40
        height: 40
        onClicked: PopoutManager.requestPopout(strip.panel, undefined, "button")
    }
    MouseArea {
        x: 200
        width: 40
        height: 40
        preventStealing: true
        onPositionChanged: mouse => {
            if (pressed && mouse.x > 60)
                strip.done = ["dragged"];
        }
    }
}
