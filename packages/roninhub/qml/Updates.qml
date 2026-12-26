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
    // firmware goes in by itself, one at a time: never with the rest
    readonly property bool choosable: Hub.updateCount > Hub.updateRowsIn("firmware")
    property var opened: ({})   // rows whose "What's new" is open, by key: a new list keeps them open
    function toggle(key) {
        const next = Object.assign({}, opened)
        next[key] = !next[key]
        opened = next
    }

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
                small: true
                iconName: "restart"
                text: "Check now"
                enabled: root.idle
                onClicked: Hub.checkUpdates()
            }
            PillButton {
                objectName: "updateButton"
                small: true
                kind: "primary"
                text: Hub.updatesState === "updating" ? "Updating..."
                    : Hub.selectedUpdateCount > 0 ? "Update " + Hub.selectedUpdateCount + " selected"
                    : "Update selected"
                visible: root.choosable
                enabled: root.idle && Hub.selectedUpdateCount > 0
                onClicked: Hub.updateSelected()
            }
            StopWaiting { objectName: "updatesCancel"; job: "system"; what: "updating RoninOS" }
        }
        Rectangle {
            objectName: "restartBanner"
            visible: Hub.systemStaged
            width: parent.width
            height: 48
            radius: Theme.innerRadius
            color: Theme.warnTint
            border.color: Theme.warnLine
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
            radius: Theme.innerRadius
            color: Theme.warnTint
            border.color: Theme.warnLine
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

    Entrance { page: root; column: top }
    Entrance { page: root; column: groups }

    Flickable {
        objectName: "updatesList"
        anchors.top: top.bottom
        anchors.topMargin: 16
        anchors.bottom: parent.bottom
        width: parent.width
        contentHeight: groups.height + 8
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        ScrollBar.vertical: ScrollBar {}
        Column {
            id: groups
            width: parent.width - 14
            spacing: 16
            Frame {
                objectName: "updatesEmpty"
                width: groups.width
                visible: Hub.updateCount === 0
                Item {
                    width: parent.width; height: 90
                    Text {
                        textFormat: Text.PlainText
                        anchors.centerIn: parent
                        text: Hub.updatesState === "checking" ? "Checking..."
                            : Hub.updatesError !== "" ? Hub.updatesError : "No updates right now."
                        color: Theme.muted; font.family: Theme.font; font.pixelSize: 14
                    }
                }
            }
            // One frame per group, in Discover's order; a frame without rows hides.
            Repeater {
                model: [
                    { group: "apps", title: "Applications", note: "Update right away, no restart" },
                    { group: "firmware", title: "Firmware", note: "The software inside your PC's own parts. Updated one at a time" },
                    { group: "system", title: "System Software", note: "Installs the next time you restart" }
                ]
                delegate: Frame {
                    required property var modelData
                    readonly property string group: modelData.group
                    objectName: "updates-" + modelData.group
                    width: groups.width
                    visible: Hub.updateCount, Hub.updateRowsIn(modelData.group) > 0
                    title: modelData.title
                    note: modelData.note
                    Column {
                        id: rows
                        width: parent.width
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
                                required property string news
                                required property var asks
                                readonly property bool open: root.opened[key] === true && news !== ""
                                readonly property bool mine: group === modelData.group
                                visible: mine
                                width: rows.width
                                height: mine ? 66 + (extra.visible ? extra.height + 14 : 0) : 0
                                Rectangle { visible: row.y > 0; width: parent.width; height: 1; color: Theme.line }
                                Item { id: head; width: parent.width; height: 66 }
                                Column {
                                    id: extra
                                    visible: row.mine && (row.open || row.asks.length > 0)
                                    x: 104
                                    y: 62
                                    width: parent.width - x - 16
                                    spacing: 8
                                    Text {
                                        objectName: row.mine ? "updateAsks-" + row.key : ""
                                        textFormat: Text.PlainText
                                        visible: row.asks.length > 0
                                        width: parent.width
                                        wrapMode: Text.WordWrap
                                        text: "This version can also: " + row.asks.map((a) => a.charAt(0).toLowerCase() + a.slice(1)).join("; ")
                                        color: Theme.warn; font.family: Theme.font; font.pixelSize: 13
                                    }
                                    Text {
                                        objectName: row.mine ? "updateNews-" + row.key : ""
                                        visible: row.open
                                        width: parent.width
                                        wrapMode: Text.WordWrap
                                        text: row.open ? row.news.replace(/<\/p>\s*$/, "") : ""   // a last paragraph that is closed leaves an empty line
                                        textFormat: Text.StyledText   // styled on purpose: safeDescription keeps only p, ul, ol, li, em, code
                                        color: Theme.muted; font.family: Theme.font; font.pixelSize: 13
                                        lineHeight: 1.3
                                    }
                                }
                                Row {
                                    x: 16
                                    anchors.verticalCenter: head.verticalCenter
                                    spacing: 14
                                    // the checkbox; while a row updates, its progress shows on the right instead
                                    Item {
                                        width: 20; height: 20
                                        anchors.verticalCenter: parent.verticalCenter
                                        CheckMark {
                                            objectName: row.mine ? "updateCheck-" + row.key : ""
                                            visible: row.status === "" && row.kind !== "firmware"
                                            enabled: root.idle
                                            checked: row.selected
                                            Accessible.name: row.name
                                            onClicked: Hub.setUpdateSelected(row.key, !row.selected)
                                        }
                                    }
                                    Item {
                                        width: 40; height: 40
                                        anchors.verticalCenter: parent.verticalCenter
                                        Rectangle {
                                            visible: row.kind === "system"
                                            anchors.fill: parent; radius: 10; color: Theme.control
                                            Logo { anchors.centerIn: parent; size: 26 }
                                        }
                                        Rectangle {
                                            visible: row.kind === "firmware"
                                            anchors.fill: parent; radius: 10; color: Theme.control
                                            Icon { anchors.centerIn: parent; name: "drivers"; size: 22; color: Theme.muted }
                                        }
                                        AppIcon { visible: row.kind !== "system" && row.kind !== "firmware"; appId: row.appId; name: row.name; source: row.icon; size: 40 }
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
                                    anchors.rightMargin: 16
                                    anchors.verticalCenter: head.verticalCenter
                                    spacing: 18
                                    PillButton {
                                        objectName: row.mine ? "updateNewsButton-" + row.key : ""
                                        visible: row.news !== ""
                                        small: true
                                        kind: "ghost"
                                        text: row.open ? "Hide" : "What's new"
                                        Accessible.name: "What's new in " + row.name
                                        onClicked: root.toggle(row.key)
                                    }
                                    Text {
                                        textFormat: Text.PlainText
                                        anchors.verticalCenter: parent.verticalCenter
                                        text: row.status === "staged" ? "Ready at restart"
                                            : row.status === "waiting" ? "Waiting"
                                            : row.status === "running" ? (row.kind === "firmware" && row.percent === 0 ? "Updating…" : row.percent + "%")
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
                                    PillButton {
                                        objectName: row.mine ? "firmwareButton-" + row.appId : ""
                                        visible: row.kind === "firmware" && row.status === ""
                                        anchors.verticalCenter: parent.verticalCenter
                                        small: true
                                        text: "Update"
                                        Accessible.name: "Update " + row.name
                                        onClicked: firmwareAsk.ask(row.appId)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            Text {
                objectName: "updatesBring"
                visible: text !== "" && Hub.updateCount > 0
                width: groups.width
                wrapMode: Text.Wrap
                textFormat: Text.PlainText
                text: Hub.updatesBring
                color: Theme.muted; font.family: Theme.font; font.pixelSize: 13
            }
            Row {
                visible: root.choosable
                spacing: 8
                bottomPadding: 8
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

    // Firmware: said first what it takes.
    Popup {
        id: firmwareAsk
        objectName: "firmwareAsk"
        property string device: ""
        property var info: ({})
        function ask(id) {
            device = id
            info = Hub.firmware(id)
            open()
        }
        parent: Overlay.overlay
        anchors.centerIn: parent
        modal: true
        focus: true   // Esc closes it
        width: 420
        padding: 22
        background: DialogFrame {}
        contentItem: Column {
            spacing: 8
            Text {
                textFormat: Text.PlainText
                width: parent.width; wrapMode: Text.WordWrap
                text: "Update " + (firmwareAsk.info.name || "") + "?"
                color: Theme.text; font.family: Theme.font; font.pixelSize: 17; font.weight: Font.DemiBold
            }
            Text {
                objectName: "firmwareWarning"
                textFormat: Text.PlainText
                width: parent.width; wrapMode: Text.WordWrap
                text: "Keep your PC plugged in, and don't turn it off or unplug anything until it's done. Turning it off halfway can leave this part not working."
                color: Theme.warn; font.family: Theme.font; font.pixelSize: 13
            }
            Text {
                textFormat: Text.PlainText
                visible: firmwareAsk.info.restart === true
                width: parent.width; wrapMode: Text.WordWrap
                text: "It goes in when your PC restarts. The screen can stay black for a few minutes."
                color: Theme.muted; font.family: Theme.font; font.pixelSize: 13
            }
            Text {
                objectName: "firmwareEncryption"
                textFormat: Text.PlainText
                visible: firmwareAsk.info.encryption === true
                width: parent.width; wrapMode: Text.WordWrap
                text: "If you have an encrypted disk, such as Windows with BitLocker, have its recovery key at hand: it can ask for it afterwards."
                color: Theme.muted; font.family: Theme.font; font.pixelSize: 13
            }
            Item { width: 1; height: 10 }
            Row {
                anchors.right: parent.right
                spacing: 8
                PillButton { objectName: "firmwareCancel"; small: true; text: "Cancel"; onClicked: firmwareAsk.close() }
                PillButton {
                    objectName: "firmwareConfirm"
                    small: true
                    kind: "primary"
                    text: "Update"
                    onClicked: { firmwareAsk.close(); Hub.installFirmware(firmwareAsk.device) }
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
        focus: true   // Esc closes it
        width: 420
        padding: 22
        closePolicy: Popup.CloseOnEscape
        onClosed: if (Hub.dependencyPrompt.length > 0) Hub.answerDependencies(false)
        background: DialogFrame {}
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
        focus: true   // Esc closes it
        width: 420
        padding: 22
        closePolicy: Popup.CloseOnEscape
        onClosed: if (Hub.selectionProblem !== "") Hub.dismissSelectionProblem()
        background: DialogFrame {}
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
