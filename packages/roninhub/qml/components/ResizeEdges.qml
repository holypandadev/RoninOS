import QtQuick

// A window without a frame still resizes from its edges and corners, unless it is maximized.
Item {
    id: root
    objectName: "resizeEdges"
    required property Window window
    anchors.fill: parent
    visible: window.visibility === Window.Windowed
    readonly property int grip: 6

    component Edge: MouseArea {
        property int edges
        onPressed: root.window.startSystemResize(edges)
    }

    Edge { edges: Qt.LeftEdge; x: 0; y: root.grip; width: root.grip; height: root.height - 2 * root.grip; cursorShape: Qt.SizeHorCursor }
    Edge { edges: Qt.RightEdge; x: root.width - root.grip; y: root.grip; width: root.grip; height: root.height - 2 * root.grip; cursorShape: Qt.SizeHorCursor }
    Edge { edges: Qt.TopEdge; x: root.grip; y: 0; width: root.width - 2 * root.grip; height: root.grip; cursorShape: Qt.SizeVerCursor }
    Edge { edges: Qt.BottomEdge; x: root.grip; y: root.height - root.grip; width: root.width - 2 * root.grip; height: root.grip; cursorShape: Qt.SizeVerCursor }
    Edge { edges: Qt.TopEdge | Qt.LeftEdge; x: 0; y: 0; width: root.grip; height: root.grip; cursorShape: Qt.SizeFDiagCursor }
    Edge { edges: Qt.TopEdge | Qt.RightEdge; x: root.width - root.grip; y: 0; width: root.grip; height: root.grip; cursorShape: Qt.SizeBDiagCursor }
    Edge { edges: Qt.BottomEdge | Qt.LeftEdge; x: 0; y: root.height - root.grip; width: root.grip; height: root.grip; cursorShape: Qt.SizeBDiagCursor }
    Edge { edges: Qt.BottomEdge | Qt.RightEdge; x: root.width - root.grip; y: root.height - root.grip; width: root.grip; height: root.grip; cursorShape: Qt.SizeFDiagCursor }
}
