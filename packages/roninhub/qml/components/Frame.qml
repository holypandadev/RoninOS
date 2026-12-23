import QtQuick
import RoninHub

// A section: a tray with its title, a note and maybe a control on the right, and a panel inside it.
// The panel is as tall as its first child (a Column or a fixed-height Item), or as the frame when
// the frame gets a height: then `fills` is on, and what is inside takes the panel's size.
Rectangle {
    id: root
    property string title
    property string note
    property int padding: 0
    property bool fills: false
    default property alias content: inner.data
    property alias trailing: slot.data
    readonly property real headHeight: title === "" ? 0 : Math.max(texts.implicitHeight, slot.height) + 20
    color: Theme.card
    border.color: Theme.line
    radius: Theme.radius
    implicitHeight: headHeight + 12 + 2 * padding + (!fills && inner.children.length ? inner.children[0].height : 0)

    Column {
        id: texts
        visible: root.title !== ""
        x: 19
        y: 5 + (root.headHeight - height) / 2
        width: root.width - 2 * x - (slot.width > 0 ? slot.width + 12 : 0)
        spacing: 1
        SectionTitle { width: parent.width; elide: Text.ElideRight; text: root.title }
        Text {
            textFormat: Text.PlainText
            visible: root.note !== ""
            width: parent.width
            wrapMode: Text.WordWrap
            text: root.note
            color: Theme.muted
            font.family: Theme.font
            font.pixelSize: 13
        }
    }
    Item {
        id: slot
        visible: root.title !== ""
        anchors.right: parent.right
        anchors.rightMargin: 13
        y: 5 + (root.headHeight - height) / 2
        width: childrenRect.width
        height: childrenRect.height
    }
    Rectangle {
        x: 5
        y: 5 + root.headHeight
        width: root.width - 10
        height: root.height - y - 5
        radius: Theme.innerRadius
        color: Theme.inner
        border.color: Theme.line
        Item {
            id: inner
            anchors.fill: parent
            anchors.margins: 1 + root.padding
        }
    }
}
