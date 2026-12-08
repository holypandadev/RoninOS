// RectangularShadow for Qt 6.8, written for RoninOS (QtQuick.Effects has it from Qt 6.9).
// A blurred rounded rectangle behind the item it fills, with the same properties RoninDE sets:
// blur (pixels), color, offset, radius, spread, cached. "material" is accepted and ignored.
import QtQuick
import QtQuick.Effects

Item {
    id: root
    property real blur: 10
    property bool cached: false
    property color color: "black"
    property vector2d offset: Qt.vector2d(0, 0)
    property real radius: 0
    property real spread: 0
    property var material: null

    Rectangle {
        id: shape
        x: root.offset.x - root.spread
        y: root.offset.y - root.spread
        width: root.width + 2 * root.spread
        height: root.height + 2 * root.spread
        radius: Math.max(0, root.radius + root.spread)
        color: root.color
        visible: false
        layer.enabled: true
    }
    MultiEffect {
        source: shape
        x: shape.x; y: shape.y; width: shape.width; height: shape.height
        autoPaddingEnabled: true
        blurEnabled: root.blur > 0
        blur: 1.0
        blurMax: Math.min(64, Math.max(1, Math.round(root.blur)))
        layer.enabled: root.cached
    }
}
