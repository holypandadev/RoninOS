import QtQuick
import RoninHub

// What a question or a picker is drawn on: a frame's tray with its panel.
Rectangle {
    radius: Theme.radius
    color: Theme.card
    border.color: Theme.line2
    Rectangle {
        anchors.fill: parent
        anchors.margins: 5
        radius: Theme.innerRadius
        color: Theme.inner
        border.color: Theme.line
    }
}
