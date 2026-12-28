import QtQuick

// Quickshell's: asked for before it has a window, it activates when the first one arrives, while the list is being set
QtObject {
    id: grab

    property list<var> windows: []
    property bool active: false
    property bool asked: false
    property bool settling: false
    property var admitted: []
    property var first: []
    signal cleared

    function activate(on) {
        settling = true;
        active = on;
        settling = false;
    }
    onActiveChanged: {
        if (settling)
            return;
        asked = active;
        if (!active)
            admitted = [];
        else if (windows.length)
            first = admitted = Array.from(windows);
        else
            activate(false);
    }
    onWindowsChanged: {
        if (!asked || !windows.length)
            return;
        admitted = Array.from(windows);
        if (!active) {
            first = admitted;
            activate(true);
        }
    }
}
