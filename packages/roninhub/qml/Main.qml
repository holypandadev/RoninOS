import QtQuick
import QtQuick.Controls.Basic
import RoninHub
import RoninHub.Core

ApplicationWindow {
    id: window
    objectName: "mainWindow"
    width: 1280
    height: 800
    minimumWidth: 960
    minimumHeight: 640
    visible: true
    title: "RoninHub"
    // RoninHub draws its own title bar (like Discord); RoninOS gives it no hyprbars bar.
    flags: Qt.Window | Qt.FramelessWindowHint
    color: Theme.bg
    font.family: Theme.font

    property string page: "discover"
    property string currentApp: ""
    property string returnPage: "discover"

    function openApp(id) {
        if (page !== "app")
            returnPage = page
        currentApp = id
        page = "app"
    }
    function navigate(p) {
        page = p
        if (p === "updates" && Hub.updatesState === "")
            Hub.checkUpdates()
    }

    Shortcut { sequence: "Ctrl+K"; onActivated: { sidebar.searchField.forceActiveFocus(); sidebar.searchField.selectAll() } }
    Shortcut { sequence: "Esc"; enabled: window.page === "app"; onActivated: window.page = window.returnPage }

    Sidebar {
        id: sidebar
        height: parent.height
        page: window.page
        onNavigate: (p) => window.navigate(p)
        onSearchChanged: (text) => {
            Hub.search(text)
            if (text.trim().length > 0 && window.page !== "discover")
                window.page = "discover"
        }
    }

    Item {
        id: content
        anchors.left: sidebar.right
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        anchors.leftMargin: 32
        anchors.rightMargin: 18
        anchors.topMargin: 40
        anchors.bottomMargin: 24

        Discover {
            anchors.fill: parent
            visible: window.page === "discover"
            searchText: sidebar.searchField.text
            onOpenApp: (id) => window.openApp(id)
        }
        AppPage {
            anchors.fill: parent
            visible: window.page === "app"
            appId: window.currentApp
            onBack: window.page = window.returnPage
        }
        Library {
            anchors.fill: parent
            visible: window.page === "library"
            onOpenApp: (id) => window.openApp(id)
        }
        Updates {
            anchors.fill: parent
            visible: window.page === "updates"
        }
        FilePage {
            anchors.fill: parent
            visible: window.page === "file"
        }
    }

    TitleBar { window: window; z: 10 }
    ResizeEdges { window: window; z: 20 }

    // Plain-language errors from installs, removals and updates.
    Rectangle {
        objectName: "messageBar"
        visible: Hub.message !== ""
        anchors.horizontalCenter: content.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: 24
        width: Math.min(640, msg.implicitWidth + 80)
        height: 48
        radius: 24
        color: Theme.inner
        border.color: Theme.line2
        Row {
            x: 18
            anchors.verticalCenter: parent.verticalCenter
            spacing: 10
            Icon { name: "info"; size: 16; color: Theme.accentText; anchors.verticalCenter: parent.verticalCenter }
            Text { id: msg; text: Hub.message; color: Theme.text; font.family: Theme.font; font.pixelSize: 14; anchors.verticalCenter: parent.verticalCenter }
        }
        MouseArea { anchors.fill: parent; onClicked: Hub.clearMessage() }
        Timer { running: parent.visible; interval: 8000; onTriggered: Hub.clearMessage() }
    }
}
