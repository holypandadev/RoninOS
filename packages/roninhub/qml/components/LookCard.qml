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
    implicitHeight: preview.height + 82
    Accessible.role: Accessible.RadioButton
    Accessible.name: name

    background: Rectangle {
        id: back
        radius: 10
        color: control.current ? Theme.card : control.hovered ? Theme.hover : Theme.inner
        border.width: control.current || control.visualFocus ? 1.5 : 0
        border.color: control.current ? Theme.accent : Theme.accentText
    }
    contentItem: Item {
        Rectangle {
            id: preview
            x: 6; y: 6
            width: parent.width - 12
            height: Math.round(width * 9 / 16)  // the screenshots are 16:9, whole
            radius: 7
            color: Theme.control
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
            Corners { radius: 7; color: back.color }
        }
        Row {
            id: titleRow
            x: 10
            anchors.top: preview.bottom
            anchors.topMargin: 9
            spacing: 8
            Text {
                textFormat: Text.PlainText
                text: control.name
                color: Theme.text
                font.family: Theme.font
                font.pixelSize: 14
                font.weight: Font.DemiBold
                anchors.verticalCenter: parent.verticalCenter
            }
            Rectangle {
                visible: control.isDefault
                anchors.verticalCenter: parent.verticalCenter
                width: defaultLabel.implicitWidth + 12; height: 18; radius: 6
                color: "transparent"
                border.color: Theme.line2
                Text { textFormat: Text.PlainText; id: defaultLabel; anchors.centerIn: parent; text: "Default"; color: Theme.muted; font.family: Theme.font; font.pixelSize: 11; font.weight: Font.Medium }
            }
        }
        Rectangle {
            visible: control.current
            anchors.right: parent.right
            anchors.rightMargin: 10
            anchors.verticalCenter: titleRow.verticalCenter
            width: 18; height: 18; radius: 9
            color: Theme.accent
            Icon { anchors.centerIn: parent; name: "check"; size: 12; strokeWidth: 2.4; color: Theme.textOnAccent }
        }
        Text {
            textFormat: Text.PlainText
            x: 10
            anchors.top: titleRow.bottom
            anchors.topMargin: 3
            width: parent.width - 20
            text: control.summary
            wrapMode: Text.WordWrap
            maximumLineCount: 2
            elide: Text.ElideRight
            color: Theme.muted
            font.family: Theme.font
            font.pixelSize: 12
            lineHeight: 1.1
        }
    }
}
