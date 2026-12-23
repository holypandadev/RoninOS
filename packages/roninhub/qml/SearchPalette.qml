import QtQuick
import QtQuick.Controls.Basic
import RoninHub
import RoninHub.Core

// Ctrl K: one box for RoninHub's pages and the store's apps. Up and Down choose, Enter opens.
// Empty, it lists the pages.
Popup {
    id: root
    objectName: "searchPalette"
    property var pages: []       // the sidebar's: { page, label, icon }
    signal openApp(string appId)
    signal navigate(string page)

    // what else a page is known for
    readonly property var words: ({
        "library": "installed remove uninstall add-ons sources",
        "updates": "upgrade system software",
        "extras": "plugins themes widgets colours colors bar",
        "desktop": "look bar dock colours colors theme dark light mode snap tiling transparent animations",
        "drivers": "graphics card gpu nvidia amd intel",
        "disks": "drive mount unmount usb storage",
        "settings": "startup default apps browser password lock screen notify log in",
        "about": "version hardware kernel memory processor"
    })
    readonly property string text: field.text.trim()
    readonly property var pagesFound: {
        const q = text.toLowerCase()
        return q === "" ? pages : pages.filter(p => p.label.toLowerCase().includes(q)
                                                   || (words[p.page] || "").split(" ").some(w => w.startsWith(q)))
    }
    readonly property int count: pagesFound.length + list.count
    property int chosen: 0

    // Where the mouse was over the rows. One that shows up under a still mouse isn't chosen by it: Enter
    // opened the app that happened to be there. Only a mouse that moves chooses.
    property point mouseAt: still
    readonly property point still: Qt.point(-1, -1)
    function mouseOver(row, spot) {
        const moved = mouseAt.x >= 0 && (spot.x !== mouseAt.x || spot.y !== mouseAt.y)
        mouseAt = spot
        if (moved)
            chosen = row
    }

    function move(step) {
        if (count === 0)
            return
        chosen = (chosen + step + count) % count
        if (chosen < pagesFound.length)
            list.positionViewAtBeginning()
        else
            list.positionViewAtIndex(chosen - pagesFound.length, ListView.Contain)
    }
    function accept() {
        if (chosen < pagesFound.length) {
            const page = pagesFound[chosen].page
            close()
            navigate(page)
        } else if (chosen < count) {
            const row = list.itemAtIndex(chosen - pagesFound.length)
            if (row)
                row.go()
        }
    }

    parent: Overlay.overlay
    x: parent ? Math.round((parent.width - width) / 2) : 0
    y: parent ? Math.round(Math.min(110, parent.height * 0.12)) : 0
    width: parent ? Math.min(560, parent.width - 48) : 560
    padding: 5
    modal: true
    focus: true
    onAboutToShow: { field.text = ""; chosen = 0; mouseAt = still }
    onOpened: field.forceActiveFocus()
    onClosed: field.text = ""
    Overlay.modal: Rectangle { color: Theme.scrim }
    enter: Transition { enabled: Theme.motion; NumberAnimation { property: "opacity"; from: 0; to: 1; duration: 140; easing.type: Easing.OutCubic } }
    exit: Transition { enabled: Theme.motion; NumberAnimation { property: "opacity"; from: 1; to: 0; duration: 100 } }
    background: Rectangle { radius: Theme.radius; color: Theme.card; border.color: Theme.line2 }

    component Result: AbstractButton {
        id: row
        property string label
        property string note
        property string iconName
        property string appId
        property string iconSource
        property int at
        readonly property bool on: root.chosen === at
        height: 44
        hoverEnabled: true
        Accessible.name: label
        HoverHandler { onPointChanged: if (hovered) root.mouseOver(row.at, point.scenePosition) }
        background: Rectangle { radius: 8; color: row.on ? Theme.hover : "transparent" }
        contentItem: Item {
            Icon { visible: row.iconName !== ""; name: row.iconName; size: 18; x: 13; color: Theme.muted; anchors.verticalCenter: parent.verticalCenter }
            AppIcon { visible: row.iconName === ""; size: 28; x: 8; appId: row.appId; name: row.label; source: row.iconSource; anchors.verticalCenter: parent.verticalCenter }
            Text {
                textFormat: Text.PlainText
                x: 48
                width: parent.width - x - tag.width - 12
                anchors.verticalCenter: parent.verticalCenter
                text: row.label
                elide: Text.ElideRight
                color: Theme.text; font.family: Theme.font; font.pixelSize: 14; font.weight: Font.Medium
            }
            Text {
                id: tag
                textFormat: Text.PlainText
                anchors.right: parent.right
                anchors.rightMargin: 4
                anchors.verticalCenter: parent.verticalCenter
                text: row.note
                color: Theme.muted; font.family: Theme.font; font.pixelSize: 12
            }
        }
    }

    contentItem: Column {
        TextField {
            id: field
            objectName: "searchField"
            width: parent.width
            height: 46
            leftPadding: 42
            rightPadding: 14
            placeholderText: "Search apps and settings"
            placeholderTextColor: Theme.meta
            color: Theme.text
            font.family: Theme.font
            font.pixelSize: 16
            Accessible.name: placeholderText
            background: Item {}
            Icon { name: "search"; size: 17; color: Theme.muted; x: 14; anchors.verticalCenter: parent.verticalCenter }
            onTextChanged: {
                Hub.search(text)
                root.chosen = 0
                root.mouseAt = root.still
                list.positionViewAtBeginning()
            }
            Keys.onDownPressed: root.move(1)
            Keys.onUpPressed: root.move(-1)
            Keys.onReturnPressed: root.accept()
            Keys.onEnterPressed: root.accept()
        }
        Rectangle {
            width: parent.width
            height: Math.min(root.count === 0 ? 72 : list.contentHeight + 12, (root.parent ? root.parent.height : 600) - root.y - 46 - 10 - 32, 408)
            radius: Theme.innerRadius
            color: Theme.inner
            border.color: Theme.line
            ListView {
                id: list
                objectName: "searchResults"
                anchors.fill: parent
                anchors.margins: 6
                clip: true
                boundsBehavior: Flickable.StopAtBounds
                ScrollIndicator.vertical: ScrollIndicator {}
                model: root.text === "" ? null : Hub.searchResults
                header: Column {
                    width: list.width
                    Repeater {
                        model: root.pagesFound
                        delegate: Result {
                            required property var modelData
                            required property int index
                            objectName: "searchPage-" + modelData.page
                            width: list.width
                            at: index
                            label: modelData.label
                            iconName: modelData.icon
                            note: "Page"
                            onClicked: { const page = modelData.page; root.close(); root.navigate(page) }
                        }
                    }
                }
                delegate: Item {
                    id: found
                    required property int index
                    required property string appId
                    required property string name
                    required property string icon
                    required property bool installed
                    objectName: "searchApp-" + appId
                    function go() { const id = appId; root.close(); root.openApp(id) }
                    width: list.width
                    height: result.height
                    Result {
                        id: result
                        width: parent.width
                        at: root.pagesFound.length + found.index
                        label: found.name
                        appId: found.appId
                        iconSource: found.icon
                        note: found.installed ? "Installed" : ""
                        onClicked: found.go()
                    }
                }
            }
            Text {
                objectName: "searchEmpty"
                textFormat: Text.PlainText
                visible: root.count === 0
                anchors.centerIn: parent
                width: parent.width - 40
                horizontalAlignment: Text.AlignHCenter
                elide: Text.ElideRight
                text: "No apps match “" + root.text + "”"
                color: Theme.muted; font.family: Theme.font; font.pixelSize: 14
            }
        }
    }
}
