import QtQuick
import RoninHub

// The mark behind the chosen one of a group: it slides to `target` when the choice changes, and
// follows it at once when the window changes size.
Rectangle {
    id: root
    property Item target: null
    property Item at: null
    property bool sliding: false
    visible: at !== null
    x: at ? at.x : 0
    y: at ? at.y : 0
    width: at ? at.width : 0
    height: at ? at.height : 0
    onTargetChanged: {
        sliding = Theme.motion && at !== null && target !== null
        settle.restart()
        at = target
    }
    Timer { id: settle; interval: 340; onTriggered: root.sliding = false }
    Behavior on x { enabled: root.sliding; NumberAnimation { duration: 320; easing.type: Easing.OutQuint } }
    Behavior on y { enabled: root.sliding; NumberAnimation { duration: 320; easing.type: Easing.OutQuint } }
    Behavior on width { enabled: root.sliding; NumberAnimation { duration: 320; easing.type: Easing.OutQuint } }
}
