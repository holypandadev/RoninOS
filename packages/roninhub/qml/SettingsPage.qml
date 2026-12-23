import QtQuick
import QtQuick.Controls.Basic
import RoninHub
import RoninHub.Core

// Settings for this PC: apps that open at start, the update note, logging in, default apps.
Flickable {
    id: root
    signal confirmed(string text)
    readonly property bool twoColumns: width >= 840
    readonly property real columnWidth: twoColumns ? (page.width - 14) / 2 : page.width
    contentHeight: page.height + 24
    clip: true
    boundsBehavior: Flickable.StopAtBounds
    ScrollBar.vertical: ScrollBar {}

    onVisibleChanged: if (visible) { Disks.refresh(); PcSettings.refresh() }
    Window.onActiveChanged: if (visible && Window.active) PcSettings.refresh()  // back from Dux Shell's settings

    component Section: Item {
        property alias title: label.text
        property bool first: false
        width: root.columnWidth
        height: first ? 44 : 58
        SectionTitle { id: label; anchors.bottom: parent.bottom; anchors.bottomMargin: 10 }
    }

    Column {
        id: page
        width: root.width - 14
        spacing: 0
        Header {
            width: parent.width
            title: "Settings"
            subtitle: "For this PC and for RoninHub."
        }
        Item { width: 1; height: 14 }
        Grid {
            columns: root.twoColumns ? 2 : 1
            columnSpacing: 14
            rowSpacing: 14
            Column {
                width: root.columnWidth
                Section { first: true; title: "Open when the PC starts" }
                Card {
                    width: parent.width
                    padding: 0
                    Column {
                        width: parent.width
                        Repeater {
                            model: PcSettings.startupApps
                            delegate: SettingsRow {
                                required property var modelData
                                required property int index
                                objectName: "startup-" + modelData.id
                                first: index === 0
                                showIcon: true
                                iconSource: modelData.icon
                                appId: modelData.id
                                title: modelData.name
                                subtitle: modelData.hidden ? "Starts hidden in the tray" : "Opens its window"
                                Toggle {
                                    objectName: "startupSwitch-" + modelData.id
                                    checked: modelData.enabled
                                    Accessible.name: modelData.name
                                    onSwitched: (on) => PcSettings.setStartupEnabled(modelData.id, on)
                                }
                            }
                        }
                        AbstractButton {
                            id: addApp
                            objectName: "addStartupApp"
                            width: parent.width
                            height: 64
                            hoverEnabled: true
                            focusPolicy: Qt.StrongFocus
                            Accessible.name: "Add an app"
                            onClicked: picker.open()
                            background: Rectangle {
                                radius: Theme.radius
                                color: addApp.hovered || addApp.visualFocus ? Theme.rowHover : "transparent"
                                Rectangle { visible: PcSettings.startupApps.length > 0; width: parent.width; height: 1; color: Theme.line }
                            }
                            contentItem: Item {
                                Rectangle {
                                    id: plusBox
                                    x: 18
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: 36; height: 36; radius: 10
                                    color: "transparent"
                                    border.color: Theme.line2
                                    Icon { anchors.centerIn: parent; name: "plus"; size: 16; color: Theme.muted }
                                }
                                Text {
                                    textFormat: Text.PlainText
                                    anchors.left: plusBox.right
                                    anchors.leftMargin: 16
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: "Add an app"
                                    color: Theme.text; font.family: Theme.font; font.pixelSize: 14; font.weight: Font.DemiBold
                                }
                            }
                        }
                    }
                }
                Section { title: "Apps" }
                Card {
                    width: parent.width
                    padding: 0
                    Column {
                        width: parent.width
                        SettingsRow {
                            first: true
                            title: "Install new apps on"
                            subtitle: "Apps you already have stay where they are"
                            SelectBox {
                                objectName: "appsDisk"
                                width: Math.min(196, root.columnWidth * 0.45)
                                popupWidth: 300
                                showIcons: false
                                enabled: Disks.working === ""
                                options: Disks.appsChoices
                                current: Disks.appsDisk
                                Accessible.description: "Install new apps on"
                                onPicked: (id) => Disks.setAppsDisk(id)
                            }
                        }
                    }
                }
                Section { title: "Updates" }
                Card {
                    width: parent.width
                    padding: 0
                    Column {
                        width: parent.width
                        SettingsRow {
                            first: true
                            title: "Notify me about updates"
                            subtitle: "A note in the bar when app or RoninOS updates are ready"
                            Toggle { objectName: "switch-notifyUpdates"; checked: PcSettings.notifyUpdates; onSwitched: (on) => PcSettings.notifyUpdates = on }
                        }
                    }
                }
                Section { title: "When I log in" }
                Card {
                    width: parent.width
                    padding: 0
                    Column {
                        width: parent.width
                        SettingsRow {
                            first: true
                            title: "Log in without a password"
                            subtitle: "Goes straight to the desktop when the PC starts"
                            Toggle { objectName: "switch-autologin"; checked: PcSettings.autologin; onSwitched: (on) => PcSettings.autologin = on }
                        }
                        SettingsRow {
                            title: "Lock the screen after"
                            subtitle: "When the PC has not been used"
                            SelectBox {
                                objectName: "lockTime"
                                width: 160
                                showIcons: false
                                options: [
                                    { id: "0", name: "Never" }, { id: "1", name: "1 minute" }, { id: "5", name: "5 minutes" },
                                    { id: "10", name: "10 minutes" }, { id: "15", name: "15 minutes" }, { id: "30", name: "30 minutes" }
                                ]
                                current: String(PcSettings.lockMinutes)
                                onPicked: (id) => PcSettings.lockMinutes = parseInt(id)
                            }
                        }
                    }
                }
            }
            Column {
                width: root.columnWidth
                Section { first: true; title: "Default apps" }
                Card {
                    width: parent.width
                    padding: 0
                    Column {
                        width: parent.width
                        Repeater {
                            model: PcSettings.defaultApps
                            delegate: SettingsRow {
                                required property var modelData
                                required property int index
                                first: index === 0
                                title: modelData.label
                                SelectBox {
                                    objectName: "defaultApp-" + modelData.category
                                    width: Math.min(196, root.columnWidth * 0.45)
                                    options: modelData.candidates
                                    current: modelData.current
                                    Accessible.description: modelData.label
                                    onPicked: (id) => {
                                        const category = modelData.category  // the change rebuilds this row
                                        root.confirmed(modelData.label + " set")
                                        PcSettings.setDefaultApp(category, id)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        Item { width: 1; height: 22 }
        Item {
            width: page.width
            height: Math.max(footnote.implicitHeight, systemSettings.height)
            Text {
                textFormat: Text.PlainText
                id: footnote
                width: parent.width - systemSettings.width - 24
                anchors.verticalCenter: parent.verticalCenter
                text: "Mouse, keyboard, screens, sound and network are in the Settings app."
                wrapMode: Text.WordWrap
                color: Theme.meta; font.family: Theme.font; font.pixelSize: 13
            }
            PillButton {
                id: systemSettings
                objectName: "systemSettings"
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                small: true
                text: "All system settings"
                onClicked: PcSettings.openSystemSettings()
            }
        }
    }

    // Picks an installed app to open when the PC starts.
    Popup {
        id: picker
        objectName: "startupPicker"
        parent: Overlay.overlay
        anchors.centerIn: parent
        width: Math.min(440, parent ? parent.width - 48 : 440)
        height: Math.min(520, parent ? parent.height - 96 : 520)
        modal: true
        padding: 18
        onOpened: { filter.text = ""; filter.forceActiveFocus() }
        Overlay.modal: Rectangle { color: Theme.scrim }
        background: Rectangle { radius: Theme.radius; color: Theme.card; border.color: Theme.line2 }
        contentItem: Column {
            spacing: 12
            SectionTitle { text: "Add an app" }
            TextField {
                id: filter
                width: parent.width
                height: 38
                placeholderText: "Find an app"
                placeholderTextColor: Theme.meta
                color: Theme.text
                font.family: Theme.font
                font.pixelSize: 14
                background: Rectangle { radius: 10; color: Theme.inner; border.color: filter.activeFocus ? Theme.accent : Theme.line2 }
            }
            ListView {
                width: parent.width
                height: picker.availableHeight - 50 - 12 - 38 - 12
                clip: true
                model: PcSettings.installed.filter(a => a.name.toLowerCase().includes(filter.text.toLowerCase()))
                ScrollIndicator.vertical: ScrollIndicator {}
                delegate: ItemDelegate {
                    id: pick
                    required property var modelData
                    width: ListView.view.width
                    height: 48
                    hoverEnabled: true
                    onClicked: {
                        const id = modelData.id
                        root.confirmed(modelData.name + " opens when the PC starts")
                        picker.close()
                        PcSettings.addStartupApp(id)
                    }
                    background: Rectangle { radius: 10; color: pick.hovered || pick.visualFocus ? Theme.hover : "transparent" }
                    contentItem: Row {
                        spacing: 12
                        AppIcon { size: 28; anchors.verticalCenter: parent.verticalCenter; source: pick.modelData.icon || ""; name: pick.modelData.name; appId: pick.modelData.id }
                        Text {
                            textFormat: Text.PlainText
                            width: pick.width - 60
                            anchors.verticalCenter: parent.verticalCenter
                            text: pick.modelData.name
                            elide: Text.ElideRight
                            color: Theme.text; font.family: Theme.font; font.pixelSize: 14
                        }
                    }
                }
            }
        }
    }
}
