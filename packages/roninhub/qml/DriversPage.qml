import QtQuick
import QtQuick.Controls.Basic
import RoninHub
import RoninHub.Core

// Graphics drivers: one row per card, a recommended driver gets Install; then each card's drivers, to
// switch between.
Flickable {
    id: root
    contentHeight: page.height + 24
    clip: true
    boundsBehavior: Flickable.StopAtBounds
    ScrollBar.vertical: ScrollBar {}

    Column {
        id: page
        width: root.width - 14
        spacing: 16
        Entrance { page: root; column: page }
        Header {
            width: parent.width
            title: "Drivers"
            subtitle: "What makes this PC's hardware work. RoninOS updates them with the system."
        }
        Frame {
            objectName: "drivers-card"
            width: page.width
            visible: Hub.drivers.length > 0
            title: "Graphics card"
            note: "For this PC's graphics card"
            Column {
                id: driverRows
                width: parent.width
                Repeater {
                    model: Hub.drivers
                    delegate: Item {
                        required property var modelData
                        required property int index
                        objectName: "driverRow" + index
                        width: driverRows.width
                        // taller with the lines on which driver runs and which one goes in
                        height: Math.max(66, driverText.implicitHeight + 26)
                        Rectangle { visible: index > 0; width: parent.width; height: 1; color: Theme.line }
                        Row {
                            x: 16
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: 14
                            Rectangle {
                                width: 42; height: 42; radius: 10
                                anchors.verticalCenter: parent.verticalCenter
                                color: modelData.vendor === "nvidia" ? Theme.nvidiaTint : modelData.vendor === "amd" ? Theme.amdTint : modelData.vendor === "intel" ? Theme.intelTint : Theme.inner
                                Text {
                                    textFormat: Text.PlainText
                                    anchors.centerIn: parent
                                    text: modelData.vendor === "nvidia" ? "NV" : modelData.vendor === "amd" ? "AMD" : modelData.vendor === "intel" ? "Intel" : "GPU"
                                    color: modelData.vendor === "nvidia" ? Theme.nvidiaText : modelData.vendor === "amd" ? Theme.amdText : modelData.vendor === "intel" ? Theme.intelText : Theme.muted
                                    font.family: Theme.font; font.pixelSize: modelData.vendor === "intel" ? 12 : 13; font.weight: Font.Black
                                }
                            }
                            Column {
                                id: driverText
                                anchors.verticalCenter: parent.verticalCenter
                                width: driverRows.width - 32 - 56 - 110
                                spacing: 3
                                Row {
                                    spacing: 8
                                    Text { textFormat: Text.PlainText; text: modelData.title; color: Theme.text; font.family: Theme.font; font.pixelSize: 14; font.weight: Font.DemiBold }
                                    Chip { visible: modelData.recommended && modelData.state !== "restart"; text: "Recommended"; textColor: Theme.accentText; anchors.verticalCenter: parent.verticalCenter }
                                }
                                Text {
                                    textFormat: Text.PlainText
                                    width: parent.width
                                    elide: Text.ElideRight
                                    text: modelData.detail
                                    color: modelData.state === "secure-boot" || modelData.state === "restart" || modelData.failed ? Theme.warn : Theme.muted
                                    font.family: Theme.font; font.pixelSize: 13
                                }
                                Text {
                                    objectName: "driverInUse" + index
                                    textFormat: Text.PlainText
                                    visible: (modelData.inUse || "") !== ""
                                    width: parent.width
                                    elide: Text.ElideRight
                                    text: "In use: " + modelData.inUse
                                    Accessible.name: text
                                    color: Theme.muted; font.family: Theme.font; font.pixelSize: 12
                                }
                                Text {
                                    objectName: "driverWillInstall" + index
                                    textFormat: Text.PlainText
                                    visible: (modelData.willInstall || "") !== ""
                                    width: parent.width
                                    elide: Text.ElideRight
                                    text: "Will install: " + modelData.willInstall
                                    Accessible.name: text
                                    color: Theme.muted; font.family: Theme.font; font.pixelSize: 12
                                }
                            }
                        }
                        Item {
                            anchors.right: parent.right
                            anchors.rightMargin: 16
                            anchors.verticalCenter: parent.verticalCenter
                            width: childrenRect.width
                            height: 34
                            StopWaiting {
                                id: driverStop
                                objectName: "driverCancel" + index
                                job: "driver:" + index
                                what: "installing the driver"
                            }
                            PillButton {
                                objectName: "driverInstall" + index
                                visible: modelData.state === "install" && modelData.status === ""
                                small: true
                                kind: "primary"
                                text: modelData.failed ? "Try again" : "Install"
                                onClicked: Hub.installDriver(index)
                            }
                            Text {
                                textFormat: Text.PlainText
                                visible: (modelData.status !== "" || modelData.state === "in-use") && !driverStop.visible
                                anchors.verticalCenter: parent.verticalCenter
                                text: modelData.status === "waiting" ? "Waiting" : modelData.status === "running" ? modelData.percent + "%" : "In use"
                                color: modelData.status !== "" ? Theme.accentText : Theme.ok
                                font.family: Theme.font; font.pixelSize: 12; font.weight: Font.DemiBold
                            }
                        }
                    }
                }
            }
        }
        // The drivers a card runs: the one installed, and Switch for the others.
        Repeater {
            model: Hub.drivers
            delegate: Frame {
                id: choices
                required property var modelData
                required property int index
                objectName: "driverChoices" + index
                visible: (modelData.choices || []).length > 1
                width: page.width
                title: "Drivers for this card"
                note: Hub.drivers.length > 1 ? modelData.title : ""
                Column {
                    width: parent.width
                    Repeater {
                        model: choices.modelData.choices || []
                        delegate: Item {
                            id: choice
                            required property var modelData
                            required property int index
                            width: parent.width
                            height: Math.max(60, choiceText.implicitHeight + 26)
                            Rectangle { visible: choice.index > 0; width: parent.width; height: 1; color: Theme.line }
                            Column {
                                id: choiceText
                                x: 16
                                anchors.verticalCenter: parent.verticalCenter
                                width: parent.width - 32 - 100
                                spacing: 2
                                // the badge goes under the name when both don't fit beside the button
                                // (720 px wide, Inter: it ran under Switch)
                                Flow {
                                    width: parent.width
                                    spacing: 8
                                    Text { textFormat: Text.PlainText; width: Math.min(implicitWidth, parent.width); wrapMode: Text.WordWrap; text: choice.modelData.label; color: Theme.text; font.family: Theme.font; font.pixelSize: 14; font.weight: Font.DemiBold }
                                    Chip { visible: choice.modelData.recommended; text: "Recommended"; textColor: Theme.accentText; implicitHeight: 20 }
                                }
                                Text {
                                    textFormat: Text.PlainText
                                    width: parent.width
                                    wrapMode: Text.WordWrap
                                    text: choice.modelData.detail
                                    color: Theme.muted; font.family: Theme.font; font.pixelSize: 13
                                }
                            }
                            Text {
                                visible: choice.modelData.current
                                anchors.right: parent.right; anchors.rightMargin: 16
                                anchors.verticalCenter: parent.verticalCenter
                                textFormat: Text.PlainText
                                text: "Installed"
                                color: Theme.ok; font.family: Theme.font; font.pixelSize: 13; font.weight: Font.DemiBold
                            }
                            PillButton {
                                objectName: "driverSwitch" + choices.index + "_" + choice.modelData.key
                                visible: !choice.modelData.current && choices.modelData.status === ""
                                anchors.right: parent.right; anchors.rightMargin: 16
                                anchors.verticalCenter: parent.verticalCenter
                                small: true
                                text: "Switch"
                                onClicked: Hub.switchDriver(choices.index, choice.modelData.key)
                            }
                        }
                    }
                }
            }
        }
        Frame {
            objectName: "driversEmpty"
            visible: Hub.drivers.length === 0
            width: page.width
            Item {
                width: parent.width
                height: 76
                Rectangle {
                    id: emptyIcon
                    x: 16
                    anchors.verticalCenter: parent.verticalCenter
                    width: 42; height: 42; radius: 10
                    color: Theme.control
                    Icon { anchors.centerIn: parent; name: "drivers"; size: 20; color: Theme.muted }
                }
                Column {
                    anchors.left: emptyIcon.right
                    anchors.leftMargin: 16
                    anchors.right: parent.right
                    anchors.rightMargin: 20
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 3
                    Text { textFormat: Text.PlainText; text: "Nothing to install"; color: Theme.text; font.family: Theme.font; font.pixelSize: 14; font.weight: Font.DemiBold }
                    Text {
                        textFormat: Text.PlainText
                        width: parent.width
                        wrapMode: Text.WordWrap
                        text: "This PC's graphics card works with the driver RoninOS already has."
                        color: Theme.muted; font.family: Theme.font; font.pixelSize: 13
                    }
                }
            }
        }
    }
}
