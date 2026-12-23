import QtQuick
import QtQuick.Controls.Basic
import RoninHub
import RoninHub.Core

// How the desktop looks and works: one-click looks, light/dark, the window switches.
Flickable {
    id: root
    signal confirmed(string text)
    readonly property int lookMinWidth: 140  // all looks whole in one row; narrower than this, the row slides
    contentHeight: page.height + 24
    clip: true
    boundsBehavior: Flickable.StopAtBounds
    ScrollBar.vertical: ScrollBar {}
    onVisibleChanged: if (visible) DesktopSettings.refresh()  // the real state, even after changes in Dux Shell

    Column {
        id: page
        width: root.width - 14
        spacing: 16
        Entrance { page: root; column: page }
        Header {
            width: parent.width
            title: "Desktop"
            subtitle: "How your desktop looks and works. Changes apply right away."
            PillButton {
                objectName: "resetDesktop"
                small: true
                text: "Back to RoninOS default"
                onClicked: {
                    root.confirmed("RoninOS's desktop is back")
                    DesktopSettings.resetToDefault()
                }
            }
        }
        // One horizontal row of looks; when they don't all fit, it slides sideways.
        Frame {
            width: page.width
            title: "Look"
            note: "One click changes the bar, the dock and the corners"
            Flickable {
                id: lookRow
                objectName: "lookRow"
                x: 10
                width: parent.width - 20
                height: lookCards.height + 20
                contentWidth: lookCards.width
                contentHeight: height
                flickableDirection: Flickable.HorizontalFlick
                boundsBehavior: Flickable.StopAtBounds
                clip: true
                ScrollBar.horizontal: ScrollBar { policy: lookRow.contentWidth > lookRow.width + 1 ? ScrollBar.AsNeeded : ScrollBar.AlwaysOff }
                Row {
                    id: lookCards
                    y: 10
                    spacing: 8
                    Repeater {
                        model: DesktopSettings.looks
                        delegate: LookCard {
                            required property var modelData
                            required property int index
                            width: Math.max(root.lookMinWidth, (lookRow.width - (DesktopSettings.looks.length - 1) * 8) / DesktopSettings.looks.length)
                            lookId: modelData.id
                            name: modelData.name
                            summary: modelData.summary
                            image: modelData.image
                            current: modelData.current
                            isDefault: index === 0
                            onClicked: {
                                const id = modelData.id  // applying rebuilds this card: change last
                                root.confirmed(modelData.name + " look applied")
                                DesktopSettings.applyLook(id)
                            }
                        }
                    }
                }
            }
        }
        Frame {
            width: page.width
            title: "Colours"
            note: "One click changes the colours of the bar, the dock and the menus"
            Flickable {
                id: themeRow
                objectName: "themeRow"
                x: 10
                width: parent.width - 20
                height: themeCards.height + 20
                contentWidth: themeCards.width
                contentHeight: height
                flickableDirection: Flickable.HorizontalFlick
                boundsBehavior: Flickable.StopAtBounds
                clip: true
                ScrollBar.horizontal: ScrollBar { policy: themeRow.contentWidth > themeRow.width + 1 ? ScrollBar.AsNeeded : ScrollBar.AlwaysOff }
                Row {
                    id: themeCards
                    y: 10
                    spacing: 8
                    Repeater {
                        model: DesktopSettings.themes
                        delegate: LookCard {
                            required property var modelData
                            required property int index
                            objectName: "themeCard"
                            width: Math.max(root.lookMinWidth, (themeRow.width - (DesktopSettings.themes.length - 1) * 8) / DesktopSettings.themes.length)
                            lookId: modelData.id
                            name: modelData.name
                            summary: modelData.summary
                            image: modelData.image
                            current: modelData.current
                            onClicked: {
                                const id = modelData.id  // applying rebuilds this card: change last
                                root.confirmed(modelData.name + " colours applied")
                                DesktopSettings.applyTheme(id)
                            }
                        }
                    }
                }
            }
        }
        Frame {
            width: page.width
            title: "Mode"
            Item {
                width: parent.width
                height: modes.height + 20
                Row {
                    id: modes
                    x: 10; y: 10
                    spacing: 8
                    Repeater {
                        model: [
                            { id: "dark", name: "Dark", detail: "Dark panels and apps" },
                            { id: "light", name: "Light", detail: "Light panels and apps" }
                        ]
                        delegate: AbstractButton {
                            id: modeCard
                            required property var modelData
                            readonly property bool selected: DesktopSettings.mode === modelData.id
                            objectName: "mode-" + modelData.id
                            width: (page.width - 40) / 2
                            height: 88
                            padding: 0
                            hoverEnabled: true
                            focusPolicy: Qt.StrongFocus
                            Accessible.role: Accessible.RadioButton
                            Accessible.name: modelData.name
                            onClicked: {
                                // said first: a change that fails replaces it with why
                                root.confirmed(modelData.name + " mode on")
                                DesktopSettings.setMode(modelData.id)
                            }
                            background: Rectangle {
                                id: modeBack
                                radius: 10
                                color: modeCard.selected ? Theme.card : modeCard.hovered ? Theme.hover : Theme.inner
                                border.width: modeCard.selected || modeCard.visualFocus ? 1.5 : 0
                                border.color: modeCard.selected ? Theme.accent : Theme.accentText
                            }
                            contentItem: Item {
                                Rectangle {
                                    id: thumb
                                    x: 8
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: page.width >= 760 ? 112 : 84
                                    height: Math.round(width * 10 / 16)  // the screenshots are 16:10, whole
                                    radius: 7
                                    clip: true
                                    color: modeCard.modelData.id === "dark" ? Theme.previewDark : Theme.previewLight
                                    border.color: Theme.line2
                                    Image {
                                        id: modeShot
                                        anchors.fill: parent
                                        source: DesktopSettings.modeImages[modeCard.modelData.id] || ""
                                        fillMode: Image.PreserveAspectCrop
                                        asynchronous: true
                                        mipmap: true
                                    }
                                    Rectangle {  // until the screenshot is there: a window with a red bar
                                        visible: modeShot.status !== Image.Ready
                                        x: parent.width * 0.12; y: parent.height * 0.25
                                        width: parent.width * 0.5; height: parent.height * 0.55; radius: 3
                                        color: modeCard.modelData.id === "dark" ? Theme.previewDarkWindow : Theme.previewLightWindow
                                        Rectangle { x: 6; y: 6; width: parent.width * 0.5; height: 3; radius: 1.5; color: Theme.accent }
                                    }
                                    Corners { radius: 7; color: modeBack.color }
                                }
                                Column {
                                    anchors.left: thumb.right
                                    anchors.leftMargin: 16
                                    anchors.right: parent.right
                                    anchors.rightMargin: 14
                                    anchors.verticalCenter: parent.verticalCenter
                                    spacing: 3
                                    Text {
                                        textFormat: Text.PlainText
                                        width: parent.width
                                        text: modeCard.modelData.name
                                        elide: Text.ElideRight
                                        color: Theme.text; font.family: Theme.font; font.pixelSize: 14; font.weight: Font.DemiBold
                                    }
                                    Text {
                                        textFormat: Text.PlainText
                                        width: parent.width
                                        text: modeCard.modelData.detail
                                        elide: Text.ElideRight
                                        color: Theme.muted; font.family: Theme.font; font.pixelSize: 13
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        Frame {
            width: page.width
            title: "Windows"
            Column {
                width: parent.width
                SettingsRow {
                    first: true
                    title: "Snap Assist"
                    subtitle: DesktopSettings.dynamicTiling ? "Off while dynamic tiling is on"
                                                            : "Drag a window to an edge or a corner to fill half or a quarter of the screen"
                    // Dynamic tiling places windows itself; the user's own choice comes back when it goes off.
                    Toggle {
                        objectName: "switch-snapAssist"
                        checked: DesktopSettings.snapAssist && !DesktopSettings.dynamicTiling
                        enabled: !DesktopSettings.dynamicTiling
                        onSwitched: (on) => DesktopSettings.snapAssist = on
                    }
                }
                SettingsRow {
                    title: "Dynamic tiling"
                    subtitle: "New windows split the screen instead of floating"
                    Toggle { objectName: "switch-dynamicTiling"; checked: DesktopSettings.dynamicTiling; onSwitched: (on) => DesktopSettings.dynamicTiling = on }
                }
                SettingsRow {
                    title: "See-through windows in the back"
                    subtitle: "Windows you are not using are slightly transparent"
                    Toggle { objectName: "switch-seeThrough"; checked: DesktopSettings.seeThrough; onSwitched: (on) => DesktopSettings.seeThrough = on }
                }
                SettingsRow {
                    title: "Animations"
                    subtitle: "Windows and menus slide and fade. Off: everything appears at once"
                    Toggle { objectName: "switch-animations"; checked: DesktopSettings.animations; onSwitched: (on) => DesktopSettings.animations = on }
                }
            }
        }
        Frame {
            width: page.width
            title: "More"
            Column {
                width: parent.width
                SettingsRow {
                    first: true
                    title: "Advanced settings"
                    subtitle: "Every detail of the bar, the dock, colours, fonts and wallpaper, in Dux Shell's settings"
                    PillButton { objectName: "advancedSettings"; small: true; text: "Open"; onClicked: DesktopSettings.openAdvanced() }
                }
            }
        }
        Text {
            textFormat: Text.PlainText
            x: 4
            width: parent.width - 8
            text: "Your own changes in Dux Shell's settings stay until you pick a look here."
            wrapMode: Text.WordWrap
            color: Theme.meta; font.family: Theme.font; font.pixelSize: 13
        }
    }
}
