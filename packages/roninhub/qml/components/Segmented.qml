import QtQuick
import QtQuick.Controls.Basic
import RoninHub

// One choice out of a few, in a strip: options are [{ key, label, visible }]. With `fill` it takes
// its whole width; when they don't all fit, it slides sideways.
Rectangle {
    id: root
    property var options: []
    property string current
    property string prefix      // each one's objectName: prefix + key
    property bool fill: false
    signal picked(string key)
    readonly property real natural: {
        let w = 0
        for (let i = 0; i < items.count; ++i) {
            const it = items.itemAt(i)
            w += it && it.visible ? it.implicitWidth : 0
        }
        return w
    }
    readonly property int count: options.filter(o => o.visible !== false).length
    readonly property real extra: fill && count > 0 ? Math.max(0, (width - 8 - natural) / count) : 0
    implicitWidth: natural + 8
    implicitHeight: fill ? 42 : 34
    radius: fill ? Theme.innerRadius : 10
    color: Theme.card
    border.color: Theme.line

    Flickable {
        id: view
        anchors.fill: parent
        anchors.margins: 4
        contentWidth: strip.width
        contentHeight: height
        interactive: contentWidth > width + 1
        flickableDirection: Flickable.HorizontalFlick
        boundsBehavior: Flickable.StopAtBounds
        clip: true
        function show(item) {
            if (item.x < contentX)
                contentX = Math.max(0, item.x - 24)
            else if (item.x + item.width > contentX + width)
                contentX = Math.min(contentWidth - width, item.x + item.width - width + 24)
        }
        Marker {
            id: mark
            radius: root.fill ? 8 : 7
            color: Theme.inner
            border.color: Theme.line2
        }
        Row {
            id: strip
            height: view.height
            Repeater {
                id: items
                model: root.options
                delegate: AbstractButton {
                    id: seg
                    required property var modelData
                    readonly property bool current: root.current === modelData.key
                    objectName: root.prefix + (modelData.name || modelData.key)
                    visible: modelData.visible !== false
                    implicitWidth: label.implicitWidth + 24
                    width: implicitWidth + root.extra
                    height: strip.height
                    hoverEnabled: true
                    focusPolicy: Qt.StrongFocus
                    Accessible.role: Accessible.RadioButton
                    Accessible.name: modelData.label
                    Accessible.checked: current
                    onClicked: root.picked(modelData.key)
                    onCurrentChanged: if (current) { mark.target = seg; view.show(seg) }
                    onActiveFocusChanged: if (activeFocus) view.show(seg)
                    Component.onCompleted: if (current) mark.target = seg
                    background: Rectangle {
                        color: "transparent"
                        radius: mark.radius
                        border.width: seg.visualFocus ? 2 : 0
                        border.color: Theme.accentText
                    }
                    contentItem: Item {
                        Text {
                            id: label
                            textFormat: Text.PlainText
                            anchors.centerIn: parent
                            text: seg.modelData.label
                            color: seg.current || seg.hovered ? Theme.text : Theme.muted
                            font.family: Theme.font
                            font.pixelSize: 13
                            font.weight: Font.Medium
                        }
                    }
                }
            }
        }
    }
}
