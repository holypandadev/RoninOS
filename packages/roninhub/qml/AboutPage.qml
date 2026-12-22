import QtQuick
import QtQuick.Controls.Basic
import RoninHub
import RoninHub.Core

// "About this System": the RoninOS logo, then this PC's software and hardware.
Flickable {
    id: root
    objectName: "aboutPage"
    contentHeight: page.height + 24
    clip: true
    boundsBehavior: Flickable.StopAtBounds
    ScrollBar.vertical: ScrollBar {}
    // read each time the page opens: Hyprland can have been updated since
    onVisibleChanged: if (visible) SystemInfo.refresh()
    Component.onCompleted: if (visible) SystemInfo.refresh()

    // A card with a line per fact: its name on the left, its value on the right.
    component Facts: Column {
        id: facts
        property string title
        property alias cardName: card.objectName
        property alias rows: list.model
        width: parent.width
        spacing: 10
        SectionTitle { x: 4; text: facts.title }
        Card {
            id: card
            width: parent.width
            padding: 0
            Column {
                width: parent.width
                Repeater {
                    id: list
                    delegate: Item {
                        id: fact
                        required property var modelData
                        required property int index
                        width: parent.width
                        height: Math.max(42, value.implicitHeight + 24)
                        Rectangle { visible: fact.index > 0; width: parent.width; height: 1; color: Theme.line }
                        Text {
                            id: name
                            textFormat: Text.PlainText
                            x: 18; y: 13
                            width: 150
                            text: fact.modelData.name
                            color: Theme.muted
                            font.family: Theme.font
                            font.pixelSize: 14
                        }
                        Text {
                            id: value
                            textFormat: Text.PlainText
                            anchors.left: name.right
                            anchors.leftMargin: 16
                            anchors.right: parent.right
                            anchors.rightMargin: 18
                            y: 13
                            horizontalAlignment: Text.AlignRight
                            wrapMode: Text.Wrap
                            lineHeight: 1.15
                            text: fact.modelData.value
                            color: fact.modelData.known ? Theme.text : Theme.meta
                            font.family: Theme.font
                            font.pixelSize: 14
                            font.weight: fact.modelData.known ? Font.Medium : Font.Normal
                        }
                    }
                }
            }
        }
    }

    Column {
        id: page
        width: root.width - 14
        spacing: 18
        Header { width: parent.width; title: "About this System" }
        Column {
            anchors.horizontalCenter: parent.horizontalCenter
            width: Math.min(parent.width, 680)
            spacing: 22
            Item {
                width: parent.width
                height: 100   // the logo is wider than tall: its square has empty bands above and below
                Logo { objectName: "aboutLogo"; size: 132; anchors.centerIn: parent }
            }
            Facts { title: "Software"; cardName: "aboutSoftware"; rows: SystemInfo.software }
            Facts { title: "Hardware"; cardName: "aboutHardware"; rows: SystemInfo.hardware }
        }
    }
}
