import QtQuick
import RoninHub

// A button while its job runs: it fills with red as the job goes. Its text is white over the red.
Rectangle {
    id: root
    property int percent: 0
    property string text
    property int fontSize: 14
    implicitWidth: 220
    implicitHeight: 40
    radius: Theme.controlRadius
    color: Theme.control
    clip: true
    Accessible.role: Accessible.ProgressBar
    Accessible.name: text
    component Label: Text {
        textFormat: Text.PlainText
        width: root.width
        height: root.height
        horizontalAlignment: Text.AlignHCenter
        verticalAlignment: Text.AlignVCenter
        text: root.text
        font.family: Theme.font
        font.pixelSize: root.fontSize
        font.weight: Font.DemiBold
    }
    // a second click on the button it took the place of stays here, and doesn't open the app's page
    MouseArea { anchors.fill: parent }
    Label { color: Theme.text }
    Rectangle {
        objectName: "progressFill"
        // nothing yet (waiting behind another job): no fill at all
        width: root.percent > 0 ? parent.width * Math.max(0.04, Math.min(1, root.percent / 100)) : 0
        visible: root.percent > 0
        height: parent.height
        radius: Math.min(parent.radius, width / 2)
        color: Theme.accent
        clip: true
        Behavior on width { enabled: Theme.motion; NumberAnimation { duration: 200 } }
        Label { color: Theme.textOnAccent; Accessible.ignored: true }
    }
}
