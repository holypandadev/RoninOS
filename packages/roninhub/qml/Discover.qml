import QtQuick
import QtQuick.Controls.Basic
import RoninHub
import RoninHub.Core

// The store's home: categories, featured apps and a grid of apps; search results use the same grid.
Item {
    id: root
    property string searchText
    signal openApp(string appId)
    readonly property bool searching: searchText.trim().length > 0
    readonly property bool showFeatured: !searching && Hub.featured.count > 0
    readonly property int columns: Math.max(2, Math.floor((width + 14) / 250))

    // Empty, loading and error states
    Column {
        objectName: "emptyState"
        visible: Hub.state === "empty" || Hub.state === "error"
        anchors.centerIn: parent
        spacing: 10
        Text {
            anchors.horizontalCenter: parent.horizontalCenter
            text: "Can't load apps right now."
            color: Theme.text; font.family: Theme.font; font.pixelSize: 18; font.weight: Font.DemiBold
        }
        Text {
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
        cellHeight: 126
        boundsBehavior: Flickable.StopAtBounds
        ScrollBar.vertical: ScrollBar {}
        model: root.searching ? Hub.searchResults : Hub.discover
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
            Flow {
                visible: !root.searching
                width: parent.width - 14
                spacing: 6
                Repeater {
                    model: [""].concat(Hub.categories)
                    delegate: Rectangle {
                        required property string modelData
                        readonly property bool active: Hub.category === modelData
                        objectName: "category-" + (modelData === "" ? "All" : modelData)
                        height: 32
                        width: catLabel.implicitWidth + 28
                        radius: 16
                        color: active ? Theme.text : catArea.containsMouse ? Theme.hover : "transparent"
                        border.color: active ? Theme.text : Theme.line2
                        Text {
                            id: catLabel
                            anchors.centerIn: parent
                            text: modelData === "" ? "All" : modelData
                            color: active ? Theme.bg : Theme.text
                            font.family: Theme.font; font.pixelSize: 13; font.weight: Font.Medium
                        }
                        MouseArea { id: catArea; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: Hub.showCategory(modelData) }
                        Accessible.role: Accessible.Button
                        Accessible.name: catLabel.text
                    }
                }
            }
            Item { visible: !root.searching; width: 1; height: 18 }
            Row {
                visible: root.showFeatured
                width: parent.width - 14
                spacing: 14
                Repeater {
                    model: Hub.featured
                    delegate: Rectangle {
                        required property string appId
                        required property string name
                        required property string summary
                        required property string icon
                        required property string status
                        required property int percent
                        readonly property var info: Hub.revision, Hub.app(appId)
                        width: (parent.width - 14) / 2
                        height: 118
                        radius: Theme.radius
                        color: featArea.containsMouse ? "#1b1b1b" : Theme.card
                        border.color: Theme.line
                        MouseArea { id: featArea; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: root.openApp(appId) }
                        Row {
                            x: 20
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: 16
                            width: parent.width - 40
                            AppIcon { id: fic; appId: parent.parent.appId; name: parent.parent.name; source: parent.parent.icon; size: 60; anchors.verticalCenter: parent.verticalCenter }
                            Column {
                                width: parent.width - fic.width - featButton.width - 32
                                anchors.verticalCenter: parent.verticalCenter
                                spacing: 3
                                Text {
                                    text: "Featured" + ((info.categories || []).length ? " \u00b7 " + info.categories[0] : "")
                                    color: Theme.accentText; font.family: Theme.font; font.pixelSize: 12; font.weight: Font.Medium
                                }
                                Text { width: parent.width; text: name; elide: Text.ElideRight; color: Theme.text; font.family: Theme.font; font.pixelSize: 20; font.weight: Font.DemiBold }
                                Text { width: parent.width; text: summary; wrapMode: Text.WordWrap; maximumLineCount: 2; elide: Text.ElideRight; color: Theme.muted; font.family: Theme.font; font.pixelSize: 13 }
                            }
                            PillButton {
                                id: featButton
                                anchors.verticalCenter: parent.verticalCenter
                                kind: info.installedKind ? "secondary" : "primary"
                                text: status === "waiting" ? "Waiting" : status === "running" ? percent + "%" : info.installedKind ? "Open" : "Install"
                                enabled: status === ""
                                onClicked: info.installedKind ? Hub.open(appId, info.installedKind) : Hub.install(appId, info.preferredKind)
                            }
                        }
                    }
                }
            }
            Item { visible: root.showFeatured; width: 1; height: 22 }
            SectionTitle {
                visible: !root.searching
                text: Hub.category === "" ? "Popular on RoninOS" : Hub.category
            }
            Item { visible: !root.searching; width: 1; height: 12 }
        }
    }
}
