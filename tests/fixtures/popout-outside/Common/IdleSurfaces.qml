pragma Singleton
import QtQuick

QtObject {
    property var surfaces: ({})
    function register(kind, name, surface) {
        surfaces[name] = surface;
    }
    function unregister(kind, name, surface) {
        if (surfaces[name] === surface)
            delete surfaces[name];
    }
}
