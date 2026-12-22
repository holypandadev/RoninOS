import QtQuick
import QtQuick.Controls.Basic
import RoninHub
import RoninHub.Core

// The PC's disks: RoninOS's own, only to see, and the others, to mount now or at every start.
Flickable {
    id: root
    contentHeight: page.height + 24
    clip: true
    boundsBehavior: Flickable.StopAtBounds
    ScrollBar.vertical: ScrollBar {}
    onVisibleChanged: if (visible) Disks.refresh()
    // A disk plugged in, or mounted by another app, shows by itself.
    Timer { running: root.visible; interval: 3000; repeat: true; onTriggered: Disks.refresh() }

    component UsedBar: Rectangle {
        property real used: -1
        visible: used >= 0
        width: Math.min(260, parent.width)
        height: 5
        radius: 2.5
        color: Theme.toggleOff
        Rectangle { width: Math.max(5, parent.width * Math.min(1, parent.used)); height: 5; radius: 2.5; color: parent.used > 0.95 ? Theme.warn : Theme.muted }
    }

    component DiskRow: Item {
        id: row
        required property var disk
        property bool first: false
        property bool own: false   // RoninOS's: no controls
        // narrow windows: the controls go under the texts
        readonly property bool stacked: !own && width < 640
        width: parent ? parent.width : 0
        height: stacked ? texts.implicitHeight + controls.height + 42 : Math.max(76, texts.implicitHeight + 28)
        Rectangle { visible: !row.first; width: parent.width; height: 1; color: Theme.line }
        Icon {
            id: diskIcon
            x: 20
            y: row.stacked ? 18 : (row.height - height) / 2
            name: "disk"; size: 22; color: Theme.muted
        }
        Column {
            id: texts
            x: 58
            y: row.stacked ? 14 : (row.height - height) / 2
            width: row.width - x - 18 - (row.own || row.stacked ? 0 : controls.width + 16)
            spacing: 4
            Text {
                textFormat: Text.PlainText
                width: parent.width; elide: Text.ElideRight
                text: row.disk.name
                color: Theme.text; font.family: Theme.font; font.pixelSize: 14; font.weight: Font.DemiBold
            }
            Text {
                textFormat: Text.PlainText
                width: parent.width; wrapMode: Text.WordWrap
                text: row.disk.detail
                color: Theme.muted; font.family: Theme.font; font.pixelSize: 13
            }
            Text {
                objectName: "diskProblem-" + row.disk.uuid
                textFormat: Text.PlainText
                visible: text !== ""
                width: parent.width; wrapMode: Text.WordWrap
                text: row.disk.problem || ""
                color: Theme.warn; font.family: Theme.font; font.pixelSize: 13
            }
            Item { visible: bar.visible; width: 1; height: 1 }
            UsedBar { id: bar; used: row.disk.used }
        }
        Row {
            id: controls
            visible: !row.own
            anchors.right: parent.right
            anchors.rightMargin: 18
            y: row.stacked ? texts.y + texts.height + 12 : (row.height - height) / 2
            height: 36
            spacing: 16
            Row {
                visible: row.disk.canStart === true
                height: parent.height
                spacing: 10
                Text {
                    textFormat: Text.PlainText
                    anchors.verticalCenter: parent.verticalCenter
                    text: "Mount at start"
                    color: Theme.muted; font.family: Theme.font; font.pixelSize: 13
                }
                Toggle {
                    objectName: "diskAtStart-" + row.disk.uuid
                    anchors.verticalCenter: parent.verticalCenter
                    checked: row.disk.atStart === true
                    enabled: Disks.working === ""
                    Accessible.name: "Mount " + row.disk.name + " when the PC starts"
                    onSwitched: (on) => Disks.setAtStart(row.disk.uuid, on)
                }
            }
            PillButton {
                objectName: "diskButton-" + row.disk.uuid
                visible: row.disk.canMount === true || row.disk.encrypted === true
                anchors.verticalCenter: parent.verticalCenter
                width: 104
                small: true
                enabled: Disks.working === ""
                text: Disks.working === row.disk.uuid ? "Working..."
                    : row.disk.encrypted ? "Unlock"
                    : row.disk.mounted ? "Unmount"
                    : row.disk.problem ? "Try again" : "Mount"
                Accessible.name: text + " " + row.disk.name
                onClicked: {
                    if (row.disk.encrypted)
                        Disks.openDisksApp()
                    else if (!row.disk.mounted)
                        Disks.mount(row.disk.uuid)
                    else if (row.disk.apps > 0)
                        unmountAsk.ask(row.disk)
                    else
                        Disks.unmount(row.disk.uuid)
                }
            }
        }
    }

    Column {
        id: page
        width: root.width - 14
        spacing: 0
        Header {
            width: parent.width
            title: "Disks"
            subtitle: "Use your other disks, and choose which ones are ready when the PC starts."
        }
        Item { width: 1; height: 24 }
        SectionTitle { visible: Disks.system.length > 0; text: "This PC" }
        Item { width: 1; height: 10 }
        Card {
            visible: Disks.system.length > 0
            width: parent.width
            padding: 0
            Column {
                width: parent.width
                Repeater {
                    model: Disks.system
                    delegate: DiskRow { required property var modelData; required property int index; disk: modelData; first: index === 0; own: true }
                }
            }
        }
        Item { width: 1; height: 24 }
        SectionTitle { text: "Other disks" }
        Item { width: 1; height: 10 }
        Card {
            objectName: "otherDisks"
            width: parent.width
            padding: 0
            Column {
                width: parent.width
                Repeater {
                    model: Disks.others
                    delegate: DiskRow { required property var modelData; required property int index; disk: modelData; first: index === 0 }
                }
                Item {
                    visible: Disks.others.length === 0
                    width: parent.width
                    height: 76
                    Text {
                        objectName: "noDisks"
                        textFormat: Text.PlainText
                        x: 20
                        width: parent.width - 40
                        anchors.verticalCenter: parent.verticalCenter
                        text: Disks.loaded ? "No other disks. Connect one and it shows here." : "Looking for disks..."
                        wrapMode: Text.WordWrap
                        color: Theme.muted; font.family: Theme.font; font.pixelSize: 14
                    }
                }
            }
        }
    }

    // Apps on the disk stop opening without it: said first.
    Popup {
        id: unmountAsk
        objectName: "unmountAsk"
        property var disk: ({})
        function ask(d) { disk = d; open() }
        parent: Overlay.overlay
        anchors.centerIn: parent
        modal: true
        width: 400
        padding: 22
        background: Rectangle { radius: 16; color: Theme.inner; border.color: Theme.line2 }
        contentItem: Column {
            spacing: 8
            Text {
                textFormat: Text.PlainText
                width: parent.width; wrapMode: Text.WordWrap
                text: "Unmount " + (unmountAsk.disk.name || "") + "?"
                color: Theme.text; font.family: Theme.font; font.pixelSize: 17; font.weight: Font.DemiBold
            }
            Text {
                objectName: "unmountWarning"
                textFormat: Text.PlainText
                width: parent.width; wrapMode: Text.WordWrap
                text: unmountAsk.disk.apps === 1 ? "1 app is on this disk. It won't open until you mount it again."
                                                 : (unmountAsk.disk.apps || 0) + " apps are on this disk. They won't open until you mount it again."
                color: Theme.muted; font.family: Theme.font; font.pixelSize: 13
            }
            Item { width: 1; height: 10 }
            Row {
                anchors.right: parent.right
                spacing: 8
                PillButton { objectName: "unmountCancel"; small: true; text: "Cancel"; onClicked: unmountAsk.close() }
                PillButton {
                    objectName: "unmountConfirm"
                    small: true
                    kind: "primary"
                    text: "Unmount"
                    onClicked: { unmountAsk.close(); Disks.unmount(unmountAsk.disk.uuid) }
                }
            }
        }
    }
}
