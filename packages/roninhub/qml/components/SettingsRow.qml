import QtQuick
import RoninHub

// One row of a settings frame: an optional app icon, a title, a line under it, and the control on
// the right (its children). Rows after the first get a divider on top.
Item {
    id: root
    property string title
    property string subtitle
    property bool first: false
    property string iconSource
    property string appId
    property bool showIcon: false
    default property alias trailing: slot.data
    width: parent ? parent.width : 0
    implicitHeight: Math.max(60, texts.implicitHeight + 26)

    Rectangle { visible: !root.first; width: parent.width; height: 1; color: Theme.line }
    AppIcon {
        id: icon
        visible: root.showIcon
        x: 16
        size: 36
        anchors.verticalCenter: parent.verticalCenter
        source: root.iconSource
        name: root.title
        appId: root.appId
    }
    Column {
        id: texts
        x: root.showIcon ? 66 : 16
        anchors.verticalCenter: parent.verticalCenter
        width: parent.width - x - 16 - (slot.width > 0 ? slot.width + 16 : 0)
        spacing: 2
        Text {
            textFormat: Text.PlainText
            width: parent.width
            text: root.title
            elide: Text.ElideRight
            color: Theme.text
            font.family: Theme.font
            font.pixelSize: 14
            font.weight: Font.DemiBold
        }
        Text {
            textFormat: Text.PlainText
            visible: root.subtitle !== ""
            width: parent.width
            text: root.subtitle
            wrapMode: Text.WordWrap  // never under the control on the right
            color: Theme.muted
            font.family: Theme.font
            font.pixelSize: 13
        }
    }
    Item {
        id: slot
        anchors.right: parent.right
        anchors.rightMargin: 16
        anchors.verticalCenter: parent.verticalCenter
        width: childrenRect.width
        height: childrenRect.height
    }
}
