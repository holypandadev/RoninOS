import QtQuick
import QtQuick.Controls.Basic
import RoninHub
import RoninHub.Core

// Plugins & Themes: Dux Shell's public registry, only what runs on RoninOS. The same plugins and
// themes show in Dux Shell's own settings.
Item {
    id: root
    objectName: "extrasPage"
    property string tab: "plugins"
    property string filter: "all"       // all, installed, or a category
    readonly property string words: find.text.trim().toLowerCase()
    readonly property bool ready: Extras.state === "ready"
    readonly property var plugins: Extras.plugins.filter(p => (filter === "all" || (filter === "installed" ? p.installed : p.category === filter)) && matches(p))
    readonly property var themes: Extras.themes.filter(t => matches(t))
    readonly property int found: tab === "plugins" ? plugins.length : themes.length
    readonly property int installedCount: Extras.plugins.filter(p => p.installed).length

    function matches(entry) {
        return words === "" || (entry.name + " " + entry.author + " " + entry.description).toLowerCase().includes(words)
    }
    function categoryLabel(key) {
        return ({ appearance: "Appearance", media: "Media", monitoring: "Monitoring", networking: "Networking",
                  productivity: "Productivity", system: "System", utilities: "Utilities", other: "Other" })[key]
    }
    function show(id) {
        details.pluginId = id
        details.open()
    }

    onVisibleChanged: if (visible) Extras.refresh()
    Component.onCompleted: if (visible) Extras.refresh()
    onInstalledCountChanged: if (installedCount === 0 && filter === "installed") filter = "all"

    // A plugin's picture, or the plugin mark while there is none.
    component Shot: Rectangle {
        id: shot
        property string source
        property color behind: Theme.inner
        property int iconSize: 18
        radius: 8
        color: Theme.control
        Icon { visible: picture.status !== Image.Ready; anchors.centerIn: parent; name: "addons"; size: shot.iconSize; color: Theme.muted }
        Image {
            id: picture
            anchors.fill: parent
            source: shot.source
            sourceSize.width: 1000
            fillMode: Image.PreserveAspectCrop
            asynchronous: true
            mipmap: true
        }
        Corners { visible: picture.status === Image.Ready; radius: shot.radius; color: shot.behind }
    }

    Column {
        id: top
        width: root.width - 14
        spacing: 16
        bottomPadding: 16
        Header {
            width: parent.width
            title: "Plugins & Themes"
            subtitle: "Add-ons and colours for your desktop, made by the community"
            Segmented {
                objectName: "extrasTabs"
                prefix: "extras-"
                options: [{ key: "plugins", label: "Plugins" }, { key: "themes", label: "Themes" }]
                current: root.tab
                onPicked: (key) => { root.tab = key; find.text = "" }
            }
        }
        Segmented {
            objectName: "extrasCategories"
            visible: root.tab === "plugins" && root.ready
            width: parent.width
            fill: true
            prefix: "extrasCategory-"
            options: [{ key: "all", label: "All" }, { key: "installed", label: "Installed", visible: root.installedCount > 0 }].concat(
                ["appearance", "media", "monitoring", "networking", "productivity", "system", "utilities", "other"].map(
                    c => ({ key: c, label: root.categoryLabel(c), visible: Extras.plugins.some(p => p.category === c) })))
            current: root.filter
            onPicked: (key) => root.filter = key
        }
    }
    Entrance { page: root; column: top }

    Frame {
        fills: true
        anchors.top: top.bottom
        anchors.bottom: parent.bottom
        width: root.width - 14
        title: root.tab === "themes" ? "Themes" : root.filter === "all" ? "Works on RoninOS" : root.filter === "installed" ? "Installed" : root.categoryLabel(root.filter)
        note: !root.ready ? "" : root.tab === "themes" ? "Changes the colours of the bar, the dock and the menus" : root.plugins.length === 1 ? "1 plugin" : root.plugins.length + " plugins"
        trailing: TextField {
            id: find
            objectName: "extrasFind"
            visible: root.ready
            width: Math.min(230, root.width * 0.34)
            height: 34
            leftPadding: 34
            placeholderText: root.tab === "themes" ? "Find a theme" : "Find a plugin"
            placeholderTextColor: Theme.meta
            color: Theme.text
            font.family: Theme.font
            font.pixelSize: 13
            Accessible.name: placeholderText
            background: Rectangle { radius: Theme.controlRadius; color: Theme.control; border.width: find.activeFocus ? 1 : 0; border.color: Theme.accentText }
            Icon { name: "search"; size: 15; color: Theme.muted; x: 11; anchors.verticalCenter: parent.verticalCenter }
        }

        GridView {
            id: grid
            objectName: "pluginGrid"
            visible: root.ready && root.tab === "plugins"
            anchors.fill: parent
            clip: true
            readonly property int columns: Math.max(1, Math.floor(width / 460))
            cellWidth: Math.floor(width / columns)
            cellHeight: 76
            boundsBehavior: Flickable.StopAtBounds
            ScrollBar.vertical: ScrollBar {}
            // a count, not the list: installing one keeps the place in the list
            model: root.plugins.length
            Connections {
                target: root
                function onFilterChanged() { grid.positionViewAtBeginning() }
                function onWordsChanged() { grid.positionViewAtBeginning() }
            }
            delegate: Item {
                id: row
                required property int index
                readonly property var plugin: root.plugins[index] || {}
                readonly property bool working: Extras.working !== "" && Extras.working === plugin.id
                readonly property bool removing: working && Extras.removing
                objectName: "plugin-" + (plugin.id || "")
                width: grid.cellWidth
                height: grid.cellHeight
                Rectangle { visible: row.index >= grid.columns; width: parent.width; height: 1; color: Theme.line }
                Rectangle { visible: row.index % grid.columns > 0; width: 1; height: parent.height; color: Theme.line }
                Rectangle { anchors.fill: parent; anchors.margins: 4; radius: 9; color: area.containsMouse ? Theme.rowHover : "transparent" }
                MouseArea {
                    id: area
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.show(row.plugin.id)
                }
                Shot {
                    id: thumb
                    x: 14
                    anchors.verticalCenter: parent.verticalCenter
                    width: 68; height: 46
                    source: row.plugin.thumb || ""
                    behind: area.containsMouse ? Theme.rowHover : Theme.inner
                }
                Column {
                    anchors.left: thumb.right
                    anchors.leftMargin: 14
                    anchors.right: act.left
                    anchors.rightMargin: 14
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 2
                    Text { textFormat: Text.PlainText; width: parent.width; elide: Text.ElideRight; text: row.plugin.name || ""; color: Theme.text; font.family: Theme.font; font.pixelSize: 15; font.weight: Font.DemiBold }
                    Text { textFormat: Text.PlainText; width: parent.width; elide: Text.ElideRight; text: row.plugin.description || row.plugin.author || ""; color: Theme.muted; font.family: Theme.font; font.pixelSize: 13 }
                }
                Item {
                    id: act
                    anchors.right: parent.right
                    anchors.rightMargin: 14
                    anchors.verticalCenter: parent.verticalCenter
                    width: 84; height: 34
                    // off while a plugin goes in or out: a click on them stays here, and doesn't open the details
                    MouseArea { anchors.fill: parent; enabled: row.plugin.canSwitch === true || !row.plugin.installed }
                    StopWaiting {
                        id: pluginStop
                        objectName: "pluginCancel"
                        anchors.fill: parent
                        job: row.working || row.removing ? Hub.waitingProgram : ""
                        what: (row.removing ? "removing " : "installing ") + (row.plugin.name || "")
                    }
                    PillButton {
                        objectName: "pluginInstall"
                        anchors.fill: parent
                        visible: (!row.plugin.installed || row.removing) && !pluginStop.visible
                        small: true
                        kind: "primary"
                        enabled: Extras.working === ""
                        text: row.removing ? "Removing…" : row.working ? "Installing…" : "Install"
                        leftPadding: 6; rightPadding: 6
                        Accessible.name: text + " " + (row.plugin.name || "")
                        onClicked: row.plugin.official || Extras.agreed ? Extras.installPlugin(row.plugin.id) : root.show(row.plugin.id)
                    }
                    Toggle {
                        objectName: "pluginToggle"
                        visible: row.plugin.installed === true && row.plugin.canSwitch === true && !row.removing
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        enabled: Extras.working === ""
                        checked: row.plugin.on === true
                        Accessible.name: row.plugin.name || ""
                        onSwitched: (on) => Extras.setPluginOn(row.plugin.id, on)
                    }
                    Text {
                        textFormat: Text.PlainText
                        visible: row.plugin.installed === true && !row.plugin.canSwitch && !row.removing
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        text: "Installed"
                        color: Theme.ok; font.family: Theme.font; font.pixelSize: 13; font.weight: Font.DemiBold
                    }
                }
            }
        }

        GridView {
            id: themeGrid
            objectName: "themeGrid"
            visible: root.ready && root.tab === "themes"
            anchors.fill: parent
            anchors.margins: 8
            clip: true
            readonly property int columns: Math.max(2, Math.floor(width / 230))
            cellWidth: Math.floor(width / columns)
            cellHeight: Math.round((cellWidth - 20) * 0.56) + 66
            boundsBehavior: Flickable.StopAtBounds
            ScrollBar.vertical: ScrollBar {}
            model: root.themes.length
            delegate: Item {
                id: cell
                required property int index
                readonly property var theme: root.themes[index] || {}
                readonly property var c: (Theme.light ? theme.light : theme.dark) || {}
                width: themeGrid.cellWidth
                height: themeGrid.cellHeight
                AbstractButton {
                    id: card
                    objectName: "theme-" + (cell.theme.id || "")
                    anchors.fill: parent
                    anchors.margins: 4
                    padding: 0
                    hoverEnabled: true
                    focusPolicy: Qt.StrongFocus
                    Accessible.role: Accessible.RadioButton
                    Accessible.name: cell.theme.name || ""
                    Accessible.checked: cell.theme.current === true
                    onClicked: if (!cell.theme.current) Extras.useTheme(cell.theme.id)
                    background: Rectangle {
                        id: back
                        radius: 10
                        color: cell.theme.current ? Theme.card : card.hovered ? Theme.hover : Theme.inner
                        border.width: cell.theme.current || card.visualFocus ? 1.5 : 0
                        border.color: cell.theme.current ? Theme.accent : Theme.accentText
                    }
                    contentItem: Item {
                        // a small desktop in the theme's own colours: the bar, a menu, the dock
                        Rectangle {
                            id: mini
                            x: 6; y: 6
                            width: parent.width - 12
                            height: parent.height - 64
                            radius: 7
                            readonly property color base: cell.c.background || cell.c.surface || Theme.control
                            readonly property color panel: cell.c.surfaceContainer || cell.c.surface || base
                            readonly property color raised: cell.c.surfaceContainerHigh || cell.c.outline || panel
                            readonly property color ink: cell.c.surfaceText || Theme.text
                            readonly property color main: cell.c.primary || Theme.accent
                            color: base
                            border.color: Theme.line2
                            Rectangle {
                                x: 7; y: 7; width: parent.width - 14; height: 13; radius: 5; color: mini.panel
                                Rectangle { x: 4; anchors.verticalCenter: parent.verticalCenter; width: 18; height: 6; radius: 3; color: mini.main }
                                Rectangle { anchors.centerIn: parent; width: 26; height: 4; radius: 2; color: mini.ink }
                                Rectangle { anchors.right: parent.right; anchors.rightMargin: 5; anchors.verticalCenter: parent.verticalCenter; width: 14; height: 4; radius: 2; color: cell.c.secondary || mini.main }
                            }
                            Rectangle {
                                x: 7; y: 27; width: parent.width * 0.46; height: parent.height - 34; radius: 6; color: mini.panel
                                Column {
                                    x: 7; y: 8
                                    width: parent.width - 14
                                    spacing: 6
                                    Rectangle { width: parent.width * 0.7; height: 5; radius: 2.5; color: mini.ink }
                                    Rectangle { width: parent.width * 0.9; height: 4; radius: 2; color: cell.c.surfaceVariantText || mini.ink; opacity: 0.6 }
                                    Rectangle { width: parent.width * 0.5; height: 11; radius: 5; color: mini.main }
                                }
                            }
                            Row {
                                anchors.right: parent.right; anchors.rightMargin: 9
                                anchors.bottom: parent.bottom; anchors.bottomMargin: 9
                                spacing: 4
                                Repeater { model: [mini.main, cell.c.secondary || mini.main, mini.raised]; Rectangle { required property color modelData; width: 13; height: 13; radius: 4; color: modelData } }
                            }
                        }
                        Text {
                            id: themeName
                            textFormat: Text.PlainText
                            x: 10
                            anchors.top: mini.bottom
                            anchors.topMargin: 9
                            width: parent.width - 20 - (cell.theme.current || cell.theme.installed ? 72 : 0)
                            elide: Text.ElideRight
                            text: cell.theme.name || ""
                            color: Theme.text; font.family: Theme.font; font.pixelSize: 14; font.weight: Font.DemiBold
                        }
                        Text {
                            textFormat: Text.PlainText
                            x: 10
                            anchors.top: themeName.bottom
                            anchors.topMargin: 2
                            width: themeName.width
                            elide: Text.ElideRight
                            text: cell.theme.current ? "In use" : cell.theme.author ? "By " + cell.theme.author : ""
                            color: Theme.muted; font.family: Theme.font; font.pixelSize: 12
                        }
                    }
                }
                PillButton {
                    objectName: "themeRemove"
                    visible: cell.theme.installed === true
                    anchors.right: parent.right; anchors.rightMargin: 10
                    anchors.bottom: parent.bottom; anchors.bottomMargin: 14
                    small: true
                    implicitHeight: 30
                    leftPadding: 8; rightPadding: 8
                    kind: "ghost"
                    text: "Remove"
                    Accessible.name: "Remove " + (cell.theme.name || "")
                    onClicked: Extras.removeTheme(cell.theme.id)
                }
            }
        }

        // reading the registry, no connection, or nothing with those words
        Column {
            objectName: "extrasEmpty"
            visible: !root.ready || root.found === 0
            anchors.centerIn: parent
            width: Math.min(420, parent.width - 40)
            spacing: 14
            Text {
                objectName: "extrasEmptyText"
                textFormat: Text.PlainText
                width: parent.width
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.WordWrap
                text: Extras.state === "error" ? "The list couldn't be loaded. Check your internet connection."
                    : !root.ready ? "Loading the list…"
                    : root.words !== "" ? "Nothing matches “" + find.text.trim() + "”"
                    : "Nothing here yet"
                color: Theme.muted; font.family: Theme.font; font.pixelSize: 14
            }
            PillButton {
                objectName: "extrasRetry"
                visible: Extras.state === "error"
                anchors.horizontalCenter: parent.horizontalCenter
                small: true
                text: "Try again"
                onClicked: Extras.retry()
            }
        }
    }

    // A plugin: its picture, what it does, what comes with it, and Install or Remove. Plugins from the
    // community run code: the first one installed goes through here, with a warning; after that it is one click.
    Popup {
        id: details
        objectName: "pluginDetails"
        property string pluginId: ""
        readonly property var plugin: Extras.plugins.find(p => p.id === pluginId) || {}
        readonly property bool working: Extras.working !== "" && Extras.working === pluginId
        parent: Overlay.overlay
        anchors.centerIn: parent
        modal: true
        focus: true   // Esc closes it
        width: parent ? Math.min(520, parent.width - 48) : 520
        height: parent ? Math.min(implicitHeight, parent.height - 80) : implicitHeight
        padding: 22
        Overlay.modal: Rectangle { color: Theme.scrim }
        background: DialogFrame {}
        contentItem: Flickable {
            implicitHeight: body.implicitHeight
            contentHeight: body.implicitHeight
            clip: true
            boundsBehavior: Flickable.StopAtBounds
            ScrollBar.vertical: ScrollBar { policy: parent.contentHeight > parent.height + 1 ? ScrollBar.AsNeeded : ScrollBar.AlwaysOff }
            Column {
                id: body
                width: parent.width
                spacing: 12
                Shot {
                    visible: (details.plugin.picture || "") !== ""
                    width: parent.width
                    height: Math.round(width * 0.5)
                    source: details.opened ? details.plugin.picture || "" : ""
                    iconSize: 28
                }
                Column {
                    width: parent.width
                    spacing: 2
                    Text { objectName: "pluginDetailsName"; textFormat: Text.PlainText; width: parent.width; wrapMode: Text.WordWrap; text: details.plugin.name || ""; color: Theme.text; font.family: Theme.font; font.pixelSize: 19; font.weight: Font.DemiBold }
                    Text { textFormat: Text.PlainText; visible: text !== ""; width: parent.width; elide: Text.ElideRight; text: details.plugin.author ? "By " + details.plugin.author : ""; color: Theme.muted; font.family: Theme.font; font.pixelSize: 13 }
                }
                Flow {
                    width: parent.width
                    spacing: 6
                    visible: children.length > 1
                    Repeater { model: details.plugin.places || []; Chip { required property string modelData; text: modelData } }
                    Chip { visible: details.plugin.official === true; text: "By Dux Shell"; textColor: Theme.ok }
                    Chip { visible: details.plugin.reviewed === true && !details.plugin.official; text: "Reviewed"; textColor: Theme.ok }
                }
                Text { textFormat: Text.PlainText; visible: text !== ""; width: parent.width; wrapMode: Text.WordWrap; text: details.plugin.description || ""; color: Theme.muted; font.family: Theme.font; font.pixelSize: 14; lineHeight: 1.2 }
                Text {
                    objectName: "pluginNeeds"
                    textFormat: Text.PlainText
                    visible: !details.plugin.installed && (details.plugin.brings || []).length > 0
                    width: parent.width; wrapMode: Text.WordWrap
                    text: "Installs with it: " + (details.plugin.brings || []).join(", ")
                    color: Theme.text; font.family: Theme.font; font.pixelSize: 13
                }
                Text {
                    objectName: "pluginTakes"
                    textFormat: Text.PlainText
                    visible: details.plugin.installed === true && (details.plugin.takes || []).length > 0
                    width: parent.width; wrapMode: Text.WordWrap
                    text: "Came with it, and goes when you remove it: " + (details.plugin.takes || []).join(", ")
                    color: Theme.muted; font.family: Theme.font; font.pixelSize: 13
                }
                Text {
                    textFormat: Text.PlainText
                    visible: details.plugin.unmaintained === true
                    width: parent.width; wrapMode: Text.WordWrap
                    text: "Its author no longer updates it."
                    color: Theme.warn; font.family: Theme.font; font.pixelSize: 13
                }
                Text {
                    objectName: "pluginWarning"
                    textFormat: Text.PlainText
                    visible: !details.plugin.installed && !details.plugin.official
                    width: parent.width; wrapMode: Text.WordWrap
                    text: "This plugin is made by someone outside RoninOS. It can run programs and read your files, so install it only if you trust it."
                    color: Theme.warn; font.family: Theme.font; font.pixelSize: 13
                }
                Item {
                    width: parent.width
                    height: 38
                    PillButton {
                        visible: (details.plugin.repo || "") !== ""
                        anchors.bottom: parent.bottom
                        small: true
                        kind: "ghost"
                        iconName: "ext"
                        text: "Source code"
                        onClicked: Qt.openUrlExternally(details.plugin.repo)
                    }
                    Row {
                        anchors.right: parent.right
                        anchors.bottom: parent.bottom
                        spacing: 8
                        PillButton { objectName: "pluginDetailsClose"; small: true; text: details.plugin.installed ? "Close" : "Cancel"; onClicked: details.close() }
                        PillButton {
                            objectName: "pluginDetailsAct"
                            small: true
                            kind: details.plugin.installed ? "secondary" : "primary"
                            enabled: Extras.working === ""
                            text: details.working && Extras.removing ? "Removing…" : details.plugin.installed ? "Remove" : details.working ? "Installing…" : "Install"
                            onClicked: {
                                const id = details.pluginId
                                const installed = details.plugin.installed
                                details.close()
                                if (installed)
                                    Extras.removePlugin(id)
                                else {
                                    if (!details.plugin.official)
                                        Extras.agree()
                                    Extras.installPlugin(id)
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
