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

    component Section: Item {
        property alias title: label.text
        property alias note: noteText.text
        width: page.width
        height: 44
        SectionTitle { id: label; anchors.bottom: parent.bottom; anchors.bottomMargin: 10 }
        Text {
            textFormat: Text.PlainText
            id: noteText
            visible: text !== "" && root.width >= 640
            anchors.right: parent.right
            anchors.verticalCenter: label.verticalCenter
            color: Theme.meta; font.family: Theme.font; font.pixelSize: 12
        }
    }

    Column {
        id: page
        width: root.width - 14
        spacing: 0
        Header {
            width: parent.width
            title: "Desktop"
            subtitle: "How your desktop looks and works. Changes apply right away."
        }
        Item { width: 1; height: 14 }
        Section { title: "Look"; note: "One click changes the bar, the dock and the corners" }
        // One horizontal row of looks; when they don't all fit, it slides sideways.
        Flickable {
            id: lookRow
            objectName: "lookRow"
            width: page.width
            height: lookCards.height + 10
            contentWidth: lookCards.width
            contentHeight: height
            flickableDirection: Flickable.HorizontalFlick
            boundsBehavior: Flickable.StopAtBounds
            clip: true
            ScrollBar.horizontal: ScrollBar { policy: lookRow.contentWidth > lookRow.width ? ScrollBar.AsNeeded : ScrollBar.AlwaysOff }
            Row {
                id: lookCards
                spacing: 14
                Repeater {
                    model: DesktopSettings.looks
                    delegate: LookCard {
                        required property var modelData
                        required property int index
                        width: Math.max(root.lookMinWidth, (page.width - (DesktopSettings.looks.length - 1) * 14) / DesktopSettings.looks.length)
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
        Item { width: 1; height: 14 }
        Section { title: "Colours"; note: "One click changes the colours of the bar, the dock and the menus" }
        Flickable {
            id: themeRow
            objectName: "themeRow"
            width: page.width
            height: themeCards.height + 10
            contentWidth: themeCards.width
            contentHeight: height
            flickableDirection: Flickable.HorizontalFlick
            boundsBehavior: Flickable.StopAtBounds
            clip: true
            ScrollBar.horizontal: ScrollBar { policy: themeRow.contentWidth > themeRow.width ? ScrollBar.AsNeeded : ScrollBar.AlwaysOff }
            Row {
                id: themeCards
                spacing: 14
                Repeater {
                    model: DesktopSettings.themes
                    delegate: LookCard {
                        required property var modelData
                        objectName: "themeCard"
                        width: Math.max(root.lookMinWidth, (page.width - (DesktopSettings.themes.length - 1) * 14) / DesktopSettings.themes.length)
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
        Item { width: 1; height: 14 }
        Section { title: "Mode" }
        Row {
            spacing: 14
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
                    width: (page.width - 14) / 2
                    height: 94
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
                        radius: Theme.radius
                        color: modeCard.down ? Theme.pressed : Theme.card
                        border.width: modeCard.selected ? 2 : 1
                        border.color: modeCard.selected ? Theme.accent : modeCard.hovered || modeCard.visualFocus ? Theme.lineHover : Theme.line
                        Behavior on border.color { ColorAnimation { duration: 120 } }
                    }
                    contentItem: Item {
                        Rectangle {
                            id: thumb
                            x: 16
                            anchors.verticalCenter: parent.verticalCenter
                            width: page.width >= 760 ? 120 : 84
                            height: Math.round(width * 10 / 16)  // the screenshots are 16:10, whole
                            radius: 8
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
                                color: Theme.text; font.family: Theme.font; font.pixelSize: 15; font.weight: Font.DemiBold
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
        Item { width: 1; height: 14 }
        Section { title: "Windows" }
        Card {
            width: page.width
            padding: 0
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
        Item { width: 1; height: 14 }
        Section { title: "More" }
        Card {
            width: page.width
            padding: 0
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
        Item { width: 1; height: 22 }
        Item {
            width: page.width
            height: Math.max(footnote.implicitHeight, reset.height)
            Text {
                textFormat: Text.PlainText
                id: footnote
                width: parent.width - reset.width - 24
                anchors.verticalCenter: parent.verticalCenter
                text: "Your own changes in Dux Shell's settings stay until you pick a look here."
                wrapMode: Text.WordWrap
                color: Theme.meta; font.family: Theme.font; font.pixelSize: 13
            }
            PillButton {
                id: reset
                objectName: "resetDesktop"
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                small: true
                text: "Back to RoninOS default"
                onClicked: {
                    root.confirmed("RoninOS's desktop is back")
                    DesktopSettings.resetToDefault()
                }
            }
        }
    }
}
