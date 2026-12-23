import QtQuick
import RoninHub
import RoninHub.Core

// The first time RoninHub opens (roninos-session opens it at the first login): the RoninOS logo, a welcome
// and one line on what RoninHub is for. Continue opens the normal hub and is remembered; closing the
// window instead shows this again next time.
Rectangle {
    id: root
    objectName: "welcomePage"
    color: Theme.bg

    // nothing behind it is reachable while it shows
    MouseArea { anchors.fill: parent; hoverEnabled: true; acceptedButtons: Qt.AllButtons; onWheel: (w) => w.accepted = true }

    Column {
        id: body
        anchors.centerIn: parent
        anchors.verticalCenterOffset: -12
        width: Math.min(520, root.width - 64)
        spacing: 0
        opacity: 0
        transform: Translate { id: rise; y: 12 }
        Component.onCompleted: if (Theme.motion) appear.start(); else { opacity = 1; rise.y = 0 }

        Logo {
            objectName: "welcomeLogo"
            size: 132
            anchors.horizontalCenter: parent.horizontalCenter
        }
        Item { width: 1; height: 28 }
        Text {
            textFormat: Text.PlainText
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.WordWrap
            text: "Welcome to RoninOS"
            color: Theme.text
            font.family: Theme.font
            font.pixelSize: 34
            font.letterSpacing: -0.7
            font.weight: Font.DemiBold
        }
        Item { width: 1; height: 12 }
        Text {
            textFormat: Text.PlainText
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.WordWrap
            text: "With RoninHub you can install apps and keep your system up to date, all in one place."
            color: Theme.muted
            font.family: Theme.font
            font.pixelSize: 16
            lineHeight: 1.25
        }
        Item { width: 1; height: 36 }
        PillButton {
            id: go
            objectName: "welcomeContinue"
            kind: "primary"
            text: "Continue"
            implicitWidth: 180
            implicitHeight: 44
            anchors.horizontalCenter: parent.horizontalCenter
            focus: true
            onClicked: Hub.finishWelcome()
            Keys.onReturnPressed: Hub.finishWelcome()
            Keys.onEnterPressed: Hub.finishWelcome()
        }
    }

    ParallelAnimation {
        id: appear
        NumberAnimation { target: body; property: "opacity"; to: 1; duration: 420; easing.type: Easing.OutCubic }
        NumberAnimation { target: rise; property: "y"; to: 0; duration: 520; easing.type: Easing.OutQuint }
    }
    onVisibleChanged: if (visible) go.forceActiveFocus()
}
