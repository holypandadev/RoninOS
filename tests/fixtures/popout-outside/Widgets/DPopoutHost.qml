import QtQuick
import qs.Common

// DPopoutHost without its looks: it opens, closes, and says what part of the window takes the clicks
Item {
    id: root

    required property var popoutHandle
    property bool connected: false
    property bool shouldBeVisible: false
    property bool isClosing: false
    readonly property bool contentActive: shouldBeVisible
    readonly property bool dragPassthrough: popoutHandle.dragPassthrough
    readonly property bool backgroundInteractive: popoutHandle.backgroundInteractive
    readonly property Component overlayContent: popoutHandle.overlayContent
    readonly property var contentWindow: IdleSurfaces.surfaces[popoutHandle.screen?.name ?? ""] ?? null
    readonly property Item maskItem: dragPassthrough ? null : (shouldBeVisible && backgroundInteractive ? background : body)
    readonly property bool sparesDock: shouldBeVisible && backgroundInteractive && !dragPassthrough && !overlayContent
    readonly property Item contentMaskItem: body
    readonly property rect renderBounds: popoutHandle.body
    // Not looked at here
    readonly property real dpr: 1
    readonly property real screenWidth: 0
    readonly property real screenHeight: 0
    readonly property real alignedX: 0
    readonly property real alignedY: 0
    readonly property real alignedWidth: 0
    readonly property real alignedHeight: 0
    readonly property real maxBodyWidth: 0
    readonly property real maxBodyHeight: 0
    readonly property real barX: 0
    readonly property real barY: 0
    readonly property real barWidth: 0
    readonly property real barHeight: 0

    readonly property real maskX: background.x
    readonly property real maskY: background.y
    readonly property real maskWidth: background.width
    readonly property real maskHeight: background.height

    signal opened
    signal popoutClosed
    signal closeAnimationFinished
    signal surfaceUnmapping
    signal backgroundClicked

    function open() {
        PopoutManager.showPopout(popoutHandle);
        surfaceRoot.parent = contentWindow.hostItem;
        shouldBeVisible = true;
    }

    function close() {
        shouldBeVisible = false;
        PopoutManager.hidePopout(popoutHandle);
        surfaceRoot.parent = root;
        popoutClosed();
    }

    Item {
        id: surfaceRoot
        readonly property var host: root

        // All but the bar
        Item {
            id: background
            y: 40
            width: 1000
            height: 560
        }
        Item {
            id: body
            x: root.popoutHandle.body.x
            y: root.popoutHandle.body.y
            width: root.popoutHandle.body.width
            height: root.popoutHandle.body.height
        }
    }
}
