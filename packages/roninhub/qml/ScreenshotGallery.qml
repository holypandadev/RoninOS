import QtQuick
import RoninHub

// An app's screenshots: a big view, arrows, and a row of thumbnails that pick what it shows.
Column {
    id: root
    objectName: "screenshotGallery"
    property string appId
    property var shots: []
    // What is on show: `shots` is a new array each time anything about the app changes (a job's
    // progress), so it is taken only when the pictures differ.
    property var list: []
    property int current: 0
    readonly property var shot: list[current] || null
    visible: list.length > 0
    spacing: 12
    onAppIdChanged: current = 0
    onShotsChanged: {
        if (JSON.stringify(shots) === JSON.stringify(list))
            return
        const chosen = shot ? shot.large : ""
        list = shots
        current = Math.max(0, list.findIndex(s => s.large === chosen))
    }

    function go(step) {
        if (list.length)
            current = (current + step + list.length) % list.length
    }

    Rectangle {
        id: stageFrame
        width: parent.width
        height: Math.min(480, Math.round(width * 9 / 16))
        radius: Theme.radius
        color: Theme.shotBg
        border.color: Theme.line
        border.width: 1

        Image {
            id: stage
            objectName: "screenshotStage"
            anchors.fill: parent
            anchors.margins: 1
            source: root.shot ? root.shot.large : ""
            fillMode: Image.PreserveAspectFit
            asynchronous: true
            smooth: true
            mipmap: true
        }
        Text {
            textFormat: Text.PlainText
            anchors.centerIn: parent
            visible: stage.status !== Image.Ready
            text: stage.status === Image.Error ? "This screenshot can't be shown right now." : "Loading screenshot..."
            color: Theme.meta; font.family: Theme.font; font.pixelSize: 13
        }
        Repeater {
            model: root.list.length > 1 ? [-1, 1] : []
            delegate: Rectangle {
                required property int modelData
                width: 40; height: 40; radius: 20
                anchors.verticalCenter: parent.verticalCenter
                x: modelData < 0 ? 14 : stageFrame.width - width - 14
                color: arrowArea.containsMouse ? Theme.viewerButtonHover : Theme.viewerButton
                border.color: Theme.viewerLine
                Text {
                    textFormat: Text.PlainText
                    anchors.centerIn: parent
                    anchors.verticalCenterOffset: -2
                    text: modelData < 0 ? "‹" : "›"
                    color: Theme.viewerText; font.family: Theme.font; font.pixelSize: 24
                }
                MouseArea {
                    id: arrowArea
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.go(modelData)
                }
            }
        }
        Rectangle {
            visible: root.list.length > 1
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            anchors.margins: 14
            width: countText.implicitWidth + 20
            height: 24
            radius: 12
            color: Theme.viewerButton
            Text {
                textFormat: Text.PlainText
                id: countText
                anchors.centerIn: parent
                text: (root.current + 1) + " / " + root.list.length
                color: Theme.viewerText; font.family: Theme.font; font.pixelSize: 12; font.weight: Font.DemiBold
            }
        }
    }

    Text {
        textFormat: Text.PlainText
        width: parent.width
        visible: text !== ""
        text: root.shot ? (root.shot.caption || "") : ""
        elide: Text.ElideRight
        color: Theme.muted; font.family: Theme.font; font.pixelSize: 13
    }

    Flickable {
        width: parent.width
        height: 87
        visible: root.list.length > 1
        contentWidth: thumbs.width
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        flickableDirection: Flickable.HorizontalFlick
        Row {
            id: thumbs
            spacing: 10
            Repeater {
                model: root.list
                delegate: Rectangle {
                    id: thumb
                    required property var modelData
                    required property int index
                    readonly property url source: modelData.small
                    function choose() { root.current = index }
                    objectName: "screenshotThumb" + index
                    width: 152; height: 87
                    radius: 10
                    color: Theme.shotBg
                    border.width: 2
                    border.color: index === root.current ? Theme.accent : "transparent"
                    opacity: index === root.current || thumbArea.containsMouse ? 1 : 0.6
                    Image {
                        anchors.fill: parent
                        anchors.margins: 2
                        source: thumb.source
                        fillMode: Image.PreserveAspectCrop
                        asynchronous: true
                        smooth: true
                        mipmap: true
                    }
                    MouseArea {
                        id: thumbArea
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: thumb.choose()
                    }
                }
            }
        }
    }
}
