import QtQuick
import RoninHub
import RoninHub.Core

// Discover's big banner: one featured app at a time, with its first screenshot (or its icon),
// Install or Open, and Details. The dots switch apps; it moves on by itself every 8 seconds.
Rectangle {
    id: root
    property var appIds: []
    property int current: 0
    readonly property int count: appIds.length
    readonly property string appId: appIds[Math.min(current, count - 1)] || ""
    readonly property var info: Hub.revision, appId ? Hub.app(appId) : ({})
    readonly property var shot: (info.screenshots || []).length ? info.screenshots[0] : null
    signal openApp(string appId)

    height: 246
    radius: Theme.radius
    color: Theme.card
    border.color: Theme.line
    onCountChanged: if (current >= count) current = 0

    Timer {
        interval: 8000
        repeat: true
        running: root.visible && root.count > 1 && !area.containsMouse
        onTriggered: root.current = (root.current + 1) % root.count
    }
    MouseArea { id: area; anchors.fill: parent; hoverEnabled: true; acceptedButtons: Qt.NoButton }

    Rectangle {
        anchors.fill: parent
        anchors.margins: 5
        radius: Theme.innerRadius
        color: Theme.inner
        border.color: Theme.line
    }
    // Right side: the screenshot, or the icon when there is none.
    Item {
        visible: root.shot !== null
        x: parent.width * 0.5
        y: 18
        width: parent.width - x - 18
        height: parent.height - 36
        Image {
            id: shotImage
            objectName: "heroShot"
            visible: root.shot !== null
            anchors.fill: parent
            source: root.shot ? root.shot.large : ""
            fillMode: Image.PreserveAspectCrop
            horizontalAlignment: Image.AlignLeft
            verticalAlignment: Image.AlignTop
            asynchronous: true
            mipmap: true
            onStatusChanged: if (status === Image.Ready) Hub.mark("hero: screenshot drawn")
        }
        Corners { radius: 9 }
        Rectangle { anchors.fill: parent; radius: 9; color: "transparent"; border.color: Theme.line2 }
    }
    AppIcon {
        objectName: "heroIcon"
        visible: root.shot === null
        x: parent.width * 0.68
        anchors.verticalCenter: parent.verticalCenter
        appId: root.appId; name: info.name || ""; source: info.icon || ""
        size: 130
    }

    Column {
        x: 34
        anchors.verticalCenter: parent.verticalCenter
        width: parent.width * 0.5 - 34 - 20
        spacing: 6
        Text {
            textFormat: Text.PlainText
            text: "Featured" + ((info.categories || []).length ? " in " + info.categories[0] : "")
            color: Theme.muted
            font.family: Theme.font; font.pixelSize: 13
        }
        Text {
            textFormat: Text.PlainText
            objectName: "heroName"
            width: parent.width
            text: info.name || ""
            elide: Text.ElideRight
            color: Theme.text
            font.family: Theme.font; font.pixelSize: 34; font.weight: Font.DemiBold; font.letterSpacing: -0.8
        }
        Text {
            textFormat: Text.PlainText
            width: parent.width
            text: info.summary || ""
            wrapMode: Text.WordWrap
            maximumLineCount: 2
            elide: Text.ElideRight
            color: Theme.muted
            font.family: Theme.font; font.pixelSize: 15
            lineHeight: 1.3
        }
        Item { width: 1; height: 6 }
        Row {
            spacing: 10
            AppButton {
                objectName: "heroInstall"
                width: 104
                appId: root.appId
                installed: (info.installedKind || "") !== ""
                status: info.status || ""
                percent: info.percent || 0
            }
            PillButton { small: true; text: "Details"; onClicked: root.openApp(root.appId) }
        }
    }

    Row {
        x: 34
        anchors.bottom: parent.bottom
        anchors.bottomMargin: 22
        spacing: 6
        visible: root.count > 1
        Repeater {
            model: root.count
            delegate: Rectangle {
                required property int index
                objectName: "heroDot" + index
                function choose() { root.current = index }
                width: index === root.current ? 22 : 8
                height: 8
                radius: 4
                color: index === root.current ? Theme.text : Theme.line2
                Behavior on width { enabled: Theme.motion; NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
                MouseArea { anchors.fill: parent; anchors.margins: -6; cursorShape: Qt.PointingHandCursor; onClicked: parent.choose() }
            }
        }
    }
}
