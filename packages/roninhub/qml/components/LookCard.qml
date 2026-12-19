import QtQuick
import QtQuick.Controls.Basic
import RoninHub

// One look: a screenshot of the desktop in it, its name and what it changes. The look in use has
// a red border and a check.
AbstractButton {
    id: control
    objectName: "lookCard"
    property string lookId
    property string name
    property string summary
    property string image
    property bool current
    property bool isDefault
    padding: 0
    hoverEnabled: true
    focusPolicy: Qt.StrongFocus
    implicitHeight: preview.height + 98
    Accessible.role: Accessible.RadioButton
    Accessible.name: name

    background: Rectangle {
        radius: Theme.radius
        color: control.down ? Theme.pressed : Theme.card
        border.width: control.current ? 2 : 1
        border.color: control.current ? Theme.accent : control.hovered || control.visualFocus ? Theme.lineHover : Theme.line
        Behavior on border.color { ColorAnimation { duration: 120 } }
    }
    contentItem: Item {
        Rectangle {
            id: preview
            x: 10; y: 10
            width: parent.width - 20
            height: Math.round(width * 9 / 16)  // the screenshots are 16:9, whole
            radius: 10
            color: Theme.inner
            clip: true
            Image {
                id: shot
                anchors.fill: parent
                source: control.image
                fillMode: Image.PreserveAspectCrop
                asynchronous: true
                smooth: true
                mipmap: true
            }
            Text {
                textFormat: Text.PlainText
                visible: shot.status !== Image.Ready
                anchors.centerIn: parent
                text: control.name
                color: Theme.meta
                font.family: Theme.font
                font.pixelSize: 13
            }
        }
        Row {
            id: titleRow
            x: 14
            anchors.top: preview.bottom
            anchors.topMargin: 12
            spacing: 8
            Text {
                textFormat: Text.PlainText
                text: control.name
                color: Theme.text
                font.family: Theme.font
                font.pixelSize: 15
                font.weight: Font.DemiBold
                anchors.verticalCenter: parent.verticalCenter
            }
            Rectangle {
                visible: control.isDefault
                anchors.verticalCenter: parent.verticalCenter
                width: defaultLabel.implicitWidth + 14; height: 18; radius: 9
                color: Theme.accentTint
                Text { textFormat: Text.PlainText; id: defaultLabel; anchors.centerIn: parent; text: "Default"; color: Theme.accentText; font.family: Theme.font; font.pixelSize: 11; font.weight: Font.Bold }
            }
        }
        Rectangle {
            visible: control.current
            anchors.right: parent.right
            anchors.rightMargin: 14
            anchors.verticalCenter: titleRow.verticalCenter
            width: 20; height: 20; radius: 10
            color: Theme.accent
            Icon { anchors.centerIn: parent; name: "check"; size: 13; strokeWidth: 2.4; color: Theme.textOnAccent }
        }
        Text {
            textFormat: Text.PlainText
            x: 14
            anchors.top: titleRow.bottom
            anchors.topMargin: 4
            width: parent.width - 28
            text: control.summary
            wrapMode: Text.WordWrap
            maximumLineCount: 2
            elide: Text.ElideRight
            color: Theme.muted
            font.family: Theme.font
            font.pixelSize: 13
            lineHeight: 1.1
        }
    }
}
