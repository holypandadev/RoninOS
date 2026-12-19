import QtQuick
import QtQuick.Shapes
import RoninHub

// A line icon from RoninHub's set, drawn on a 24x24 grid like the mockups.
Item {
    id: root
    property string name
    property color color: Theme.text
    property real size: 18
    property real strokeWidth: 1.7
    width: size
    height: size

    readonly property var paths: ({
        "discover": "M3.0 12.0a9.0 9.0 0 1 0 18.0 0a9.0 9.0 0 1 0 -18.0 0 M15.5 8.5l-2 5-5 2 2-5z",
        "library": "M5.5 4.0h4.0a1.5 1.5 0 0 1 1.5 1.5v4.0a1.5 1.5 0 0 1 -1.5 1.5h-4.0a1.5 1.5 0 0 1 -1.5 -1.5v-4.0a1.5 1.5 0 0 1 1.5 -1.5z M14.5 4.0h4.0a1.5 1.5 0 0 1 1.5 1.5v4.0a1.5 1.5 0 0 1 -1.5 1.5h-4.0a1.5 1.5 0 0 1 -1.5 -1.5v-4.0a1.5 1.5 0 0 1 1.5 -1.5z M5.5 13.0h4.0a1.5 1.5 0 0 1 1.5 1.5v4.0a1.5 1.5 0 0 1 -1.5 1.5h-4.0a1.5 1.5 0 0 1 -1.5 -1.5v-4.0a1.5 1.5 0 0 1 1.5 -1.5z M14.5 13.0h4.0a1.5 1.5 0 0 1 1.5 1.5v4.0a1.5 1.5 0 0 1 -1.5 1.5h-4.0a1.5 1.5 0 0 1 -1.5 -1.5v-4.0a1.5 1.5 0 0 1 1.5 -1.5z",
        "updates": "M12 4v11 M7 10l5 5 5-5 M5 20h14",
        "addons": "M10 4h4v3a2 2 0 1 0 4 0V4 M7.0 4.0h10.0a3.0 3.0 0 0 1 3.0 3.0v10.0a3.0 3.0 0 0 1 -3.0 3.0h-10.0a3.0 3.0 0 0 1 -3.0 -3.0v-10.0a3.0 3.0 0 0 1 3.0 -3.0z",
        "search": "M4.5 11.0a6.5 6.5 0 1 0 13.0 0a6.5 6.5 0 1 0 -13.0 0 M16 16l4 4",
        "check": "M5 12.5l4.5 4.5L19 7.5",
        "back": "M15 5l-7 7 7 7",
        "info": "M3.0 12.0a9.0 9.0 0 1 0 18.0 0a9.0 9.0 0 1 0 -18.0 0 M12 11v5M12 8v.01",
        "help": "M3.0 12.0a9.0 9.0 0 1 0 18.0 0a9.0 9.0 0 1 0 -18.0 0 M9.5 9.5a2.5 2.5 0 1 1 3.5 2.3c-.6.3-1 .8-1 1.5v.2M12 17v.01",
        "ext": "M14 4h6v6M20 4l-9 9 M18 14v5a1 1 0 0 1-1 1H5a1 1 0 0 1-1-1V7a1 1 0 0 1 1-1h5",
        "clock": "M3.0 12.0a9.0 9.0 0 1 0 18.0 0a9.0 9.0 0 1 0 -18.0 0 M12 7v5l3 2",
        "disk": "M4.0 6.0a8.0 3.0 0 1 0 16.0 0a8.0 3.0 0 1 0 -16.0 0 M4 6v12c0 1.7 3.6 3 8 3s8-1.3 8-3V6M4 12c0 1.7 3.6 3 8 3s8-1.3 8-3",
        "restart": "M4 12a8 8 0 1 0 2.5-5.8 M4 4v4h4",
        "chev": "M6 9l6 6 6-6",
        "games": "M7.0 7.0h10.0a4.0 4.0 0 0 1 4.0 4.0v2.0a4.0 4.0 0 0 1 -4.0 4.0h-10.0a4.0 4.0 0 0 1 -4.0 -4.0v-2.0a4.0 4.0 0 0 1 4.0 -4.0z M7 12h3M8.5 10.5v3 M15 11v.01M17 13v.01",
        "create": "M12 19l7-7 3 3-7 7-3-3z M18 13l-1.5-7.5L2 2l3.5 14.5L13 18l5-5z M2 2l7.6 7.6 M9.0 11.0a2.0 2.0 0 1 0 4.0 0a2.0 2.0 0 1 0 -4.0 0",
        "develop": "M8 7l-5 5 5 5 M16 7l5 5-5 5",
        "office": "M14 3H7a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h10a2 2 0 0 0 2-2V8z M14 3v5h5 M9 13h6M9 17h6",
        "chat": "M4 5h16v11H9l-5 4z",
        "music": "M9 18V5l12-2v13 M3.0 18.0a3.0 3.0 0 1 0 6.0 0a3.0 3.0 0 1 0 -6.0 0 M15.0 16.0a3.0 3.0 0 1 0 6.0 0a3.0 3.0 0 1 0 -6.0 0",
        "tools": "M14.7 6.3a4 4 0 0 0-5.4 5.4L3 18l3 3 6.3-6.3a4 4 0 0 0 5.4-5.4l-2.5 2.5-2.4-.6-.6-2.4z",
        "sparkle": "M12 4l1.8 4.6L18.5 10l-4.7 1.6L12 16l-1.8-4.4L5.5 10l4.7-1.4z",
        "desktop": "M4.0 5.0h16.0a1.0 1.0 0 0 1 1.0 1.0v9.0a1.0 1.0 0 0 1 -1.0 1.0h-16.0a1.0 1.0 0 0 1 -1.0 -1.0v-9.0a1.0 1.0 0 0 1 1.0 -1.0z M9 20h6 M12 16v4",
        "drivers": "M3 7h18v10H3z M7 17v3 M11 17v3 M6.0 12.0a2.0 2.0 0 1 0 4.0 0a2.0 2.0 0 1 0 -4.0 0 M14 10h4 M14 14h4",
        "settings": "M9.0 12.0a3.0 3.0 0 1 0 6.0 0a3.0 3.0 0 1 0 -6.0 0 M12 3v2.5M12 18.5V21M3 12h2.5M18.5 12H21M5.6 5.6l1.8 1.8M16.6 16.6l1.8 1.8M5.6 18.4l1.8-1.8M16.6 7.4l1.8-1.8",
        "plus": "M12 5v14M5 12h14",
        "chev-right": "M9 6l6 6-6 6",
        "win-minimize": "M6 12h12",
        "win-maximize": "M6 6h12v12H6z",
        "win-restore": "M5 9h10v10H5z M9 9V5h10v10h-4",
        "win-close": "M6 6l12 12M18 6L6 18"
    })

    Shape {
        anchors.fill: parent
        preferredRendererType: Shape.CurveRenderer
        transform: Scale { xScale: root.size / 24; yScale: root.size / 24 }
        ShapePath {
            strokeColor: root.color
            strokeWidth: root.strokeWidth
            fillColor: "transparent"
            capStyle: ShapePath.RoundCap
            joinStyle: ShapePath.RoundJoin
            PathSvg { path: root.paths[root.name] || "" }
        }
    }
}
