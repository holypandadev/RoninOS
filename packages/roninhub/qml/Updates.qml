import QtQuick
import QtQuick.Controls.Basic
import RoninHub
import RoninHub.Core

// System and app updates, like Discover: Applications, then System Software; every row has a
// checkbox (all chosen after each check), Select All / Select None below, and the button updates
// only what is chosen.
Item {
    id: root
    readonly property bool idle: Hub.updatesState === "" || Hub.updatesState === "done"

    Column {
        id: top
        width: parent.width - 14
        spacing: 18
        Header {
            width: parent.width
            title: "Updates"
            subtitle: Hub.updatesState === "checking" ? "Checking for updates..."
                    : Hub.updatesError !== "" ? Hub.updatesError
                    : Hub.updateCount === 0 ? "Everything is up to date"
                    : Hub.updateCount + (Hub.updateCount === 1 ? " update" : " updates") + (Hub.updateSize > 0 ? " · " + Theme.size(Hub.updateSize) : "")
            PillButton {
                objectName: "checkButton"
                iconName: "restart"
                text: "Check now"
                enabled: root.idle
                onClicked: Hub.checkUpdates()
            }
            PillButton {
                objectName: "updateButton"
                kind: "primary"
                text: Hub.updatesState === "updating" ? "Updating..."
                    : Hub.selectedUpdateCount > 0 ? "Update " + Hub.selectedUpdateCount + " selected"
                    : "Update selected"
                visible: Hub.updateCount > 0
                enabled: root.idle && Hub.selectedUpdateCount > 0
                onClicked: Hub.updateSelected()
            }
        }
        Rectangle {
            objectName: "restartBanner"
            visible: Hub.systemStaged
            width: parent.width
            height: 56
            radius: 14
            color: Theme.warnTint
            Row {
                x: 18
                anchors.verticalCenter: parent.verticalCenter
                spacing: 12
                Icon { name: "restart"; size: 18; color: Theme.warn; anchors.verticalCenter: parent.verticalCenter }
                Text {
                    textFormat: Text.PlainText
                    text: "The system update is ready. It installs the next time you restart."
                    color: Theme.text; font.family: Theme.font; font.pixelSize: 14
                    anchors.verticalCenter: parent.verticalCenter
                }
            }
        }
        // App sources from outside RoninOS left out of this update, and why.
        Rectangle {
            objectName: "skippedSources"
            visible: Hub.skippedSources.length > 0
            width: parent.width
            height: skippedLines.implicitHeight + 28
            radius: 14
            color: Theme.warnTint
            Column {
                id: skippedLines
                x: 18; y: 14
                width: parent.width - 36
                spacing: 4
                Repeater {
                    model: Hub.skippedSources
                    delegate: Text {
                        textFormat: Text.PlainText
                        required property string modelData
                        width: skippedLines.width
                        wrapMode: Text.WordWrap
                        text: modelData
                        color: Theme.text; font.family: Theme.font; font.pixelSize: 14
                    }
                }
            }
        }
    }

    Flickable {
        objectName: "updatesList"
        anchors.top: top.bottom
        anchors.topMargin: 14
        anchors.bottom: parent.bottom
        width: parent.width
        contentHeight: groups.height + 8
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        ScrollBar.vertical: ScrollBar {}
        Column {
            id: groups
            width: parent.width - 14
            spacing: 14
            Card {
                objectName: "updatesEmpty"
                width: groups.width
                height: 90
                visible: Hub.updateCount === 0
                Item {
                    width: parent.width; height: 50
                    Text {
                        textFormat: Text.PlainText
                        anchors.centerIn: parent
                        text: Hub.updatesState === "checking" ? "Checking..."
                            : Hub.updatesError !== "" ? Hub.updatesError : "No updates right now."
                        color: Theme.muted; font.family: Theme.font; font.pixelSize: 14
                    }
                }
            }
            // One card per group, in Discover's order; a card without rows hides.
            Repeater {
                model: [
                    { group: "apps", title: "Applications", note: "Update right away, no restart" },
                    { group: "system", title: "System Software", note: "Installs the next time you restart" }
                ]
                delegate: Card {
                    required property var modelData
                    readonly property string group: modelData.group
                    objectName: "updates-" + modelData.group
                    width: groups.width
                    padding: 0
                    visible: Hub.updateCount, Hub.updateRowsIn(modelData.group) > 0
                    implicitHeight: rows.height + 8
                    Column {
                        id: rows
                        x: 20
                        width: parent.width - 40
                        Item {
                            width: parent.width
                            height: 52
                            SectionTitle { text: modelData.title; anchors.verticalCenter: parent.verticalCenter }
                            Text {
                                textFormat: Text.PlainText
                                anchors.right: parent.right
                                anchors.verticalCenter: parent.verticalCenter
                                text: modelData.note
                                color: Theme.meta; font.family: Theme.font; font.pixelSize: 12
                            }
                        }
                        Repeater {
                            model: Hub.updates
                            delegate: Item {
                                id: row
                                required property string appId
                                required property string key
                                required property string name
                                required property string icon
                                required property string kind
                                required property string detail
                                required property string version
                                required property double size
                                required property string status
                                required property int percent
                                required property string group
                                required property bool selected
                                readonly property bool mine: group === modelData.group
                                visible: mine
                                width: rows.width
                                height: mine ? 70 : 0
                                Rectangle { width: parent.width; height: 1; color: Theme.line }
                                Row {
                                    anchors.verticalCenter: parent.verticalCenter
                                    spacing: 14
                                    // the checkbox; while a row updates, its progress shows on the right instead
                                    Item {
                                        width: 22; height: 22
                                        anchors.verticalCenter: parent.verticalCenter
                                        CheckMark {
                                            objectName: row.mine ? "updateCheck-" + row.key : ""
                                            visible: row.status === ""
                                            enabled: root.idle
                                            checked: row.selected
                                            Accessible.name: row.name
                                            onClicked: Hub.setUpdateSelected(row.key, !row.selected)
                                        }
                                    }
                                    Item {
                                        width: 46; height: 46
                                        anchors.verticalCenter: parent.verticalCenter
                                        Rectangle {
                                            visible: row.kind === "system"
                                            anchors.fill: parent; radius: 12; color: Theme.accentTint
                                            Logo { anchors.centerIn: parent; size: 26 }
                                        }
                                        AppIcon { visible: row.kind !== "system"; appId: row.appId; name: row.name; source: row.icon; size: 46 }
                                    }
                                    Column {
                                        anchors.verticalCenter: parent.verticalCenter
                                        spacing: 3
                                        Text { textFormat: Text.PlainText; text: row.name; color: Theme.text; font.family: Theme.font; font.pixelSize: 14; font.weight: Font.DemiBold }
                                        Text { textFormat: Text.PlainText; text: row.detail; color: Theme.muted; font.family: Theme.font; font.pixelSize: 13 }
                                    }
                                }
                                Row {
                                    anchors.right: parent.right
                                    anchors.verticalCenter: parent.verticalCenter
                                    spacing: 18
                                    Text {
                                        textFormat: Text.PlainText
                                        anchors.verticalCenter: parent.verticalCenter
                                        text: row.status === "staged" ? "Ready at restart"
                                            : row.status === "waiting" ? "Waiting"
                                            : row.status === "running" ? row.percent + "%"
                                            : row.status === "updated" ? "Updated"
                                            : row.version
                                        color: row.status === "staged" ? Theme.warn : row.status === "updated" ? Theme.ok : row.status !== "" ? Theme.accentText : Theme.meta
                                        font.family: Theme.font; font.pixelSize: 12; font.weight: row.status !== "" ? Font.Medium : Font.Normal
                                    }
                                    Text {
                                        textFormat: Text.PlainText
                                        width: 64
                                        horizontalAlignment: Text.AlignRight
                                        anchors.verticalCenter: parent.verticalCenter
                                        text: row.size > 0 ? Theme.size(row.size) : ""
                                        color: Theme.meta; font.family: Theme.font; font.pixelSize: 12
                                    }
                                }
                            }
                        }
                    }
                }
            }
            Row {
                visible: Hub.updateCount > 0
                spacing: 8
                PillButton {
                    objectName: "selectAllButton"
                    small: true
                    text: "Select All"
                    enabled: root.idle
                    onClicked: Hub.selectAllUpdates()
                }
                PillButton {
                    objectName: "selectNoneButton"
                    small: true
                    text: "Select None"
                    enabled: root.idle
                    onClicked: Hub.selectNoUpdates()
                }
            }
        }
    }

    // Asked before anything runs: a chosen system update needs a newer version of one left out.
    Connections {
        target: Hub
        function onUpdatesChanged() {
            if (Hub.dependencyPrompt.length > 0) dependencyAsk.open(); else dependencyAsk.close()
            if (Hub.selectionProblem !== "") selectionProblemAsk.open(); else selectionProblemAsk.close()
        }
    }
    Popup {
        id: dependencyAsk
        parent: Overlay.overlay
        anchors.centerIn: parent
        modal: true
        width: 420
        padding: 22
        closePolicy: Popup.CloseOnEscape
        onClosed: if (Hub.dependencyPrompt.length > 0) Hub.answerDependencies(false)
        background: Rectangle { radius: 16; color: Theme.inner; border.color: Theme.line2 }
        contentItem: Column {
            objectName: "dependencyAsk"
            spacing: 8
            Text {
                textFormat: Text.PlainText
                width: parent.width; wrapMode: Text.WordWrap
                text: Hub.dependencyPrompt.length === 1 ? "Update " + Hub.dependencyPrompt[0] + " too?" : "Update these too?"
                color: Theme.text; font.family: Theme.font; font.pixelSize: 17; font.weight: Font.DemiBold
            }
            Text {
                textFormat: Text.PlainText
                width: parent.width; wrapMode: Text.WordWrap
                text: "What you chose needs a newer version of " + (Hub.dependencyPrompt.length === 1 ? "it" : "these") + ", so RoninOS updates "
                      + (Hub.dependencyPrompt.length === 1 ? "it" : "them") + " at the same restart."
                color: Theme.muted; font.family: Theme.font; font.pixelSize: 13
            }
            Text {
                objectName: "dependencyNames"
                visible: Hub.dependencyPrompt.length > 1
                textFormat: Text.PlainText
                width: parent.width; wrapMode: Text.WordWrap
                text: Hub.dependencyPrompt.join(", ")
                color: Theme.text; font.family: Theme.font; font.pixelSize: 13
            }
            Item { width: 1; height: 10 }
            Row {
                anchors.right: parent.right
                spacing: 8
                PillButton { objectName: "dependencyCancel"; small: true; text: "Cancel"; onClicked: Hub.answerDependencies(false) }
                PillButton {
                    objectName: "dependencyConfirm"
                    small: true
                    kind: "primary"
                    text: Hub.dependencyPrompt.length === 1 ? "Update it too" : "Update them too"
                    onClicked: Hub.answerDependencies(true)
                }
            }
        }
    }
    // A choice apt can't install on its own: why, and nothing runs.
    Popup {
        id: selectionProblemAsk
        parent: Overlay.overlay
        anchors.centerIn: parent
        modal: true
        width: 420
        padding: 22
        closePolicy: Popup.CloseOnEscape
        onClosed: if (Hub.selectionProblem !== "") Hub.dismissSelectionProblem()
        background: Rectangle { radius: 16; color: Theme.inner; border.color: Theme.line2 }
        contentItem: Column {
            objectName: "selectionProblemAsk"
            spacing: 8
            Text {
                textFormat: Text.PlainText
                width: parent.width; wrapMode: Text.WordWrap
                text: "Nothing was updated"
                color: Theme.text; font.family: Theme.font; font.pixelSize: 17; font.weight: Font.DemiBold
            }
            Text {
                textFormat: Text.PlainText
                width: parent.width; wrapMode: Text.WordWrap
                text: Hub.selectionProblem
                color: Theme.muted; font.family: Theme.font; font.pixelSize: 13
            }
            Item { width: 1; height: 10 }
            PillButton {
                objectName: "selectionProblemOk"
                anchors.right: parent.right
                small: true
                kind: "primary"
                text: "OK"
                onClicked: Hub.dismissSelectionProblem()
            }
        }
    }
}
