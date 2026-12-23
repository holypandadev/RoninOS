import QtQuick
import RoninHub
import RoninHub.Core

// An app's button in a list or the banner: Install, how far its job is, then Open.
Item {
    id: root
    property string appId
    property bool installed
    property string status
    property int percent
    readonly property string text: button.text
    property alias buttonName: button.objectName
    implicitWidth: 84
    implicitHeight: 34
    function press() { button.clicked() }

    // the button is off while the app opens: a second click on it stays here, and doesn't open the app's page
    MouseArea { anchors.fill: parent }
    PillButton {
        id: button
        anchors.fill: parent
        visible: root.status === ""
        small: true
        kind: root.installed ? "secondary" : "primary"
        text: root.installed ? (Hub.opening === root.appId ? "Opening…" : "Open") : "Install"
        enabled: Hub.opening !== root.appId
        Accessible.name: text + " " + (Hub.app(root.appId).name || "")
        onClicked: {
            const app = Hub.app(root.appId)
            if (app.installedKind)
                Hub.open(root.appId, app.installedKind)
            else
                Hub.install(root.appId, app.preferredKind)
        }
    }
    ProgressPill {
        anchors.fill: parent
        visible: root.status !== ""
        percent: root.percent
        fontSize: 13
        text: root.status === "waiting" ? "Waiting" : root.percent + "%"
    }
}
