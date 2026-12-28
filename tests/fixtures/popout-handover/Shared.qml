import QtQuick
import "Widgets"

// The window all the panels of a screen share, with what it asks of the keyboard written down
Item {
    id: shared

    property var hosts: []
    readonly property var activeHost: hosts.length ? hosts[hosts.length - 1] : null
    property string screenName: "one"
    property var log: []
    property alias asked: handOver.focus

    function note(what) {
        log = log.concat([what]);
    }

    PopoutHandOver {
        id: handOver
        activeHost: shared.activeHost
        screenName: shared.screenName
        onFocusChanged: shared.note(focus)
    }
}
