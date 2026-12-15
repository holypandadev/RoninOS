// RoninOS: the bar's updates icon shows RoninHub's updates (owner 2026-12-11), in place of DMS's own
// updater, which RoninOS turns off. RoninHub writes ~/.local/state/roninhub/updates.json:
// {"count": <rows on its Updates page>, "restart": <something waits for a restart>,
//  "failed": <the last check couldn't read the list: count is from the one before>}.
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

BasePill {
    id: root

    property var widgetData: null
    property bool isActive: false

    property int updateCount: 0
    property bool restartNeeded: false
    property bool checkFailed: false
    readonly property bool hasUpdates: updateCount > 0
    readonly property bool hideWhenIdle: widgetData?.hideWhenIdle === true
    readonly property bool shouldHide: hideWhenIdle && !hasUpdates && !restartNeeded
    readonly property string iconName: restartNeeded ? "restart_alt" : (hasUpdates ? "system_update_alt" : (checkFailed ? "sync_problem" : "check_circle"))
    readonly property color iconColor: (hasUpdates || restartNeeded) ? Theme.primary : (isActive ? Theme.primary : Theme.surfaceText)

    width: shouldHide ? 0 : (isVerticalOrientation ? barThickness : visualWidth)
    height: shouldHide ? 0 : (isVerticalOrientation ? visualHeight : barThickness)
    visible: !shouldHide
    opacity: shouldHide ? 0 : 1

    function readState(text) {
        try {
            const s = JSON.parse(text);
            root.updateCount = Math.max(0, parseInt(s.count) || 0);
            root.restartNeeded = s.restart === true;
            root.checkFailed = s.failed === true;
        } catch (e) {
            root.updateCount = 0;
            root.restartNeeded = false;
            root.checkFailed = false;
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

    // The watch cannot see a file that does not exist yet: look again now and then.
    Timer {
        interval: 60000
        running: true
        repeat: true
        onTriggered: stateFile.reload()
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
