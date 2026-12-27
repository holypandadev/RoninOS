import QtQuick

// no tooltips here
Item {
    property var text
    property var target
    property string side
    property bool multiline
    property bool shown: false
    property bool presenting: false
    function present(delay) {}
    function dismiss() {}
}
