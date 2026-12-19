import QtQuick
import QtQuick.Controls.Basic
import RoninHub
import RoninHub.Core

// Graphics drivers: one row per card; a recommended driver gets Install.
Flickable {
    id: root
    contentHeight: page.height + 24
    clip: true
    boundsBehavior: Flickable.StopAtBounds
    ScrollBar.vertical: ScrollBar {}

    Column {
        id: page
        width: root.width - 14
        spacing: 18
        Header {
            width: parent.width
            title: "Drivers"
            subtitle: "What makes this PC's hardware work. RoninOS updates them with the system."
        }
        // Graphics drivers: one row per card; a recommended driver gets Install.
        Card {
            objectName: "drivers-card"
            width: page.width
            padding: 0
            visible: Hub.drivers.length > 0
            implicitHeight: driverRows.height + 8
            Column {
                id: driverRows
                x: 20
                width: parent.width - 40
                function rowStatus(i) { return Hub.drivers[i] ? Hub.drivers[i].status : "" }
                Item {
                    width: parent.width
                    height: 52
                    SectionTitle { text: "Graphics card"; anchors.verticalCenter: parent.verticalCenter }
                    Text {
                        textFormat: Text.PlainText
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        text: "For this PC's graphics card"
                        color: Theme.meta; font.family: Theme.font; font.pixelSize: 12
                    }
                }
                Repeater {
                    model: Hub.drivers
                    delegate: Item {
                        required property var modelData
                        required property int index
                        objectName: "driverRow" + index
                        width: driverRows.width
                        // taller with the lines on which driver runs and which one goes in
                        height: Math.max(70, driverText.implicitHeight + 28)
                        Rectangle { width: parent.width; height: 1; color: Theme.line }
                        Row {
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: 14
                            Rectangle {
                                width: 46; height: 46; radius: 12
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
                                width: driverRows.width - 60 - 110
                                spacing: 3
                                Row {
                                    spacing: 8
                                    Text { textFormat: Text.PlainText; text: modelData.title; color: Theme.text; font.family: Theme.font; font.pixelSize: 14; font.weight: Font.DemiBold }
                                    Rectangle {
                                        visible: modelData.recommended && modelData.state !== "restart"
                                        anchors.verticalCenter: parent.verticalCenter
                                        width: recLabel.implicitWidth + 16; height: 20; radius: 10
                                        color: Theme.accentTint
                                        Text { textFormat: Text.PlainText; id: recLabel; anchors.centerIn: parent; text: "Recommended"; color: Theme.accentText; font.family: Theme.font; font.pixelSize: 11; font.weight: Font.Bold }
                                    }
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
                                // the branches this card runs: the one installed, and Switch for the other
                                Column {
                                    id: choiceList
                                    property int card: index
                                    visible: (modelData.choices || []).length > 1
                                    width: parent.width
                                    topPadding: 10
                                    spacing: 8
                                    Text {
                                        textFormat: Text.PlainText
                                        text: "Drivers for this card"
                                        color: Theme.text; font.family: Theme.font; font.pixelSize: 12; font.weight: Font.DemiBold
                                    }
                                    Repeater {
                                        model: modelData.choices || []
                                        delegate: Rectangle {
                                            required property var modelData
                                            width: choiceList.width
                                            height: Math.max(48, choiceText.implicitHeight + 16)
                                            radius: 10
                                            color: Theme.inner
                                            border.width: modelData.current ? 1 : 0
                                            border.color: Theme.accent
                                            Column {
                                                id: choiceText
                                                x: 12
                                                anchors.verticalCenter: parent.verticalCenter
                                                width: parent.width - 24 - 90
                                                spacing: 2
                                                // the badge goes under the name when both don't fit beside the button
                                                // (720 px wide, Inter: it ran under Switch)
                                                Flow {
                                                    width: parent.width
                                                    spacing: 8
                                                    Text { textFormat: Text.PlainText; width: Math.min(implicitWidth, parent.width); wrapMode: Text.WordWrap; text: modelData.label; color: Theme.text; font.family: Theme.font; font.pixelSize: 13; font.weight: Font.DemiBold }
                                                    Rectangle {
                                                        visible: modelData.recommended
                                                        width: choiceRec.implicitWidth + 12; height: 18; radius: 9
                                                        color: Theme.accentTint
                                                        Text { textFormat: Text.PlainText; id: choiceRec; anchors.centerIn: parent; text: "Recommended"; color: Theme.accentText; font.family: Theme.font; font.pixelSize: 10; font.weight: Font.Bold }
                                                    }
                                                }
                                                Text {
                                                    textFormat: Text.PlainText
                                                    width: parent.width
                                                    wrapMode: Text.WordWrap
                                                    text: modelData.detail
                                                    color: Theme.muted; font.family: Theme.font; font.pixelSize: 12
                                                }
                                            }
                                            Text {
                                                visible: modelData.current
                                                anchors.right: parent.right; anchors.rightMargin: 12
                                                anchors.verticalCenter: parent.verticalCenter
                                                textFormat: Text.PlainText
                                                text: "Installed"
                                                color: Theme.ok; font.family: Theme.font; font.pixelSize: 12; font.weight: Font.DemiBold
                                            }
                                            PillButton {
                                                objectName: "driverSwitch" + choiceList.card + "_" + modelData.key
                                                visible: !modelData.current && (driverRows.rowStatus(choiceList.card) === "")
                                                anchors.right: parent.right; anchors.rightMargin: 8
                                                anchors.verticalCenter: parent.verticalCenter
                                                small: true
                                                text: "Switch"
                                                onClicked: Hub.switchDriver(choiceList.card, modelData.key)
                                            }
                                        }
                                    }
                                }
                            }
                        }
                        Item {
                            anchors.right: parent.right
                            anchors.verticalCenter: parent.verticalCenter
                            width: childrenRect.width
                            height: 34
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
                                visible: modelData.status !== "" || modelData.state === "in-use"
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
        Card {
            objectName: "driversEmpty"
            visible: Hub.drivers.length === 0
            width: page.width
            padding: 0
            implicitHeight: 84
            Rectangle {
                id: emptyIcon
                x: 20
                anchors.verticalCenter: parent.verticalCenter
                width: 44; height: 44; radius: 12
                color: Theme.inner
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
