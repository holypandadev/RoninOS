import QtQuick
import QtQuick.Controls.Basic
import RoninHub
import RoninHub.Core

// Logo, search, the Store and This PC pages, and RoninHub's version. Narrow windows get a rail of
// icons: search opens as a field beside it.
Rectangle {
    id: root
    objectName: "sidebar"
    property string page
    property bool compact: false
    property bool searchOpen: false
    property alias searchField: search
    signal navigate(string page)
    signal searchChanged(string text)
    color: Theme.side
    width: compact ? Theme.railWidth : Theme.sidebarWidth
    Rectangle { anchors.right: parent.right; width: 1; height: parent.height; color: Theme.line }

    function focusSearch() {
        if (compact)
            searchOpen = true
        search.forceActiveFocus()
        search.selectAll()
    }
    onCompactChanged: searchOpen = false

    readonly property var storePages: [
        { page: "discover", label: "Discover", icon: "discover" },
        { page: "library", label: "Library", icon: "library" },
        { page: "updates", label: "Updates", icon: "updates" }
    ]
    readonly property var pcPages: [
        { page: "desktop", label: "Desktop", icon: "desktop" },
        { page: "drivers", label: "Drivers", icon: "drivers" },
        { page: "disks", label: "Disks", icon: "disk" },
        { page: "settings", label: "Settings", icon: "settings" },
        { page: "about", label: "About this System", icon: "info" }
    ]
    // In a low window the rows get closer, so the last page stays above the foot, which grows with
    // its Restart. 180 and 146: all that isn't a row (logo, search, labels), less the 2 px gaps.
    readonly property int rowCount: storePages.length + pcPages.length
    readonly property int rowHeight: compact
        ? Math.max(32, Math.min(44, Math.floor((height - 44 - 14 - 6 - 146) / rowCount) - 2))
        : Math.max(26, Math.min(38, Math.floor((height - foot.height - 14 - 6 - 180) / rowCount) - 2))

    component NavButton: AbstractButton {
        id: nav
        required property var modelData
        readonly property bool current: root.page === modelData.page || (root.page === "app" && modelData.page === "discover")
        objectName: "nav-" + modelData.page
        width: root.compact ? 44 : parent.width
        x: root.compact ? (parent.width - width) / 2 : 0
        height: root.rowHeight
        padding: 0
        hoverEnabled: true
        focusPolicy: Qt.StrongFocus
        Accessible.name: modelData.label
        PlainToolTip { visible: root.compact && nav.hovered; text: nav.modelData.label; delay: 400 }
        onClicked: root.navigate(modelData.page)
        background: Rectangle {
            radius: 10
            color: nav.current ? Theme.hover : nav.hovered ? Theme.navHover : "transparent"
            border.width: nav.visualFocus ? 1 : 0
            border.color: Theme.accentText
            Behavior on color { ColorAnimation { duration: 120 } }
        }
        contentItem: Item {
            Icon {
                id: navIcon
                name: nav.modelData.icon
                size: 18
                color: Theme.text
                x: root.compact ? (parent.width - width) / 2 : 12
                anchors.verticalCenter: parent.verticalCenter
            }
            Text {
                textFormat: Text.PlainText
                objectName: "navLabel-" + nav.modelData.page
                visible: !root.compact
                anchors.left: navIcon.right
                anchors.leftMargin: 12
                anchors.verticalCenter: parent.verticalCenter
                text: nav.modelData.label
                color: Theme.text
                font.family: Theme.font
                font.pixelSize: 14
                font.weight: nav.current ? Font.DemiBold : Font.Medium
            }
            Rectangle {
                visible: nav.modelData.page === "updates" && Hub.updateCount > 0
                anchors.right: parent.right
                anchors.rightMargin: root.compact ? 5 : 12
                anchors.verticalCenter: root.compact ? undefined : parent.verticalCenter
                y: root.compact ? 5 : 0
                width: root.compact ? 9 : Math.max(20, badge.implicitWidth + 10)
                height: root.compact ? 9 : 20
                radius: height / 2
                color: Theme.accent
                Text { textFormat: Text.PlainText; id: badge; visible: !root.compact; anchors.centerIn: parent; text: Hub.updateCount; color: Theme.textOnAccent; font.family: Theme.font; font.pixelSize: 11; font.weight: Font.DemiBold }
            }
        }
    }
    component GroupLabel: Item {
        property alias text: label.text
        width: parent.width
        height: root.compact ? 17 : 30
        Text { textFormat: Text.PlainText; id: label; visible: !root.compact; x: 12; anchors.bottom: parent.bottom; anchors.bottomMargin: 8; color: Theme.meta; font.family: Theme.font; font.pixelSize: 12; font.weight: Font.Medium }
        Rectangle { visible: root.compact; anchors.centerIn: parent; width: 28; height: 1; color: Theme.line2 }
    }

    Column {
        id: top
        x: 14; y: 18
        width: parent.width - 28
        spacing: 0
        Item {
            width: parent.width
            height: 28
            Logo { size: 24; x: root.compact ? (parent.width - width) / 2 : 6; anchors.verticalCenter: parent.verticalCenter }
            Text {
                textFormat: Text.PlainText
                visible: !root.compact
                x: 40
                text: "RoninHub"
                color: Theme.text
                font.family: Theme.font
                font.pixelSize: 17
                font.weight: Font.DemiBold
                anchors.verticalCenter: parent.verticalCenter
            }
        }
        Item { width: 1; height: 18 }
        Item {
            width: parent.width
            height: 40
            AbstractButton {
                id: searchButton
                objectName: "searchButton"
                visible: root.compact
                width: 44; height: 40
                x: (parent.width - width) / 2
                hoverEnabled: true
                Accessible.name: "Search apps"
                onClicked: root.focusSearch()
                background: Rectangle { radius: 12; color: searchButton.hovered ? Theme.hover : Theme.card; border.color: Theme.line2 }
                contentItem: Item { Icon { anchors.centerIn: parent; name: "search"; size: 16; color: Theme.muted } }
            }
            TextField {
                id: search
                objectName: "searchField"
                // In the rail it floats beside it while open or while it holds a search.
                visible: !root.compact || root.searchOpen || text !== ""
                x: root.compact ? Theme.railWidth - 14 + 8 : 0
                z: 30
                width: root.compact ? 300 : parent.width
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
                    Text { textFormat: Text.PlainText; id: kbd; anchors.centerIn: parent; text: "Ctrl K"; color: Theme.muted; font.family: Theme.font; font.pixelSize: 11 }
                }
                onTextChanged: root.searchChanged(text)
                onActiveFocusChanged: if (!activeFocus && text === "") root.searchOpen = false
                Keys.onEscapePressed: { text = ""; root.searchOpen = false; focus = false }
            }
        }
        Item { width: 1; height: 4 }
        GroupLabel { text: "Store" }
        Column {
            width: parent.width
            spacing: 2
            Repeater {
                model: root.storePages
                delegate: NavButton {}
            }
        }
        Item { width: 1; height: 8 }
        GroupLabel { text: "This PC" }
        Column {
            width: parent.width
            spacing: 2
            Repeater {
                model: root.pcPages
                delegate: NavButton {}
            }
        }
    }

    // At the foot: RoninHub's version, and a restart above it when one is needed.
    Column {
        id: foot
        objectName: "thisPc"
        visible: !root.compact
        anchors.left: parent.left; anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.leftMargin: 14; anchors.rightMargin: 14; anchors.bottomMargin: 14
        spacing: 12
        PillButton {
            objectName: "restartButton"
            visible: Hub.restartReason !== ""
            width: parent.width
            small: true
            kind: "primary"
            iconName: "restart"
            text: "Restart"
            onClicked: restartAsk.open()
            PlainToolTip { objectName: "restartTip"; visible: parent.hovered; text: Hub.restartReason; delay: 400 }
        }
        Text {
            objectName: "hubVersion"
            textFormat: Text.PlainText
            x: 12   // in line with the pages' icons
            width: parent.width - 12
            elide: Text.ElideRight
            text: "RoninHub " + Hub.version
            color: Theme.muted
            font.family: Theme.font
            font.pixelSize: 11
        }
    }
    // The rail's: the number alone, or a restart button when one is needed.
    Text {
        objectName: "hubVersionRail"
        textFormat: Text.PlainText
        visible: root.compact && Hub.restartReason === ""
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: 14
        text: Hub.version
        color: Theme.muted
        font.family: Theme.font
        font.pixelSize: 11
    }
    AbstractButton {
        objectName: "thisPcRail"
        visible: root.compact && Hub.restartReason !== ""
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: 14
        width: 44; height: 44
        hoverEnabled: true
        Accessible.name: "Restart"
        onClicked: restartAsk.open()
        PlainToolTip { objectName: "restartTip"; visible: parent.hovered; text: Hub.restartReason }
        background: Rectangle { radius: 12; color: Theme.accentTint; border.color: Theme.line }
        contentItem: Item { Icon { anchors.centerIn: parent; name: "restart"; size: 18; color: Theme.accentText } }
    }
    // Restarting closes every app without asking it to save: one more click, with that said.
    // An update or driver that needs a restart asks at once, wherever the person is in the app.
    Connections {
        target: Hub
        function onRestartAsked(reason) { restartAsk.reason = reason; restartAsk.open() }
    }
    Popup {
        id: restartAsk
        objectName: "restartAsk"
        property string reason: ""
        onClosed: reason = ""
        parent: Overlay.overlay
        anchors.centerIn: parent
        modal: true
        width: 380
        padding: 22
        background: Rectangle { radius: 16; color: Theme.inner; border.color: Theme.line2 }
        contentItem: Column {
            spacing: 8
            Text { textFormat: Text.PlainText; width: parent.width; wrapMode: Text.WordWrap; text: restartAsk.reason !== "" ? restartAsk.reason : "Restart now?"; color: Theme.text; font.family: Theme.font; font.pixelSize: 17; font.weight: Font.DemiBold }
            Text {
                textFormat: Text.PlainText
                width: parent.width
                text: "Save your work first. Open apps will close."
                wrapMode: Text.WordWrap
                color: Theme.muted; font.family: Theme.font; font.pixelSize: 13
            }
            Text {
                textFormat: Text.PlainText
                visible: Hub.systemStaged
                width: parent.width
                text: "RoninOS installs its update during this restart. Keep the PC plugged in."
                wrapMode: Text.WordWrap
                color: Theme.muted; font.family: Theme.font; font.pixelSize: 13
            }
            Item { width: 1; height: 10 }
            Row {
                anchors.right: parent.right
                spacing: 8
                PillButton { objectName: "restartCancel"; small: true; text: "Later"; onClicked: restartAsk.close() }
                PillButton {
                    objectName: "restartConfirm"
                    small: true
                    kind: "primary"
                    iconName: "restart"
                    text: "Restart now"
                    // a restart would cut off an install or update that is running
                    enabled: !Hub.busy
                    onClicked: { restartAsk.close(); Hub.restartNow() }
                }
            }
        }
    }
}
