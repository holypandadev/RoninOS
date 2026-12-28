import QtQuick

QtObject {
    id: grab

    property list<var> windows: []
    property bool active: false
    signal cleared

    function end() {
        active = false;
        cleared();
    }
    onActiveChanged: {
        if (active)
            Hyprland.take(grab);
        else if (Hyprland.grab === grab)
            Hyprland.grab = null;
    }
}
