import QtQuick
import qs.Widgets

DPopout {
    property rect body: Qt.rect(600, 50, 300, 300)
    backgroundInteractive: !busy
    property bool busy: false // a password is being asked
    onBackgroundClicked: close()
}
