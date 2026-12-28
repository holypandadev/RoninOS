import QtQuick

QtObject {
    property var screen: null
    property bool visible: true
    property color color
    property int exclusiveZone: 0
    property real implicitWidth: 0
    property real implicitHeight: 0
    property bool inputOnly: false
    property Region mask: null
    property Edges anchors: Edges {}
    property Edges margins: Edges {}
    default property list<QtObject> data
}
