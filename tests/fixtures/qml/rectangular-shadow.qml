// RectangularShadow (Qt 6.9) as RoninDE sets it, from RoninDE.Compat on Qt 6.8.
// Exits 0 when it builds and keeps the values, 1-2 otherwise.
import QtQuick
import QtQuick.Effects
import RoninDE.Compat

Item {
    width: 200; height: 100
    Rectangle { id: card; anchors.fill: parent; anchors.margins: 20; radius: 12 }
    RectangularShadow {
        id: shadow
        anchors.fill: card
        radius: card.radius
        blur: 18
        offset.y: 3
        spread: 1
        color: "#80000000"
        cached: true
    }
    Timer {
        interval: 0; running: true
        onTriggered: {
            if (shadow.radius !== 12 || shadow.blur !== 18 || shadow.spread !== 1 || !shadow.cached) { Qt.exit(1); return; }
            if (shadow.offset.y !== 3 || shadow.width !== card.width) { Qt.exit(2); return; }
            Qt.exit(0);
        }
    }
}
