import QtQuick
import RoninHub
import RoninHub.Core

// Takes back what waits for its turn (RoninHub is busy with something else): nothing of it has begun.
PillButton {
    property string job       // its key
    property string what      // "removing Firefox", for a screen reader
    visible: (Hub.revision, job !== "" && Hub.waitingJob === job)
    small: true
    text: "Cancel"
    Accessible.name: "Cancel " + what
    onClicked: Hub.cancel(job)
}
