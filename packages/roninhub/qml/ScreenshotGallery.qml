import QtQuick
import QtQuick.Controls.Basic
import RoninHub

// An app's screenshots, loose on the page: no frame, one height, each as wide as its picture, so nothing
// fills in around them. A click shows one large over the window.
Item {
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
    implicitHeight: strip.height
    onAppIdChanged: { viewer.close(); current = 0; slide.stop(); strip.contentX = 0 }
    onVisibleChanged: if (!visible) viewer.close()   // another page: it isn't left over that one
    onShotsChanged: {
        if (JSON.stringify(shots) === JSON.stringify(list))
            return
        const chosen = shot ? shot.large : ""
        list = shots
        current = Math.max(0, list.findIndex(s => s.large === chosen))
        if (!list.length)
            viewer.close()
    }

    function go(step) {
        if (list.length)
            current = (current + step + list.length) % list.length
    }

    component Arrow: AbstractButton {
        id: arrow
        property bool forward: true
        width: 40; height: 40
        hoverEnabled: true
        Accessible.name: forward ? "Next screenshot" : "Previous screenshot"
        background: Rectangle {
            radius: 20
            color: arrow.hovered ? Theme.viewerButtonHover : Theme.viewerButton
            border.width: arrow.visualFocus ? 2 : 1
            border.color: arrow.visualFocus ? Theme.accent : Theme.viewerLine
        }
        contentItem: Item {
            Text {
                textFormat: Text.PlainText
                anchors.centerIn: parent
                anchors.verticalCenterOffset: -2
                text: arrow.forward ? "›" : "‹"
                color: Theme.viewerText; font.family: Theme.font; font.pixelSize: 24
            }
        }
        HoverHandler { cursorShape: Qt.PointingHandCursor }
    }

    Item {
        width: parent.width
        height: strip.height

        Flickable {
            id: strip
            objectName: "screenshotStrip"
            width: parent.width
            height: Math.max(180, Math.min(340, Math.round(width * 0.36)))
            contentWidth: row.width
            contentHeight: height
            clip: true
            boundsBehavior: Flickable.StopAtBounds
            flickableDirection: Flickable.HorizontalFlick
            readonly property real end: Math.max(0, contentWidth - width)

            // to the next picture that isn't whole on that side
            function step(forward) {
                const from = slide.running ? slide.to : contentX
                let to = forward ? end : 0
                for (let i = 0; i < shotItems.count; ++i) {
                    const item = shotItems.itemAt(i)
                    if (forward && item.x + item.width > from + width + 1) {
                        to = item.x
                        break
                    }
                    if (!forward && item.x < from - 1)
                        to = item.x + item.width - width
                }
                // a picture as wide as the strip: always one step further
                if (forward && to <= from + 1)
                    to = from + width
                slide.stop()
                slide.to = Math.max(0, Math.min(end, to))
                slide.start()
            }
            // reached with Tab: brought into view
            function show(item) {
                const from = slide.running ? slide.to : contentX
                if (item.x < from || item.x + item.width > from + width) {
                    slide.stop()
                    slide.to = Math.max(0, Math.min(end, item.x < from ? item.x : item.x + item.width - width))
                    slide.start()
                }
            }
            NumberAnimation {
                id: slide
                target: strip
                property: "contentX"
                duration: Theme.motion ? 260 : 0
                easing.type: Easing.OutCubic
            }
            onMovementStarted: slide.stop()

            Row {
                id: row
                spacing: 14
                Repeater {
                    id: shotItems
                    model: root.list
                    delegate: AbstractButton {
                        id: tile
                        required property var modelData
                        required property int index
                        readonly property url source: modelData.large
                        readonly property bool ready: picture.status === Image.Ready && picture.implicitHeight > 0
                        readonly property real ratio: ready ? picture.implicitWidth / picture.implicitHeight : 16 / 9
                        function choose() { root.current = index; viewer.open() }
                        objectName: "screenshotThumb" + index
                        // one wider than the strip gets lower instead of being cut
                        width: Math.round(Math.min(strip.width, strip.height * ratio))
                        height: Math.round(width / ratio)
                        y: Math.round((strip.height - height) / 2)
                        hoverEnabled: true
                        Accessible.name: modelData.caption || "Screenshot " + (index + 1)
                        onClicked: choose()
                        onVisualFocusChanged: if (visualFocus) strip.show(tile)
                        HoverHandler { cursorShape: Qt.PointingHandCursor }
                        background: Rectangle {
                            visible: !tile.ready
                            radius: 12
                            color: Theme.control
                            Text {
                                textFormat: Text.PlainText
                                anchors.centerIn: parent
                                width: parent.width - 24
                                horizontalAlignment: Text.AlignHCenter
                                wrapMode: Text.WordWrap
                                text: picture.status === Image.Error ? "This screenshot can't be shown right now." : "Loading screenshot..."
                                color: Theme.muted; font.family: Theme.font; font.pixelSize: 13
                            }
                        }
                        contentItem: Item {
                            Image {
                                id: picture
                                anchors.fill: parent
                                source: tile.source
                                asynchronous: true
                                smooth: true
                                mipmap: true
                            }
                            Corners { visible: tile.ready; radius: 12; color: Theme.bg }
                            Rectangle {
                                anchors.fill: parent
                                radius: 12
                                visible: tile.visualFocus
                                color: "transparent"
                                border.width: 2
                                border.color: Theme.accent
                            }
                        }
                    }
                }
            }
        }
        Arrow {
            objectName: "screenshotsBack"
            forward: false
            visible: strip.contentX > 1
            x: 10
            anchors.verticalCenter: parent.verticalCenter
            onClicked: strip.step(false)
        }
        Arrow {
            objectName: "screenshotsForward"
            visible: strip.contentX < strip.end - 1
            x: parent.width - width - 10
            anchors.verticalCenter: parent.verticalCenter
            onClicked: strip.step(true)
        }
    }

    // One picture over the whole window. Left and Right change it; Esc or a click closes it.
    Popup {
        id: viewer
        objectName: "screenshotViewer"
        parent: Overlay.overlay
        width: parent ? parent.width : 0
        height: parent ? parent.height : 0
        padding: 0
        modal: true
        focus: true
        Overlay.modal: Rectangle { color: Theme.scrim }
        background: Item {}
        enter: Transition { enabled: Theme.motion; NumberAnimation { property: "opacity"; from: 0; to: 1; duration: 140; easing.type: Easing.OutCubic } }
        exit: Transition { enabled: Theme.motion; NumberAnimation { property: "opacity"; from: 1; to: 0; duration: 100 } }
        contentItem: Item {
            focus: true
            Keys.onLeftPressed: root.go(-1)
            Keys.onRightPressed: root.go(1)
            MouseArea { anchors.fill: parent; onClicked: viewer.close() }
            Image {
                id: stage
                objectName: "screenshotStage"
                // whole, and never larger than it is
                readonly property real fit: implicitWidth > 0 && implicitHeight > 0
                    ? Math.min(1, (parent.width - 136) / implicitWidth, (parent.height - 128) / implicitHeight) : 0
                width: Math.round(implicitWidth * fit)
                height: Math.round(implicitHeight * fit)
                anchors.centerIn: parent
                source: viewer.visible && root.shot ? root.shot.large : ""
                asynchronous: true
                smooth: true
                mipmap: true
            }
            Rectangle {
                anchors.horizontalCenter: parent.horizontalCenter
                y: Math.min(parent.height - height - 14, (parent.height + stage.height) / 2 + 14)
                width: Math.min(parent.width - 48, words.implicitWidth + 28)
                height: 34
                radius: 17
                visible: words.text !== ""
                color: Theme.viewerButton
                border.color: Theme.viewerLine
                Text {
                    id: words
                    textFormat: Text.PlainText
                    anchors.centerIn: parent
                    width: Math.min(implicitWidth, parent.width - 28)
                    elide: Text.ElideRight
                    text: stage.status === Image.Error ? "This screenshot can't be shown right now."
                        : [root.list.length > 1 ? (root.current + 1) + " / " + root.list.length : "", root.shot ? root.shot.caption || "" : ""].filter(t => t).join("  ·  ")
                    color: Theme.viewerText; font.family: Theme.font; font.pixelSize: 13
                }
            }
            Arrow { forward: false; visible: root.list.length > 1; x: 14; anchors.verticalCenter: parent.verticalCenter; focusPolicy: Qt.TabFocus; onClicked: root.go(-1) }
            Arrow { visible: root.list.length > 1; x: parent.width - width - 14; anchors.verticalCenter: parent.verticalCenter; focusPolicy: Qt.TabFocus; onClicked: root.go(1) }
        }
    }
}
