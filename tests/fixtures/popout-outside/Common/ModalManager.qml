pragma Singleton
import QtQuick

QtObject {
    property var currentModalsByScreen: ({})
    function closeAllModalsExcept(modal) {}
}
