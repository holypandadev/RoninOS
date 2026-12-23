import QtQuick
import QtQuick.Controls.Basic
import RoninHub

// A drop-down of apps (or plain choices): options are [{id, name, icon}]; `current` is an id.
// An option can carry a `detail` line, and `enabled: false` when it can't be picked.
ComboBox {
    id: control
    property var options: []
    property string current
    property bool showIcons: true
    property string emptyText: "None installed"
    property real popupWidth: width
    signal picked(string id)

    function indexOfCurrent() {
        for (let i = 0; i < options.length; ++i)
            if (options[i].id === current)
                return i
        return -1
    }
    model: options
    textRole: "name"
    valueRole: "id"
    currentIndex: indexOfCurrent()
    onModelChanged: currentIndex = Qt.binding(indexOfCurrent)  // a new list puts ComboBox on its first option
    enabled: options.length > 0
    implicitWidth: 196
    implicitHeight: 34
    hoverEnabled: true
    font.family: Theme.font
    font.pixelSize: 13
    font.weight: Font.Medium
    Accessible.name: displayText
    displayText: currentIndex >= 0 ? options[currentIndex].name : options.length ? "Choose..." : emptyText
    onActivated: (i) => {
        control.picked(options[i].id)
        currentIndex = Qt.binding(indexOfCurrent)  // the setting decides what shows
    }

    contentItem: Row {
        leftPadding: 10
        rightPadding: 30
        spacing: 9
        AppIcon {
            visible: control.showIcons && control.currentIndex >= 0
            size: 20
            anchors.verticalCenter: parent.verticalCenter
            source: control.currentIndex >= 0 ? (control.options[control.currentIndex].icon || "") : ""
            name: control.currentIndex >= 0 ? control.options[control.currentIndex].name : ""
            appId: control.currentIndex >= 0 ? control.options[control.currentIndex].id : ""
        }
        Text {
            textFormat: Text.PlainText
            width: control.width - 40 - (control.showIcons && control.currentIndex >= 0 ? 29 : 0)
            anchors.verticalCenter: parent.verticalCenter
            text: control.displayText
            elide: Text.ElideRight
            font: control.font
            color: control.enabled ? Theme.text : Theme.meta
        }
    }
    indicator: Icon {
        x: control.width - width - 11
        anchors.verticalCenter: parent.verticalCenter
        name: "chev"
        size: 14
        color: Theme.muted
    }
    background: Rectangle {
        radius: Theme.controlRadius
        color: control.pressed || control.hovered ? Theme.controlHover : Theme.control
        border.color: control.visualFocus || control.popup.visible ? Theme.accent : Theme.line2
        Behavior on color { enabled: Theme.motion; ColorAnimation { duration: 120 } }
    }
    delegate: ItemDelegate {
        id: item
        required property var modelData
        required property int index
        objectName: "option-" + modelData.id
        readonly property string detail: modelData.detail || ""
        width: ListView.view ? ListView.view.width : control.width
        height: detail !== "" ? 36 + detailText.implicitHeight : 36
        enabled: modelData.enabled !== false
        hoverEnabled: true
        highlighted: control.highlightedIndex === index
        contentItem: Row {
            spacing: 9
            AppIcon {
                visible: control.showIcons
                size: 20
                anchors.verticalCenter: parent.verticalCenter
                source: item.modelData.icon || ""
                name: item.modelData.name
                appId: item.modelData.id
            }
            Column {
                width: item.width - 30 - (control.showIcons ? 29 : 0)
                anchors.verticalCenter: parent.verticalCenter
                spacing: 2
                Text {
                    textFormat: Text.PlainText
                    width: parent.width
                    text: item.modelData.name
                    elide: Text.ElideRight
                    color: item.enabled ? Theme.text : Theme.meta
                    font.family: Theme.font
                    font.pixelSize: 13
                    font.weight: item.modelData.id === control.current ? Font.DemiBold : Font.Normal
                }
                Text {
                    id: detailText
                    textFormat: Text.PlainText
                    visible: item.detail !== ""
                    width: parent.width
                    text: item.detail
                    wrapMode: Text.WordWrap
                    color: Theme.meta
                    font.family: Theme.font
                    font.pixelSize: 12
                }
            }
        }
        background: Rectangle {
            radius: 8
            color: item.highlighted || item.hovered ? Theme.hover : "transparent"
        }
    }
    popup: Popup {
        y: control.height + 4
        x: control.width - width   // a wider list grows to the left, inside the window
        width: Math.max(control.width, control.popupWidth)
        implicitHeight: Math.min(list.contentHeight + 12, 320)
        padding: 6
        contentItem: ListView {
            id: list
            clip: true
            implicitHeight: contentHeight
            model: control.popup.visible ? control.delegateModel : null
            currentIndex: control.highlightedIndex
            ScrollIndicator.vertical: ScrollIndicator {}
        }
        background: Rectangle {
            radius: 12
            color: Theme.card
            border.color: Theme.line2
        }
    }
}
