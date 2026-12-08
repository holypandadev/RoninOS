// Qt.labs.synchronizer as RoninDE uses it: "Synchronizer on <prop> { property alias source: <other> }".
// Exits 0 when the two properties stay in step both ways, 1-4 at the first step that fails.
import QtQuick
import Qt.labs.synchronizer

Item {
    id: root
    property int a: 5
    property bool flag: true

    Item {
        id: child
        property int b: 0
        Synchronizer on b { property alias source: root.a }
    }
    Item {
        id: other
        property bool searching: false
        Synchronizer on searching { property alias target: root.flag }
    }

    Timer {
        interval: 0; running: true
        onTriggered: {
            if (child.b !== 5 || other.searching !== true) { Qt.exit(1); return; }   // starts from the alias side
            child.b = 7;
            if (root.a !== 7) { Qt.exit(2); return; }                                 // on-property -> alias
            root.a = 9;
            if (child.b !== 9) { Qt.exit(3); return; }                                // alias -> on-property
            root.flag = false;
            if (other.searching !== false) { Qt.exit(4); return; }
            Qt.exit(0);
        }
    }
}
