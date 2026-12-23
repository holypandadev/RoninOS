import QtQuick
import RoninHub

// "Package type": Flatpak or .deb (RoninOS's, or its maker's own), for an app that exists as both.
Card {
    id: root
    objectName: "packageTypeCard"
    property var packages: []
    property string chosen
    property string locked  // the installed format; the other cannot be picked until it is removed
    signal choose(string kind)
    padding: 16

    Column {
        width: parent.width
        spacing: 10
        Item {
            width: parent.width
            height: 22
            SectionTitle { text: "Package type"; anchors.verticalCenter: parent.verticalCenter }
            Text {
                textFormat: Text.PlainText
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                text: root.locked ? "Remove this copy to switch to the other type." : "Both work the same way. You can switch later."
                color: Theme.meta; font.family: Theme.font; font.pixelSize: 12
            }
        }
        Row {
            width: parent.width
            spacing: 10
            Repeater {
                model: root.packages
                delegate: Rectangle {
                    required property var modelData
                    readonly property bool checked: root.chosen === modelData.kind
                    readonly property bool available: !root.locked || root.locked === modelData.kind
                    objectName: "option-" + modelData.kind
                    width: (parent.width - 10) / 2
                    height: 62
                    radius: 12
                    color: Theme.inner
                    border.color: checked ? Theme.accent : Theme.line2
                    opacity: available ? 1 : 0.5
                    Accessible.role: Accessible.RadioButton
                    Accessible.name: modelData.label
                    Accessible.checked: checked
                    Rectangle {
                        x: 14; y: 14
                        width: 18; height: 18; radius: 9
                        color: "transparent"
                        border.width: 2
                        border.color: checked ? Theme.accent : Theme.muted
                        Rectangle { visible: checked; anchors.centerIn: parent; width: 8; height: 8; radius: 4; color: Theme.accent }
                    }
                    Column {
                        x: 44; y: 12
                        width: parent.width - 58
                        spacing: 4
                        Row {
                            spacing: 8
                            height: 22   // the chip's, with or without it: both options' lines stay level
                            Text { textFormat: Text.PlainText; text: modelData.label; color: Theme.text; font.family: Theme.font; font.pixelSize: 14; font.weight: Font.Medium; anchors.verticalCenter: parent.verticalCenter }
                            Chip { visible: modelData.recommended; text: "Recommended"; textColor: Theme.accentText; fill: Theme.accentTint; height: 22 }
                        }
                        Text {
                            textFormat: Text.PlainText
                            width: parent.width
                            elide: Text.ElideRight
                            text: (modelData.version ? "Version " + modelData.version + " · " : "") + modelData.detail
                            color: Theme.muted; font.family: Theme.font; font.pixelSize: 12
                        }
                    }
                    MouseArea {
                        anchors.fill: parent
                        enabled: available
                        cursorShape: available ? Qt.PointingHandCursor : Qt.ArrowCursor
                        onClicked: root.choose(modelData.kind)
                    }
                }
            }
        }
    }
}
