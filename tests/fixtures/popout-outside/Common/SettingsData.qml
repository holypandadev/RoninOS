pragma Singleton
import QtQuick

QtObject {
    property bool connectedFrameModeActive: false
    property bool frameEnabled: false
    property var frameScreenPreferences: []
    property var dockConfigs: []
    property var barConfigs: []
    readonly property int barInnerPaddingDefault: 4
    function getPrimaryBarConfig() {
        return null;
    }
    function barConnectsPopouts() {
        return false;
    }
}
