import QtQuick
import QtQuick.Window
import QtQuick.Controls.Basic
import RoninHub
import RoninHub.Core

// One app: what it is, which package type to install, and install / open / remove.
Flickable {
    id: root
    objectName: "appPage"
    property string appId
    signal back()
    readonly property var info: Hub.revision, Hub.app(appId)
    property string chosen: ""
    readonly property string kind: info.installedKind || chosen || info.preferredKind || ""
    readonly property bool installedChosen: info.installedKind !== "" && info.installedKind === kind
    readonly property var packages: info.packages || []
    readonly property var chosenPackage: {
        for (const p of packages) if (p.kind === kind) return p
        return packages.length ? packages[0] : {}
    }
    readonly property bool deb: installedChosen && kind === "deb"
    readonly property var addons: Hub.revision, deb ? Hub.programAddons(appId) : Hub.addons(appId)
    readonly property var details: Hub.revision, Hub.details(appId)
    readonly property var permissions: details.permissions || []
    property bool allAddons: false
    readonly property int addonsShown: allAddons ? addons.length : Math.min(addons.length, 8)
    // The others are on once installed; this one has a window size and more to choose, per game.
    readonly property var launchOptions: appId !== "com.valvesoftware.Steam" ? ({}) : ({
        "org.freedesktop.Platform.VulkanLayer.gamescope": "gamescope -W {width} -H {height} -f -- %command%"
    })
    // gamescope draws at 1280 x 720 unless it is told this screen's size
    function launchLine(addon) {
        return (addon.launch || launchOptions[addon.id] || "").replace("{width}", Math.round(Screen.width * Screen.devicePixelRatio))
                                                              .replace("{height}", Math.round(Screen.height * Screen.devicePixelRatio))
    }
    onAppIdChanged: { contentY = 0; chosen = ""; allAddons = false; Hub.readAddons(appId); Hub.readDetails(appId) }
    contentHeight: column.height + 8
    clip: true
    boundsBehavior: Flickable.StopAtBounds
    ScrollBar.vertical: ScrollBar {}

    Column {
        id: column
        width: root.width - 14
        spacing: 16
        Entrance { page: root; column: column }
        Header {
            width: parent.width
            back: true
            readonly property string category: (info.categories || []).length ? info.categories[0] : ""
            title: category || "Discover"
            subtitle: category ? "Discover" : ""
            onBackClicked: root.back()
        }
        Frame {
            width: parent.width
            padding: 20
            Item {
                width: parent.width
                height: 80
                Row {
                    spacing: 20
                    AppIcon { appId: root.appId; name: info.name || ""; source: info.icon || ""; size: 80 }
                    Column {
                        spacing: 6
                        anchors.verticalCenter: parent.verticalCenter
                        width: Math.max(0, root.width - 14 - 50 - 100 - 20 - actions.width)   // all but the icon and the buttons
                        Text { textFormat: Text.PlainText; objectName: "appName"; text: info.name || ""; color: Theme.text; font.family: Theme.font; font.pixelSize: 26; font.weight: Font.DemiBold }
                        Text {
                            textFormat: Text.PlainText
                            width: parent.width
                            elide: Text.ElideRight
                            text: (info.summary || "") + (info.developer ? " · " + info.developer : "")
                            color: Theme.muted; font.family: Theme.font; font.pixelSize: 14
                        }
                        Row {
                            id: chips
                            objectName: "chips"
                            spacing: 6
                            Row {
                                id: facts
                                spacing: 6
                                Chip {
                                    id: maker
                                    objectName: "makerChip"
                                    visible: root.chosenPackage.verified === true
                                    text: "Verified maker"
                                    iconName: "check"
                                    textColor: Theme.ok
                                    fill: Theme.okTint
                                }
                                // under About too: in a narrow window a long one would go under the buttons
                                Chip {
                                    objectName: "licenceChip"
                                    visible: text !== "" && (maker.visible ? maker.implicitWidth + 6 : 0) + implicitWidth + 6 + format.implicitWidth <= chips.parent.width
                                    text: info.license || ""
                                }
                                Chip { id: format; text: root.kind === "deb" ? ".deb" : "Flatpak" }
                            }
                            // so would this one; Open and Remove say it too
                            Chip {
                                objectName: "installedChip"
                                visible: info.installedKind !== "" && facts.width + chips.spacing + implicitWidth <= chips.parent.width
                                text: "Installed"
                                iconName: "check"
                                textColor: Theme.ok
                                fill: Theme.okTint
                            }
                        }
                    }
                }
                Column {
                    id: actions
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 8
                    // as wide with Cancel as without it: nothing moves when it can no longer be cancelled
                    Row {
                        anchors.right: parent.right
                        spacing: 8
                        visible: info.status === "running" || info.status === "waiting"
                        ProgressPill {
                            objectName: "progress"
                            width: cancelButton.visible ? 220 - parent.spacing - cancelButton.width : 220
                            percent: info.percent || 0
                            text: info.cancelling ? "Cancelling..." : info.status === "waiting" ? "Waiting..." : (info.installedKind ? "Removing" : "Installing") + " · " + (info.percent || 0) + "%"
                        }
                        PillButton {
                            id: cancelButton
                            objectName: "cancelButton"
                            height: 40   // the bar's
                            visible: info.cancellable === true
                            small: true
                            text: "Cancel"
                            Accessible.name: (info.installedKind ? "Cancel removing " : "Cancel installing ") + (info.name || "")
                            onClicked: Hub.cancel(root.appId)
                        }
                    }
                    PillButton {
                        objectName: "installButton"
                        visible: !info.status && !root.installedChosen
                        kind: "primary"
                        text: "Install"
                        width: 140
                        onClicked: Hub.install(root.appId, root.kind)
                    }
                    // with the platform it runs on, when this PC hasn't got it yet; about: its languages and codecs aren't counted
                    Text {
                        objectName: "downloadSize"
                        textFormat: Text.PlainText
                        readonly property var takes: root.kind === "deb" ? root.chosenPackage : root.details
                        visible: !info.status && !root.installedChosen && (takes.download || 0) > 0
                        anchors.right: parent.right
                        width: 140
                        horizontalAlignment: Text.AlignHCenter
                        text: "About " + Theme.size(takes.download || 0) + " download" + ((takes.disk || 0) > 0 ? "\n" + Theme.size(takes.disk) + " on the disk" : "")
                        color: Theme.muted; font.family: Theme.font; font.pixelSize: 12
                    }
                    Row {
                        visible: !info.status && root.installedChosen
                        spacing: 8
                        PillButton { objectName: "openButton"; kind: "primary"; text: Hub.opening === root.appId ? "Opening…" : "Open"; enabled: Hub.opening !== root.appId; onClicked: Hub.open(root.appId, root.kind) }
                        PillButton { objectName: "removeButton"; kind: "ghost"; text: "Remove"; visible: Hub.removable(root.appId, root.kind); onClicked: window.askRemove(root.appId, root.kind, root.info.name || root.appId) }
                        // part of RoninOS (RoninHub itself): kept, never removed from here, as in the Library
                        // (audit 20 Dec: its Remove did nothing and said nothing)
                        Text {
                            objectName: "partOfRoninOS"
                            textFormat: Text.PlainText
                            visible: !Hub.removable(root.appId, root.kind)
                            anchors.verticalCenter: parent.verticalCenter
                            text: "Part of RoninOS"
                            color: Theme.meta; font.family: Theme.font; font.pixelSize: 13
                        }
                    }
                }
            }
        }
        // Installed, and nobody maintains it any more.
        Rectangle {
            id: abandoned
            readonly property var end: info.abandoned || {}
            objectName: "abandoned"
            visible: (end.text || "") !== ""
            width: parent.width
            height: Math.max(56, abandonedText.height + 28)
            radius: Theme.innerRadius
            color: Theme.warnTint
            border.color: Theme.warnLine
            Icon { x: 18; name: "info"; size: 18; color: Theme.warn; anchors.verticalCenter: parent.verticalCenter }
            Column {
                id: abandonedText
                x: 48
                anchors.verticalCenter: parent.verticalCenter
                width: parent.width - 48 - 18 - (replacementButton.visible ? replacementButton.width + 16 : 0)
                spacing: 2
                Text { textFormat: Text.PlainText; width: parent.width; wrapMode: Text.WordWrap; text: (info.name || "This app") + " is no longer maintained"; color: Theme.text; font.family: Theme.font; font.pixelSize: 14; font.weight: Font.DemiBold }
                Text { textFormat: Text.PlainText; width: parent.width; wrapMode: Text.WordWrap; text: abandoned.end.text || ""; color: Theme.text; font.family: Theme.font; font.pixelSize: 13 }
            }
            PillButton {
                id: replacementButton
                objectName: "replacementButton"
                visible: (abandoned.end.replacement || "") !== ""
                anchors.right: parent.right
                anchors.rightMargin: 12
                anchors.verticalCenter: parent.verticalCenter
                small: true
                text: "See " + (abandoned.end.replacementName || "")
                onClicked: window.openApp(abandoned.end.replacement)
            }
        }
        ScreenshotGallery {
            width: parent.width
            appId: root.appId
            shots: info.screenshots || []
        }
        PackageTypeChoice {
            width: parent.width
            visible: root.packages.length > 1
            packages: root.packages
            chosen: root.kind
            locked: info.installedKind || ""
            onChoose: (k) => root.chosen = k
        }
        // What this app can be given: only what works with the version installed, and that version of it.
        Frame {
            objectName: "addons"
            visible: root.addons.length > 0
            width: parent.width
            title: "Add-ons"
            note: "Extras that work with " + (info.name || "this app")
            Column {
                width: parent.width
                Repeater {
                    model: root.addonsShown   // a count: installing one doesn't draw them all again
                    delegate: Item {
                        id: addonRow
                        required property int index
                        readonly property var addon: root.addons[index] || {}
                        readonly property string launch: addon.installed ? root.launchLine(addon) : ""
                        readonly property string note: addon.note || (launch !== "" && !root.deb ? "With an Nvidia card, some games have problems in it." : "")
                        objectName: "addon-" + (addon.id || "")
                        width: parent.width
                        height: Math.max(60, addonText.height + 24)
                        Rectangle { visible: addonRow.index > 0; width: parent.width; height: 1; color: Theme.line }
                        Column {
                            id: addonText
                            x: 16
                            anchors.verticalCenter: parent.verticalCenter
                            width: parent.width - 32 - 112
                            spacing: 3
                            Text { textFormat: Text.PlainText; width: parent.width; elide: Text.ElideRight; text: addonRow.addon.name || ""; color: Theme.text; font.family: Theme.font; font.pixelSize: 14; font.weight: Font.DemiBold }
                            Text { textFormat: Text.PlainText; visible: text !== ""; width: parent.width; wrapMode: Text.WordWrap; maximumLineCount: 2; elide: Text.ElideRight; text: addonRow.addon.summary || ""; color: Theme.muted; font.family: Theme.font; font.pixelSize: 13 }
                            Text { objectName: "addonNote"; textFormat: Text.PlainText; visible: addonRow.note !== ""; width: parent.width; wrapMode: Text.WordWrap; text: addonRow.note; color: Theme.meta; font.family: Theme.font; font.pixelSize: 12 }
                            Text { visible: addonRow.launch !== ""; topPadding: 6; bottomPadding: 3; textFormat: Text.PlainText; width: parent.width; wrapMode: Text.WordWrap; text: "For each game you want it in: Steam, the game's Properties, Launch Options"; color: Theme.meta; font.family: Theme.font; font.pixelSize: 12 }
                            CopyLine { objectName: "addonLaunch"; visible: addonRow.launch !== ""; width: parent.width; line: addonRow.launch }
                        }
                        Item {
                            anchors.right: parent.right
                            anchors.rightMargin: 16
                            anchors.verticalCenter: parent.verticalCenter
                            width: 96; height: 34
                            StopWaiting {
                                id: addonStop
                                objectName: "addonCancel"
                                anchors.fill: parent
                                job: addonRow.addon.id || ""
                                what: (addonRow.addon.installed ? "removing " : "installing ") + (addonRow.addon.name || "")
                            }
                            PillButton {
                                objectName: "addonButton"
                                anchors.fill: parent
                                visible: !addonRow.addon.status && !addonRow.addon.automatic
                                small: true
                                kind: addonRow.addon.installed ? "secondary" : "primary"
                                text: addonRow.addon.installed ? "Remove" : "Install"
                                Accessible.name: text + " " + (addonRow.addon.name || "")
                                onClicked: root.deb ? Hub.changeProgramAddon(root.appId, addonRow.addon.id, !addonRow.addon.installed) : addonRow.addon.installed ? Hub.removeAddon(root.appId, addonRow.addon.id) : Hub.installAddon(root.appId, addonRow.addon.id)
                            }
                            ProgressPill {
                                anchors.fill: parent
                                visible: (addonRow.addon.status || "") !== "" && !addonStop.visible
                                percent: addonRow.addon.percent || 0
                                fontSize: 13
                                text: addonRow.addon.status === "waiting" ? "Waiting" : (addonRow.addon.percent || 0) + "%"
                            }
                            Text {
                                textFormat: Text.PlainText
                                visible: !addonRow.addon.status && addonRow.addon.automatic === true
                                anchors.right: parent.right
                                anchors.verticalCenter: parent.verticalCenter
                                text: "Included"
                                color: Theme.ok; font.family: Theme.font; font.pixelSize: 13; font.weight: Font.DemiBold
                            }
                        }
                    }
                }
                Item {
                    visible: root.addons.length > root.addonsShown
                    width: parent.width
                    height: 54
                    Rectangle { width: parent.width; height: 1; color: Theme.line }
                    PillButton { objectName: "allAddons"; anchors.centerIn: parent; small: true; kind: "ghost"; text: "Show all " + root.addons.length; onClicked: root.allAddons = true }
                }
            }
        }
        // Who made this package and what it may do, before installing it and after.
        Frame {
            objectName: "safety"
            width: parent.width
            title: "Safety"
            note: root.kind === "deb" ? "" : "What it can do on your PC"
            padding: 16
            Column {
                width: parent.width
                spacing: 10
                Row {
                    width: parent.width
                    spacing: 10
                    Icon { name: root.chosenPackage.verified || root.kind === "deb" ? "check" : "info"; size: 16; color: root.chosenPackage.verified || root.kind === "deb" ? Theme.ok : Theme.warn }
                    Text { objectName: "publisher"; textFormat: Text.PlainText; width: parent.width - 26; wrapMode: Text.WordWrap; text: root.chosenPackage.publisher || ""; color: Theme.text; font.family: Theme.font; font.pixelSize: 14; font.weight: Font.DemiBold }
                }
                Grid {
                    id: permissionGrid
                    objectName: "permissions"
                    visible: root.kind !== "deb" && root.permissions.length > 0
                    width: parent.width
                    columns: width > 640 ? 2 : 1
                    columnSpacing: 20
                    rowSpacing: 10
                    Repeater {
                        model: root.permissions
                        delegate: Row {
                            required property string modelData
                            width: (permissionGrid.width - (permissionGrid.columns - 1) * permissionGrid.columnSpacing) / permissionGrid.columns
                            spacing: 10
                            Item { width: 16; height: 16; Rectangle { anchors.centerIn: parent; width: 5; height: 5; radius: 2.5; color: Theme.meta } }
                            Text { textFormat: Text.PlainText; width: parent.width - 26; wrapMode: Text.WordWrap; text: modelData; color: Theme.muted; font.family: Theme.font; font.pixelSize: 14 }
                        }
                    }
                }
                Text {
                    objectName: "permissionsNote"
                    textFormat: Text.PlainText
                    visible: text !== ""
                    leftPadding: 26
                    width: parent.width
                    wrapMode: Text.WordWrap
                    text: root.kind === "deb" ? "It installs into the system, so it isn't kept apart from the rest of your PC."
                        : root.details.known === undefined ? "Checking what it can do..."
                        : !root.details.known ? "Couldn't check what it can do. Check your internet connection."
                        : root.permissions.length === 0 ? "Nothing beyond its own sandbox" : ""
                    color: Theme.muted; font.family: Theme.font; font.pixelSize: 14
                }
            }
        }
        Frame {
            objectName: "whatsNew"
            visible: root.kind === "flatpak" && (info.news || "") !== ""
            width: parent.width
            title: "What's new" + (info.newsVersion ? " in " + info.newsVersion : "")
            note: info.newsDate || ""
            Text {
                width: parent.width
                padding: 16
                text: (info.news || "").replace(/<\/p>\s*$/, "")
                textFormat: Text.StyledText   // styled on purpose: safeDescription, as below
                wrapMode: Text.WordWrap
                color: Theme.muted; font.family: Theme.font; font.pixelSize: 14
                lineHeight: 1.35
            }
        }
        Frame {
            width: parent.width
            title: "About"
            Column {
                width: parent.width
                Text {
                    width: parent.width
                    padding: 16
                    text: (info.description || info.summary || "").replace(/<\/p>\s*$/, "")   // a last paragraph that is closed leaves an empty line
                    textFormat: Text.StyledText   // styled on purpose: safeDescription keeps only p, ul, ol, li, em, code
                    wrapMode: Text.WordWrap
                    color: Theme.muted; font.family: Theme.font; font.pixelSize: 14
                    lineHeight: 1.35
                }
                Rectangle { width: parent.width; height: 1; color: Theme.line }
                Row {
                    width: parent.width
                    Repeater {
                        model: [
                            { label: "Version", value: root.chosenPackage.version || "—" },
                            { label: "Developer", value: info.developer || "—" },
                            { label: "Licence", value: info.license || "—" },
                            { label: "Category", value: (info.categories || []).length ? info.categories[0] : "—" }
                        ]
                        delegate: Item {
                            required property var modelData
                            required property int index
                            width: parent.width / 4
                            height: 64
                            Rectangle { visible: index > 0; width: 1; height: parent.height; color: Theme.line }
                            Column {
                                x: 16
                                anchors.verticalCenter: parent.verticalCenter
                                width: parent.width - 28
                                spacing: 2
                                Text { textFormat: Text.PlainText; text: modelData.label; color: Theme.muted; font.family: Theme.font; font.pixelSize: 12 }
                                Text { textFormat: Text.PlainText; width: parent.width; elide: Text.ElideRight; text: modelData.value; color: Theme.text; font.family: Theme.font; font.pixelSize: 14; font.weight: Font.DemiBold }
                            }
                        }
                    }
                }
            }
        }
    }
}
