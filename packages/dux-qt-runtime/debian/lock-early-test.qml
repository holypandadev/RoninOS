import QtQuick
import Quickshell
import Quickshell.Wayland

// Locks, and opens again (TEST_CASE opened), or opens and locks once more (again), before the compositor has answered.
// Then it goes on for a moment, and ends well if it is locked as it should be. In memory it goes on for as long as the shell
// waits to give back what a lock screen used.
ShellRoot {
    id: root

    readonly property string which: Quickshell.env("TEST_CASE")

    WlSessionLock {
        id: lock

        WlSessionLockSurface {}
    }

    Timer {
        interval: 200
        running: true
        onTriggered: {
            lock.locked = true;
            if (root.which !== "unplugged")
                lock.locked = false;
            if (root.which === "again")
                lock.locked = true;
        }
    }

    Timer {
        interval: root.which === "memory" ? 14000 : 1200
        running: true
        onTriggered: Qt.exit(lock.locked === (root.which === "again" || root.which === "unplugged") ? 0 : 3)
    }
}
