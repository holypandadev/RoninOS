// RoninOS: the bar's updates icon shows RoninHub's updates (owner 2026-12-11), in place of DMS's own
// updater, which RoninOS turns off. RoninHub writes ~/.local/state/roninhub/updates.json:
// {"count": <rows on its Updates page>, "restart": <something waits for a restart>,
//  "failed": <the last check couldn't read the list: count is from the one before>,
//  "checked": <when the last check that worked ran, in seconds>}.
// What it shows comes from roninos-updates-state.js: a failed or old check shows a problem.
// A click opens RoninHub on its Updates page. Installed over DMS's SystemUpdate.qml by debian/rules.
import QtCore
import QtQuick
import Quickshell
import Quickshell.Io
import qs.Common
import qs.Modules.DBar
import qs.Modules.Plugins
import qs.Services
import qs.DCommon.Widgets
import "roninos-updates-state.js" as UpdatesState

BasePill {
    id: root

    property var widgetData: null
    property bool isActive: false

    // when the session last started or woke from sleep: the check runs then (roninhub-check.timer),
    // and an old state just after it is pending, not a problem. Until the session's own start is
    // read (sessionClock), the widget's start; a restart of DMS or the bar doesn't move it.
    property real awakeSince: Date.now() / 1000
    property real lastTick: Date.now() / 1000
    property var barState: UpdatesState.barState("", Date.now() / 1000, 0)
    readonly property int updateCount: barState.count
    readonly property bool restartNeeded: barState.restart
    readonly property bool hasUpdates: updateCount > 0
    readonly property bool hideWhenIdle: widgetData?.hideWhenIdle === true
    readonly property bool shouldHide: UpdatesState.hidden(root.barState, root.hideWhenIdle)
    readonly property string iconName: UpdatesState.iconName(root.barState)
    readonly property color iconColor: (hasUpdates || restartNeeded) ? Theme.primary : (isActive ? Theme.primary : Theme.surfaceText)

    width: shouldHide ? 0 : (isVerticalOrientation ? barThickness : visualWidth)
    height: shouldHide ? 0 : (isVerticalOrientation ? visualHeight : barThickness)
    visible: !shouldHide
    opacity: shouldHide ? 0 : 1

    property string stateText: ""

    function readState(text) {
        root.stateText = text;
        const now = Date.now() / 1000;
        root.barState = UpdatesState.barState(text, now, now - root.awakeSince);
    }

    // the session's start and now, on the monotonic clock (it stops while the PC sleeps)
    Process {
        id: sessionClock
        running: true
        command: ["sh", "-c", "echo $(systemctl --user show -p UserspaceTimestampMonotonic --value) $(python3 -c 'import time; print(time.monotonic_ns() // 1000)')"]
        stdout: StdioCollector {
            onStreamFinished: {
                const awake = UpdatesState.awakeSeconds(text);
                if (awake !== null) {
                    root.awakeSince = Date.now() / 1000 - awake;
                    root.readState(root.stateText);
                }
            }
        }
    }

    FileView {
        id: stateFile
        path: Paths.strip(StandardPaths.writableLocation(StandardPaths.GenericStateLocation)) + "/roninhub/updates.json"
        blockLoading: false
        watchChanges: true
        printErrors: false
        onFileChanged: reload()
        onLoaded: root.readState(stateFile.text())
        onLoadFailed: root.readState("{}")
    }

    // The watch cannot see a file that does not exist yet: look again now and then. The same state
    // also grows old with time: weigh it again against the clock.
    Timer {
        interval: 60000
        running: true
        repeat: true
        onTriggered: {
            // a tick far later than a minute: the PC slept in between
            const now = Date.now() / 1000;
            if (now - root.lastTick > 5 * 60)
                root.awakeSince = now;
            root.lastTick = now;
            root.readState(root.stateText);
            stateFile.reload();
        }
    }

    content: Component {
        Item {
            implicitWidth: root.isVerticalOrientation ? root.widgetThickness : updaterRow.implicitWidth
            implicitHeight: root.widgetThickness

            DIcon {
                anchors.centerIn: parent
                visible: root.isVerticalOrientation
                name: root.iconName
                size: Theme.barIconSize(root.barThickness, -4, root.barConfig?.maximizeWidgetIcons, root.barConfig?.iconScale)
                color: root.iconColor
            }

            Rectangle {
                width: BarMetrics.badgeSize
                height: BarMetrics.badgeSize
                radius: Theme.cornerRadiusFull
                color: Theme.error
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.rightMargin: (barConfig?.widgetPadding ?? SettingsData.barWidgetPaddingDefault) === 0 ? 0 : BarMetrics.badgeInset
                anchors.topMargin: (barConfig?.widgetPadding ?? SettingsData.barWidgetPaddingDefault) === 0 ? 0 : BarMetrics.badgeInset
                visible: root.isVerticalOrientation && root.hasUpdates
            }

            Row {
                id: updaterRow
                anchors.centerIn: parent
                spacing: Theme.spacingXS
                visible: !root.isVerticalOrientation

                DIcon {
                    anchors.verticalCenter: parent.verticalCenter
                    name: root.iconName
                    size: Theme.barIconSize(root.barThickness, -4, root.barConfig?.maximizeWidgetIcons, root.barConfig?.iconScale)
                    color: root.iconColor
                }

                StyledText {
                    anchors.verticalCenter: parent.verticalCenter
                    text: root.updateCount.toString()
                    font.pixelSize: Theme.barTextSize(root.barThickness, root.barConfig?.fontScale, root.barConfig?.maximizeWidgetText)
                    color: Theme.widgetTextColor
                    visible: root.hasUpdates
                }
            }
        }
    }

    MouseArea {
        z: 1
        x: -root.leftMargin
        y: -root.topMargin
        width: root.width + root.leftMargin + root.rightMargin
        height: root.height + root.topMargin + root.bottomMargin
        cursorShape: Qt.PointingHandCursor
        onPressed: mouse => {
            root.triggerRipple(this, mouse.x, mouse.y);
            Quickshell.execDetached(["roninhub", "--page", "updates"]);
        }
    }
}
