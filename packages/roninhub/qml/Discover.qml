import QtQuick
import QtQuick.Controls.Basic
import RoninHub
import RoninHub.Core

// The store's home: a featured app, category tiles and wide app cards; search results use the same cards.
Item {
    id: root
    property string searchText
    signal openApp(string appId)
    readonly property bool searching: searchText.trim().length > 0
    readonly property bool showFeatured: !searching && Hub.featured.length > 0
    readonly property int columns: Math.max(2, Math.floor((width + 14) / 300))

    // Empty, loading and error states
    Column {
        objectName: "emptyState"
        visible: Hub.state === "empty" || Hub.state === "error"
        anchors.centerIn: parent
        spacing: 10
        Text {
            textFormat: Text.PlainText
            anchors.horizontalCenter: parent.horizontalCenter
            text: "Can't load apps right now."
            color: Theme.text; font.family: Theme.font; font.pixelSize: 18; font.weight: Font.DemiBold
        }
        Text {
            textFormat: Text.PlainText
            anchors.horizontalCenter: parent.horizontalCenter
            text: "Check your internet connection."
            color: Theme.muted; font.family: Theme.font; font.pixelSize: 14
        }
        Item { width: 1; height: 6 }
        PillButton {
            objectName: "tryAgain"
            anchors.horizontalCenter: parent.horizontalCenter
            kind: "primary"
            text: "Try again"
            onClicked: Hub.retry()
        }
    }
    Text {
        textFormat: Text.PlainText
        visible: Hub.state === "loading"
        anchors.centerIn: parent
        text: "Loading apps..."
        color: Theme.muted; font.family: Theme.font; font.pixelSize: 14
    }

    GridView {
        id: grid
        objectName: "appGrid"
        visible: Hub.state === "ready"
        anchors.fill: parent
        clip: true
        // Each cell keeps a 14 px gap on its right; the last one ends 14 px short of the edge.
        cellWidth: Math.floor(width / root.columns)
        cellHeight: 102
        boundsBehavior: Flickable.StopAtBounds
        ScrollBar.vertical: ScrollBar {}
        model: root.searching ? Hub.searchResults : Hub.discover
        // The header grows when the featured banner and categories arrive; until the person scrolls,
        // keep showing the top of it rather than the first row of apps.
        property bool scrolled: false
        onMovementStarted: scrolled = true
        onModelChanged: scrolled = false
        onOriginYChanged: if (!scrolled) contentY = originY
        delegate: Item {
            required property string appId
            required property string name
            required property string summary
            required property string icon
            required property bool installed
            required property string status
            required property int percent
            width: grid.cellWidth
            height: grid.cellHeight
            AppTile {
                x: 0; y: 0
                width: parent.width - 14
                height: parent.height - 14
                appId: parent.appId; name: parent.name; summary: parent.summary; icon: parent.icon
                installed: parent.installed; status: parent.status; percent: parent.percent
                onOpenApp: (id) => root.openApp(id)
            }
        }
        header: Column {
            width: grid.width
            spacing: 0
            Header {
                width: parent.width - 14
                title: root.searching ? "Search" : "Discover"
                subtitle: root.searching ? (Hub.searchResults.count === 0 ? "No apps match “" + root.searchText.trim() + "”"
                                                                         : "Results for “" + root.searchText.trim() + "”")
                                         : "Apps for work and play, in one place"
            }
            Item { width: 1; height: 18 }
            Hero {
                objectName: "hero"
                visible: root.showFeatured
                width: parent.width - 14
                appIds: Hub.featured
                onOpenApp: (id) => root.openApp(id)
            }
            Item { visible: root.showFeatured; width: 1; height: 24 }
            SectionTitle { visible: !root.searching; text: "Categories" }
            Item { visible: !root.searching; width: 1; height: 12 }
            Grid {
                id: tiles
                visible: !root.searching
                width: parent.width - 14
                columns: 4
                spacing: 12
                readonly property var icons: ({ "": "library", "Games": "games", "Create & Design": "create", "Develop": "develop",
                                                 "Office & Study": "office", "Chat & Social": "chat", "Music & Video": "music", "Utilities": "tools" })
                Repeater {
                    model: [""].concat(Hub.categories)
                    delegate: Rectangle {
                        required property string modelData
                        readonly property bool active: Hub.category === modelData
                        readonly property string iconName: tiles.icons[modelData] || "sparkle"
                        objectName: "category-" + (modelData === "" ? "All" : modelData)
                        width: (tiles.width - 3 * tiles.spacing) / 4
                        height: 52
                        radius: 14
                        color: active ? Theme.accentTint : catArea.containsMouse ? Theme.hover : Theme.card
                        border.color: active ? Theme.accent : Theme.line
                        Row {
                            x: 18
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: 12
                            Icon { name: parent.parent.iconName; size: 18; color: Theme.accentText; anchors.verticalCenter: parent.verticalCenter }
                            Text {
                                textFormat: Text.PlainText
                                id: catLabel
                                text: modelData === "" ? "All apps" : modelData
                                color: Theme.text
                                font.family: Theme.font; font.pixelSize: 14; font.weight: Font.DemiBold
                                anchors.verticalCenter: parent.verticalCenter
                            }
                        }
                        MouseArea { id: catArea; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: Hub.showCategory(modelData) }
                        Accessible.role: Accessible.Button
                        Accessible.name: catLabel.text
                    }
                }
            }
            Item { visible: !root.searching; width: 1; height: 26 }
            SectionTitle {
                visible: !root.searching
                text: Hub.category === "" ? "Popular on RoninOS" : Hub.category
            }
            Item { visible: !root.searching; width: 1; height: 12 }
        }
    }
}
