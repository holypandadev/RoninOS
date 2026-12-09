import QtQuick
import RoninHub

// A rounded panel; children go in its content area.
Rectangle {
    id: root
    default property alias content: inner.data
    property int padding: 20
    color: Theme.card
    border.color: Theme.line
    border.width: 1
    radius: Theme.radius
    // Sized by its first child (a Column or a fixed-height Item); cards with lists get an explicit height.
    implicitHeight: (inner.children.length ? inner.children[0].height : 0) + 2 * padding
    Item {
        id: inner
        anchors.fill: parent
        anchors.margins: root.padding
    }
}
