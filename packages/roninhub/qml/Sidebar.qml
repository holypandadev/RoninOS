import QtQuick
import QtQuick.Controls.Basic
import RoninHub
import RoninHub.Core

// Logo, search, the Store pages, and this PC's update state.
Rectangle {
    id: root
    property string page
    property alias searchField: search
    signal navigate(string page)
    signal searchChanged(string text)
    color: Theme.side
    width: Theme.sidebarWidth
    Rectangle { anchors.right: parent.right; width: 1; height: parent.height; color: Theme.line }

    Column {
        x: 14; y: 18
        width: parent.width - 28
        spacing: 0
        Row {
            x: 6
            spacing: 10
            height: 28
            Logo { size: 24; anchors.verticalCenter: parent.verticalCenter }
            Text {
                text: "RoninHub"
                color: Theme.text
                font.family: Theme.font
                font.pixelSize: 17
                font.weight: Font.DemiBold
                anchors.verticalCenter: parent.verticalCenter
            }
        }
        Item { width: 1; height: 18 }
        TextField {
            id: search
            objectName: "searchField"
            width: parent.width
            height: 40
            leftPadding: 38
            rightPadding: 56
            placeholderText: "Search..."
            placeholderTextColor: Theme.meta
            color: Theme.text
            font.family: Theme.font
            font.pixelSize: 14
            Accessible.name: "Search apps"
            background: Rectangle {
                radius: 12
                color: Theme.card
                border.color: search.activeFocus ? Theme.accent : Theme.line2
            }
            Icon { name: "search"; size: 16; color: Theme.muted; x: 13; anchors.verticalCenter: parent.verticalCenter }
            Rectangle {
                anchors.right: parent.right; anchors.rightMargin: 9
                anchors.verticalCenter: parent.verticalCenter
                width: kbd.implicitWidth + 12; height: 22; radius: 6
                color: "transparent"; border.color: Theme.line2
                visible: search.text === ""
                Text { id: kbd; anchors.centerIn: parent; text: "Ctrl K"; color: Theme.muted; font.family: Theme.font; font.pixelSize: 11 }
            }
            onTextChanged: root.searchChanged(text)
        }
        Item { width: 1; height: 22 }
        Text { x: 12; text: "Store"; color: Theme.meta; font.family: Theme.font; font.pixelSize: 12; font.weight: Font.Medium }
        Item { width: 1; height: 8 }
        Repeater {
            model: [
                { page: "discover", label: "Discover", icon: "discover" },
                { page: "library", label: "Library", icon: "library" },
                { page: "updates", label: "Updates", icon: "updates" }
            ]
            delegate: Rectangle {
                required property var modelData
                objectName: "nav-" + modelData.page
                width: parent.width
                height: 38
                radius: 10
                color: root.page === modelData.page || (root.page === "app" && modelData.page === "discover") ? Theme.hover
                     : navArea.containsMouse ? "#181818" : "transparent"
                Accessible.role: Accessible.Button
                Accessible.name: modelData.label
                Row {
                    x: 12
                    spacing: 12
                    anchors.verticalCenter: parent.verticalCenter
                    Icon { name: modelData.icon; size: 18; color: Theme.text; anchors.verticalCenter: parent.verticalCenter }
                    Text {
                        text: modelData.label
                        color: Theme.text
                        font.family: Theme.font
                        font.pixelSize: 14
                        font.weight: root.page === modelData.page ? Font.DemiBold : Font.Medium
                        anchors.verticalCenter: parent.verticalCenter
                    }
                }
                Rectangle {
                    visible: modelData.page === "updates" && Hub.updateCount > 0
                    anchors.right: parent.right; anchors.rightMargin: 12
                    anchors.verticalCenter: parent.verticalCenter
                    width: Math.max(20, badge.implicitWidth + 10); height: 20; radius: 10
                    color: Theme.accent
                    Text { id: badge; anchors.centerIn: parent; text: Hub.updateCount; color: "#ffffff"; font.family: Theme.font; font.pixelSize: 11; font.weight: Font.DemiBold }
                }
                MouseArea {
                    id: navArea
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.navigate(modelData.page)
                }
            }
        }
    }

    Rectangle {
        objectName: "thisPc"
        anchors.left: parent.left; anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.margins: 14
        height: 88
        radius: 14
        color: Theme.card
        border.color: Theme.line
        Column {
            x: 14; y: 13
            width: parent.width - 28
            spacing: 6
            Row {
                spacing: 6
                width: parent.width
                Icon { name: "sparkle"; size: 13; color: Theme.muted; anchors.verticalCenter: parent.verticalCenter }
                Text { text: "This PC"; color: Theme.muted; font.family: Theme.font; font.pixelSize: 12; width: parent.width - 19; elide: Text.ElideRight }
            }
            Text { text: Hub.osName; width: parent.width; elide: Text.ElideRight; color: Theme.text; font.family: Theme.font; font.pixelSize: 14; font.weight: Font.DemiBold }
            Row {
                spacing: 7
                width: parent.width
                Rectangle {
                    width: 6; height: 6; radius: 3
                    color: Hub.updateCount > 0 ? Theme.accent : Theme.ok
                    anchors.verticalCenter: parent.verticalCenter
                }
                Text {
                    width: parent.width - 13
                    elide: Text.ElideRight
                    color: Theme.muted
                    font.family: Theme.font
                    font.pixelSize: 13
                    text: Hub.updatesState === "updating" ? "Updating"
                        : Hub.systemStaged ? "Update ready for the next restart"
                        : Hub.updateCount === 1 ? "1 update available"
                        : Hub.updateCount > 1 ? Hub.updateCount + " updates available"
                        : "Up to date"
                }
            }
        }
    }
}
