pragma Singleton
import QtQuick

// Only what a row reads: this test is about clicks, not looks.
QtObject {
    property color none: "gray"
    function foregroundColor(c, floating) { return none; }
    function isFloatingWindow(item) { return false; }
    function withAlpha(c, a) { return none; }
    function motionMs(ms) { return 0; }
    property color primary: none
    property color selectedContainer: none
    property real groupedListInnerRadius: 0
    property real groupedListOuterRadius: 0
    property int listItemHeight: 40
    property int shorterDuration: 0
    property int tooltipDelay: 500
    property color cardSurface: none
    property color onSurface: none
    property color onSurfaceVariant: none
    property color onSurface_38: none
    property color onSelectedContainer: none
    property color outlineMedium: none
    property color surfaceText: none
    property int layerOutlineWidth: 0
    property real cornerRadius: 0
    property real cornerRadiusM: 0
    property bool enableRippleEffects: false
    property bool reduceMotion: true
    property real stateLayerPressed: 0.1
    property real stateLayerFocus: 0.1
    property real stateLayerHover: 0.1
    property QtObject expressiveDurations: QtObject { property int expressiveFastEffects: 0 }
    property QtObject expressiveCurves: QtObject { property var expressiveFastEffects: [0, 0, 1, 1, 1, 1] }
}
