pragma Singleton
import QtQuick

QtObject {
    property bool isHyprland: true
    readonly property bool useHyprlandFocusGrab: isHyprland
    readonly property bool usesOnDemandKeyboardFocus: false
    property string focusedScreen: "one"
    function getFocusedScreenName() {
        return focusedScreen;
    }
    function getScreenScale() {
        return 1;
    }
    function usesConnectedFrameChromeForScreen() {
        return false;
    }
}
