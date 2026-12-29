pragma Singleton
import QtQuick

QtObject {
    property var focusedWorkspace: null
    property var toplevels: ({ values: [] })
    // The grab in force. There is only one: another that comes ends it, and so does a click outside its windows
    property var grab: null
    function take(next) {
        const old = grab;
        if (old === next)
            return;
        grab = next;
        if (old)
            Qt.callLater(() => old.end()); // it hears of it later
    }
    function click(window) {
        if (grab && Array.from(grab.windows).indexOf(window) === -1)
            take(null);
    }
}
