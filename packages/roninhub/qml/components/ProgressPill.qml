import QtQuick
import RoninHub

// The install button while its job runs: a pill that fills with progress.
Rectangle {
    id: root
    property int percent: 0
    property string text
    implicitWidth: 220
    implicitHeight: 40
    radius: height / 2
    color: Theme.hover
    border.color: Theme.line2
    clip: true
    Rectangle {
        objectName: "progressFill"
        // nothing yet (waiting behind another job): no fill at all
        width: root.percent > 0 ? parent.width * Math.max(0.04, root.percent / 100) : 0
        visible: root.percent > 0
        height: parent.height
        radius: parent.radius
        color: Theme.accent
        Behavior on width { NumberAnimation { duration: 200 } }
    }
    Text {
        textFormat: Text.PlainText
        anchors.centerIn: parent
        text: root.text
        color: Theme.textOnAccent
        font.family: Theme.font
        font.pixelSize: 14
        font.weight: Font.Medium
    }
}
