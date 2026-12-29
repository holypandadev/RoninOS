import QtQuick
import QtQuick.Controls.Basic
import RoninHub
import RoninHub.Core

ApplicationWindow {
    id: window
    objectName: "mainWindow"
    width: 1280
    height: 800
    minimumWidth: 720
    minimumHeight: 560
    visible: true
    title: "RoninHub"
    // RoninHub draws its own title bar (like Discord); RoninOS gives it no hyprbars bar.
    flags: Qt.Window | Qt.FramelessWindowHint
    color: Theme.bg
    font.family: Theme.font

    property string page: "discover"
    property string currentApp: ""
    property string returnPage: "discover"
    // the Updates page, not under the welcome: "Updates available" has no place over it (windowbus.cpp)
    readonly property bool updatesShown: page === "updates" && Hub.welcomeSeen

    // A page RoninOS's desktop alone has, asked for in another one (--page, Back, or the shell gone while it is open).
    function leaveMissingPage() {
        if (!DesktopSettings.here && (page === "desktop" || page === "extras"))
            page = "discover"
    }
    onPageChanged: leaveMissingPage()
    onActiveChanged: if (active) DesktopSettings.lookForShell()

    function openApp(id) {
        if (page !== "app")
            returnPage = page
        currentApp = id
        page = "app"
    }
    // Removing always asks first, saying what stays and whether the app is open.
    function askRemove(id, kind, name) {
        const info = Hub.removeInfo(id, kind)
        removeAsk.appId = id
        removeAsk.kind = kind
        removeAsk.name = name
        removeAsk.keeps = info.keeps || ""
        removeAsk.warning = info.warning || ""
        removeAsk.isOpen = info.open === true
        removeAsk.hasData = info.data === true
        removeAsk.deleteData = false
        removeAsk.open()
    }
    // A short "done" note for settings that apply at once; `ok` false shows it as a problem.
    function confirm(text, ok) {
        confirmText.text = text
        confirmBar.ok = ok !== false
        confirmBar.visible = true
        confirmTimer.restart()
    }
    function navigate(p) {
        page = p
        if (p === "updates" && Hub.updatesState === "")
            Hub.checkUpdates()
    }

    Shortcut { sequence: "Ctrl+K"; enabled: Hub.welcomeSeen; onActivated: palette.open() }
    Shortcut { sequence: "Esc"; enabled: window.page === "app" && !palette.visible; onActivated: window.page = window.returnPage }

    Sidebar {
        id: sidebar
        height: parent.height
        z: 5
        compact: window.width < 960
        page: window.page
        onNavigate: (p) => window.navigate(p)
        onSearchAsked: palette.open()
    }

    Item {
        id: content
        anchors.left: sidebar.right
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        anchors.leftMargin: sidebar.compact ? 24 : 32
        anchors.rightMargin: 18
        anchors.topMargin: 44
        anchors.bottomMargin: 24

        Discover {
            anchors.fill: parent
            visible: window.page === "discover"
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
        ExtrasPage {
            anchors.fill: parent
            visible: window.page === "extras"
        }
        FilePage {
            anchors.fill: parent
            visible: window.page === "file"
        }
        DesktopPage {
            anchors.fill: parent
            visible: window.page === "desktop"
            onConfirmed: (text) => window.confirm(text)
        }
        DriversPage {
            anchors.fill: parent
            visible: window.page === "drivers"
        }
        DisksPage {
            anchors.fill: parent
            visible: window.page === "disks"
        }
        SettingsPage {
            anchors.fill: parent
            visible: window.page === "settings"
            onConfirmed: (text) => window.confirm(text)
        }
        AboutPage {
            anchors.fill: parent
            visible: window.page === "about"
        }
    }

    // The first open: a welcome over everything but the title bar, until Continue.
    WelcomePage {
        anchors.fill: parent
        z: 8
        visible: !Hub.welcomeSeen && window.page !== "file"
    }

    TitleBar { window: window; z: 10 }
    ResizeEdges { window: window; z: 20 }

    // Plain-language errors from installs, removals and updates.
    Rectangle {
        objectName: "messageBar"
        z: 9   // above the welcome (8), below the title bar (10)
        visible: Hub.message !== ""
        anchors.horizontalCenter: content.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: 24
        // one line when it fits; a longer message wraps inside the bar, never past the window
        width: Math.min(640, content.width - 48, msgMeasure.implicitWidth + 80)
        height: Math.max(48, msg.height + 28)
        radius: Theme.innerRadius
        color: Theme.card
        border.color: Theme.line2
        Text { id: msgMeasure; visible: false; text: Hub.message; textFormat: Text.PlainText; font: msg.font }
        Row {
            x: 18
            anchors.verticalCenter: parent.verticalCenter
            spacing: 10
            Icon { name: "info"; size: 16; color: Theme.accentText; anchors.verticalCenter: parent.verticalCenter }
            Text {
                id: msg
                objectName: "messageText"
                textFormat: Text.PlainText
                width: parent.parent.width - 18 - 16 - 10 - 22
                wrapMode: Text.WordWrap
                text: Hub.message
                color: Theme.text; font.family: Theme.font; font.pixelSize: 14
                anchors.verticalCenter: parent.verticalCenter
            }
        }
        MouseArea { anchors.fill: parent; onClicked: Hub.clearMessage() }
        Timer { running: parent.visible; interval: 8000; onTriggered: Hub.clearMessage() }
    }

    Connections {
        target: PcSettings
        function onFailed(message) { window.confirm(message, false) }
    }
    Connections {
        target: DesktopSettings
        function onHereChanged() { window.leaveMissingPage() }
        function onFailed(message) { window.confirm(message, false) }
    }
    Connections {
        target: Disks
        function onFailed(message) { window.confirm(message, false) }
        function onDone(message) { window.confirm(message) }
        function onAppsMoved() { Hub.disksChanged() }
    }
    Connections {
        target: Extras
        function onFailed(message) { window.confirm(message, false) }
        function onDone(message) { window.confirm(message) }
    }
    SearchPalette {
        id: palette
        pages: sidebar.storePages.concat(sidebar.pcPages)
        onOpenApp: (id) => window.openApp(id)
        onNavigate: (p) => window.navigate(p)
    }
    Popup {
        id: removeAsk
        objectName: "removeAsk"
        property string appId: ""
        property string kind: ""
        property string name: ""
        property string keeps: ""
        property string warning: ""   // what removing it changes (Firefox: the default browser)
        property bool isOpen: false
        property bool hasData: false     // a Flatpak app with settings and files of its own
        property bool deleteData: false  // never chosen for the person
        parent: Overlay.overlay
        anchors.centerIn: parent
        modal: true
        focus: true   // Esc closes it
        width: 400
        padding: 22
        background: DialogFrame {}
        contentItem: Column {
            spacing: 8
            Text {
                textFormat: Text.PlainText
                width: parent.width; wrapMode: Text.WordWrap
                text: "Remove " + removeAsk.name + "?"
                color: Theme.text; font.family: Theme.font; font.pixelSize: 17; font.weight: Font.DemiBold
            }
            Text {
                textFormat: Text.PlainText
                visible: removeAsk.isOpen
                width: parent.width; wrapMode: Text.WordWrap
                text: removeAsk.name + " is open. RoninHub closes it first."
                color: Theme.warn; font.family: Theme.font; font.pixelSize: 13
            }
            Text {
                objectName: "removeWarning"
                textFormat: Text.PlainText
                visible: removeAsk.warning !== ""
                width: parent.width; wrapMode: Text.WordWrap
                text: removeAsk.warning
                color: Theme.warn; font.family: Theme.font; font.pixelSize: 13
            }
            Text {
                textFormat: Text.PlainText
                width: parent.width; wrapMode: Text.WordWrap
                text: removeAsk.deleteData ? "Its settings and files go to the trash. You can put them back from there until you empty it." : removeAsk.keeps
                color: Theme.muted; font.family: Theme.font; font.pixelSize: 13
            }
            Item {
                visible: removeAsk.hasData
                width: parent.width; height: 34
                CheckMark {
                    id: dataCheck
                    objectName: "removeData"
                    anchors.verticalCenter: parent.verticalCenter
                    checked: removeAsk.deleteData
                    Accessible.name: dataLabel.text
                    onClicked: removeAsk.deleteData = !removeAsk.deleteData
                }
                Text {
                    id: dataLabel
                    x: 30
                    textFormat: Text.PlainText
                    anchors.verticalCenter: parent.verticalCenter
                    text: "Also delete its settings and files"
                    color: Theme.text; font.family: Theme.font; font.pixelSize: 14
                }
                MouseArea { x: 24; width: dataLabel.width + 6; height: parent.height; onClicked: removeAsk.deleteData = !removeAsk.deleteData }
            }
            Item { width: 1; height: 10 }
            Row {
                anchors.right: parent.right
                spacing: 8
                PillButton { objectName: "removeCancel"; small: true; text: "Cancel"; onClicked: removeAsk.close() }
                PillButton {
                    objectName: "removeConfirm"
                    small: true
                    kind: "primary"
                    text: "Remove"
                    onClicked: { removeAsk.close(); Hub.remove(removeAsk.appId, removeAsk.kind, removeAsk.deleteData) }
                }
            }
        }
    }
    Rectangle {
        id: confirmBar
        objectName: "confirmBar"
        property bool ok: true
        visible: false
        anchors.horizontalCenter: content.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: 24
        width: Math.min(content.width, confirmText.implicitWidth + 74)
        height: 44
        radius: Theme.innerRadius
        color: Theme.card
        border.color: Theme.line2
        z: 15
        Row {
            x: 18
            anchors.verticalCenter: parent.verticalCenter
            spacing: 10
            Icon { name: confirmBar.ok ? "check" : "info"; size: 16; color: confirmBar.ok ? Theme.ok : Theme.accentText; anchors.verticalCenter: parent.verticalCenter }
            Text { textFormat: Text.PlainText; id: confirmText; objectName: "confirmText"; width: Math.min(implicitWidth, confirmBar.width - 64); elide: Text.ElideRight; color: Theme.text; font.family: Theme.font; font.pixelSize: 14; anchors.verticalCenter: parent.verticalCenter }
        }
        Timer { id: confirmTimer; interval: 2500; onTriggered: confirmBar.visible = false }
    }
}
