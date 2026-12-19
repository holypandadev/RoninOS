import QtQuick
import RoninHub
import RoninHub.Core

// Discover's big banner: one featured app at a time, with its first screenshot (or its icon),
// Install or Open, and Details. The dots switch apps; it moves on by itself every 8 seconds.
Rectangle {
    id: root
    property alias model: ids.model
    property int current: 0
    readonly property int count: ids.count
    readonly property string appId: count > 0 && ids.itemAt(Math.min(current, count - 1)) ? ids.itemAt(Math.min(current, count - 1)).appId : ""
    readonly property var info: Hub.revision, appId ? Hub.app(appId) : ({})
    readonly property var shot: (info.screenshots || []).length ? info.screenshots[0] : null
    signal openApp(string appId)

    height: 270
    radius: 20
    clip: true
    border.color: Theme.line
    gradient: Gradient {
        orientation: Gradient.Horizontal
        GradientStop { position: 0.0; color: Theme.heroFrom }
        GradientStop { position: 0.6; color: Theme.heroMid }
        GradientStop { position: 1.0; color: Theme.heroTo }
    }
    onCountChanged: if (current >= count) current = 0

    // The app ids in the model, read through delegates.
    Repeater {
        id: ids
        delegate: Item { required property string appId }
    }
    Timer {
        interval: 8000
        repeat: true
        running: root.visible && root.count > 1 && !area.containsMouse
        onTriggered: root.current = (root.current + 1) % root.count
    }
    MouseArea { id: area; anchors.fill: parent; hoverEnabled: true; acceptedButtons: Qt.NoButton }

    // Right side: the screenshot, cut off by the banner's edge, or the icon when there is none.
    Rectangle {
        visible: root.shot !== null
        x: parent.width * 0.56
        y: 34
        width: parent.width * 0.52
        height: width * 9 / 16
        radius: 12
        color: Theme.shotBg
        border.color: Theme.line2
        clip: true
        Image {
            id: shotImage
            objectName: "heroShot"
            visible: root.shot !== null
            anchors.fill: parent
            anchors.margins: 1
            source: root.shot ? root.shot.large : ""
            fillMode: Image.PreserveAspectCrop
            horizontalAlignment: Image.AlignLeft
            verticalAlignment: Image.AlignTop
            asynchronous: true
            mipmap: true
            onStatusChanged: if (status === Image.Ready) Hub.mark("hero: screenshot drawn")
        }
    }
    AppIcon {
        objectName: "heroIcon"
        visible: root.shot === null
        x: parent.width * 0.68
        anchors.verticalCenter: parent.verticalCenter
        appId: root.appId; name: info.name || ""; source: info.icon || ""
        size: 150
    }

    Column {
        x: 40
        anchors.verticalCenter: parent.verticalCenter
        width: parent.width * 0.5
        spacing: 10
        Text {
            textFormat: Text.PlainText
            text: "Featured" + ((info.categories || []).length ? " · " + info.categories[0] : "")
            color: Theme.accentText
            font.family: Theme.font; font.pixelSize: 12; font.weight: Font.Bold; font.capitalization: Font.AllUppercase; font.letterSpacing: 1
        }
        Text {
            textFormat: Text.PlainText
            objectName: "heroName"
            width: parent.width
            text: info.name || ""
            elide: Text.ElideRight
            color: Theme.text
            font.family: Theme.font; font.pixelSize: 38; font.weight: Font.Bold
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
            PillButton {
                objectName: "heroInstall"
                kind: info.installedKind ? "secondary" : "primary"
                width: Math.max(implicitWidth, 110)
                text: info.status === "waiting" ? "Waiting" : info.status === "running" ? (info.percent || 0) + "%" : info.installedKind ? (Hub.opening === root.appId ? "Opening…" : "Open") : "Install"
                enabled: !info.status && Hub.opening !== root.appId
                onClicked: info.installedKind ? Hub.open(root.appId, info.installedKind) : Hub.install(root.appId, info.preferredKind)
            }
            PillButton { text: "Details"; onClicked: root.openApp(root.appId) }
        }
    }

    Row {
        x: 40
        anchors.bottom: parent.bottom
        anchors.bottomMargin: 20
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
                Behavior on width { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
                MouseArea { anchors.fill: parent; anchors.margins: -6; cursorShape: Qt.PointingHandCursor; onClicked: parent.choose() }
            }
        }
    }
}
