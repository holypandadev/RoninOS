import QtQuick
import RoninHub
import RoninHub.Core

// The app's icon, or a coloured tile with its first letter.
Item {
    id: root
    property string source
    property string name
    property string appId
    property real size: 44
    width: size
    height: size
    Rectangle {
        anchors.fill: parent
        visible: img.status !== Image.Ready
        radius: Math.round(root.size * 0.27)
        color: Theme.tileColor(root.appId)
        Text {
            textFormat: Text.PlainText
            anchors.centerIn: parent
            text: root.name.length ? root.name.charAt(0).toUpperCase() : ""
            color: Theme.textOnAccent
            font.family: Theme.font
            font.pixelSize: Math.round(root.size * 0.4)
            font.weight: Font.DemiBold
        }
    }
    Image {
        id: img
        anchors.fill: parent
        source: root.source ? "file://" + root.source : ""
        sourceSize.width: root.size * 2
        sourceSize.height: root.size * 2
        asynchronous: true
        fillMode: Image.PreserveAspectFit
        smooth: true
        onStatusChanged: if (status === Image.Ready) Hub.mark("icon: drawn")
    }
}
