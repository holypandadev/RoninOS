import QtQuick
import RoninHub

// "Package type": Flatpak or .deb (RoninOS's, or its maker's own), for an app that exists as both.
Frame {
    id: root
    objectName: "packageTypeCard"
    property var packages: []
    property string chosen
    property string locked  // the installed format; the other cannot be picked until it is removed
    signal choose(string kind)
    title: "Package type"
    note: locked ? "Remove this copy to switch to the other type." : root.notice ? "You can switch later." : "Both work the same way. You can switch later."

    readonly property bool narrow: width < 680   // one over the other: beside each other, their texts don't fit
    readonly property string notice: { for (const p of packages) if (p.notice) return p.notice; return "" }
    Column {
        width: parent.width
        Flow {
            width: parent.width
            Repeater {
                model: root.packages
                delegate: Item {
                    required property var modelData
                    required property int index
                    readonly property bool checked: root.chosen === modelData.kind
                    readonly property bool available: !root.locked || root.locked === modelData.kind
                    objectName: "option-" + modelData.kind
                    width: root.narrow ? parent.width : Math.floor(parent.width / 2)
                    height: 64
                    opacity: available ? 1 : 0.5
                    Accessible.role: Accessible.RadioButton
                    Accessible.name: modelData.label
                    Accessible.checked: checked
                    Rectangle { visible: index > 0; width: root.narrow ? parent.width : 1; height: root.narrow ? 1 : parent.height; color: Theme.line }
                    Rectangle {
                        x: 16
                        anchors.verticalCenter: parent.verticalCenter
                        width: 18; height: 18; radius: 9
                        color: "transparent"
                        border.width: checked ? 5 : 2
                        border.color: checked ? Theme.accent : Theme.muted
                    }
                    Column {
                        x: 46
                        anchors.verticalCenter: parent.verticalCenter
                        width: parent.width - 60
                        spacing: 4
                        Row {
                            spacing: 8
                            height: 23   // the chip's, with or without it: both options' lines stay level
                            Text { textFormat: Text.PlainText; text: modelData.label; color: Theme.text; font.family: Theme.font; font.pixelSize: 14; font.weight: Font.Medium; anchors.verticalCenter: parent.verticalCenter }
                            Chip { visible: modelData.recommended; text: "Recommended"; textColor: Theme.accentText; anchors.verticalCenter: parent.verticalCenter }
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
        Rectangle { visible: noticeText.visible; width: parent.width; height: 1; color: Theme.line }
        Text {
            id: noticeText
            objectName: "packageNotice"
            textFormat: Text.PlainText
            visible: root.notice !== ""
            width: parent.width
            leftPadding: 16; rightPadding: 16; topPadding: 12; bottomPadding: 12
            wrapMode: Text.WordWrap
            text: root.notice
            color: Theme.text; font.family: Theme.font; font.pixelSize: 13
        }
    }
}
