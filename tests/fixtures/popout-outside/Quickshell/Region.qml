import QtQuick

// Quickshell's: a rectangle, or that of an item, with the ones inside it added or taken away in order
QtObject {
    id: region

    property Item item: null
    property real x: 0
    property real y: 0
    property real width: 0
    property real height: 0
    property int intersection: 0
    default property list<QtObject> regions

    function has(px, py) {
        const at = item ? Qt.rect(item.x, item.y, item.width, item.height) : Qt.rect(x, y, width, height);
        let inside = px >= at.x && px < at.x + at.width && py >= at.y && py < at.y + at.height;
        for (const other of regions) {
            const there = other.has(px, py);
            inside = other.intersection === Intersection.Subtract ? inside && !there : inside || there;
        }
        return inside;
    }
}
