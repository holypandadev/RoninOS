import QtQuick
import qs.Common
import "Widgets"

// A panel of the bar as DPopout and DPopoutHost open and close it, with their own focus state, grab and manager
Item {
    id: popout

    property var screen: ({ name: "one" })
    property var window: null
    property bool shouldBeVisible: false
    property bool isClosing: false
    property var customKeyboardFocus: null
    property bool dragPassthrough: false
    property bool stuck: false // asked to open, it never does
    property int slow: 0
    property alias grab: grab

    // DPopoutHost
    readonly property var popoutHandle: popout
    readonly property bool keyboardSettled: shouldBeVisible && _keyboardReady
    readonly property int surfaceKeyboardFocus: state.focus
    property bool _keyboardReady: false

    KeyboardFocusState {
        id: state
        active: !popout.dragPassthrough && popout.shouldBeVisible && popout._keyboardReady
        customFocus: popout.customKeyboardFocus
    }

    DFocusGrab {
        id: grab
        keyboardWindow: popout.window?.activeHost ? popout.window : null
        wanted: KeyboardFocus.wantsGrab(popout.shouldBeVisible && !popout.dragPassthrough, popout.customKeyboardFocus)
        handingOver: !!PopoutManager.handOvers[popout.screen.name]
        onActiveChanged: popout.window.note((active ? "grab " : "release ") + popout.objectName)
    }

    function open() {
        PopoutManager.showPopout(popout);
        if (!stuck)
            attach.restart();
    }

    function close() {
        attach.stop();
        PopoutManager.endHandOver(popout);
        isClosing = true;
        shouldBeVisible = false;
        _keyboardReady = false;
        detach.restart();
    }

    Timer {
        id: attach
        interval: popout.slow
        onTriggered: {
            popout.window.hosts = popout.window.hosts.filter(h => h !== popout).concat([popout]);
            popout.isClosing = false;
            popout.shouldBeVisible = true;
            Qt.callLater(() => popout._keyboardReady = popout.shouldBeVisible);
        }
    }

    Timer {
        id: detach
        interval: 60
        onTriggered: {
            if (popout.shouldBeVisible)
                return;
            if (PopoutManager.handOvers[popout.screen.name])
                return restart();
            grab.releaseBeforeUnmap();
            popout.window.hosts = popout.window.hosts.filter(h => h !== popout);
            popout.isClosing = false;
            PopoutManager.hidePopout(popout);
        }
    }
}
