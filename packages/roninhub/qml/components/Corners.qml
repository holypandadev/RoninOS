import QtQuick
import QtQuick.Shapes
import RoninHub

// Rounds a picture's corners: covers what is outside the rounded rectangle with the colour behind it.
Shape {
    id: root
    property color color: Theme.inner
    property real radius: 8
    anchors.fill: parent
    preferredRendererType: Shape.CurveRenderer
    function corner(x, y, dx, dy) {
        const r = radius
        return "M" + x + " " + y + "L" + (x + dx * r) + " " + y + "A" + r + " " + r + " 0 0 " + (dx === dy ? 0 : 1) + " " + x + " " + (y + dy * r) + "Z"
    }
    ShapePath {
        strokeWidth: -1
        fillColor: root.color
        PathSvg { path: root.corner(0, 0, 1, 1) + root.corner(root.width, 0, -1, 1) + root.corner(0, root.height, 1, -1) + root.corner(root.width, root.height, -1, -1) }
    }
}
