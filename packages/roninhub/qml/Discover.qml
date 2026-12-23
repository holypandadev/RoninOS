import QtQuick
import QtQuick.Controls.Basic
import RoninHub
import RoninHub.Core

// The store's home: a featured app, the categories in a strip, and the apps, each with its Install or
// Open. Searching is in the palette (Ctrl K).
Item {
    id: root
    signal openApp(string appId)
    readonly property bool showFeatured: Hub.featured.length > 0
    readonly property int columns: Math.max(1, Math.floor(width / 460))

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
        // The apps sit in one frame, drawn behind them: 5 px of tray on each side, 14 px of gutter on the right.
        readonly property real frameWidth: width - 14
        readonly property int titleHeight: 44
        cellWidth: Math.floor((frameWidth - 12) / root.columns)
        cellHeight: 70
        boundsBehavior: Flickable.StopAtBounds
        ScrollBar.vertical: ScrollBar {}
        model: Hub.discover
        // The header grows when the featured banner and categories arrive; until the person scrolls,
        // keep showing the top of it rather than the first row of apps.
        property bool scrolled: false
        onMovementStarted: scrolled = true
        onModelChanged: scrolled = false
        onOriginYChanged: if (!scrolled) contentY = originY
        delegate: Item {
            required property int index
            required property string appId
            required property string name
            required property string summary
            required property string icon
            required property bool installed
            required property string status
            required property int percent
            width: grid.cellWidth
            height: grid.cellHeight
            Rectangle { visible: index >= root.columns; x: 6; width: parent.width; height: 1; color: Theme.line }
            Rectangle { visible: index % root.columns > 0; x: 6; width: 1; height: parent.height; color: Theme.line }
            AppTile {
                x: 6
                width: parent.width
                height: parent.height
                appId: parent.appId; name: parent.name; summary: parent.summary; icon: parent.icon
                installed: parent.installed; status: parent.status; percent: parent.percent
                onOpenApp: (id) => root.openApp(id)
            }
        }
        Rectangle {
            parent: grid.contentItem
            objectName: "appFrame"
            z: -1
            visible: grid.count > 0
            y: -grid.titleHeight
            width: grid.frameWidth
            height: grid.titleHeight + Math.ceil(grid.count / root.columns) * grid.cellHeight + 6
            radius: Theme.radius
            color: Theme.card
            border.color: Theme.line
            SectionTitle {
                x: 19
                height: grid.titleHeight
                verticalAlignment: Text.AlignVCenter
                text: Hub.category === "" ? "Popular on RoninOS" : Hub.category
            }
            Rectangle {
                x: 5
                y: grid.titleHeight - 1
                width: parent.width - 10
                height: parent.height - y - 5
                radius: Theme.innerRadius
                color: Theme.inner
                border.color: Theme.line
            }
        }
        footer: Item { width: 1; height: 24 }
        header: Column {
            id: head
            width: grid.width
            bottomPadding: 16 + grid.titleHeight
            spacing: 16
            Entrance { page: root; column: head }
            Header {
                width: parent.width - 14
                title: "Discover"
                subtitle: "Apps for work and play, in one place"
            }
            Hero {
                objectName: "hero"
                visible: root.showFeatured
                width: parent.width - 14
                appIds: Hub.featured
                onOpenApp: (id) => root.openApp(id)
            }
            Segmented {
                objectName: "categories"
                width: parent.width - 14
                fill: true
                prefix: "category-"
                options: [{ key: "", name: "All", label: "All apps" }].concat(Hub.categories.map(c => ({ key: c, label: c })))
                current: Hub.category
                onPicked: (key) => Hub.showCategory(key)
            }
        }
    }
}
