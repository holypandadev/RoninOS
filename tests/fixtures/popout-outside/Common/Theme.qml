pragma Singleton
import QtQuick

QtObject {
    readonly property int popoutAnimationDuration: 0
    readonly property real effectScaleCollapsed: 1
    readonly property real effectAnimOffset: 0
    readonly property real windowRadius: 0
    readonly property bool blurLayersActive: false
    readonly property bool connectedSurfaceBlurEnabled: false
    readonly property color connectedSurfaceColor: "black"
    readonly property color readableSurface: "black"
    function barThickness() {
        return 40;
    }
}
