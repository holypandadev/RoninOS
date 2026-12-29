import QtQuick

QtObject {
    property var asked: []
    function activate() {
        asked = asked.concat(["to the front"]);
    }
}
