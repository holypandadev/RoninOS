// The row of the package (DCommon/Widgets/DListItem.qml) in a list that scrolls and reorders, with the System Monitor's own
// lines that say when its order waits (Hold.qml, cut out of ProcessesView.qml by dms.bats).
import QtQuick
import QtTest
import qs.DCommon.Widgets

Item {
    width: 400
    height: 400

    ListModel { id: rows }
    // a sample of the System Monitor: the third row leaves its place and comes back further down, unless the order waits
    function sample() {
        if (!hold.shouldUpdate)
            return false;
        const pid = rows.get(2).pid;
        rows.remove(2);
        list.forceLayout();
        rows.insert(8, { pid: pid });
        list.forceLayout();
        return true;
    }

    Hold {
        id: hold
        anchors.fill: parent

        ListView {
            id: list
            anchors.fill: parent
            model: rows
            delegate: DListItem {
                required property int pid
                width: ListView.view.width
                height: 40
                // the package before the fix has none of these: it must fail for the clicks it loses
                readonly property bool waits: this["held"] ?? false
                onWaitsChanged: if (waits && "heldRow" in hold) hold["heldRow"] = this
                Component.onCompleted: if ("menuPressLimit" in this) this["menuPressLimit"] = 0
                onContextMenuRequested: test.menus.push(pid)
                onClicked: test.clicks.push(pid)
            }
        }
    }

    TestCase {
        id: test
        name: "PressRow"
        when: windowShown
        property var menus: []
        property var clicks: []

        function init() {
            rows.clear();
            for (let i = 0; i < 60; i++)
                rows.append({ pid: 100 + i });
            list.positionViewAtBeginning();
            list.forceLayout();
            waitForRendering(list);
            tryVerify(() => hold.shouldUpdate, 1000);
            menus = [];
            clicks = [];
        }

        function test_right_click_while_the_list_moves() {
            mousePress(list, 200, 100, Qt.RightButton);
            sample();
            wait(50);
            mouseRelease(list, 200, 100, Qt.RightButton);
            compare(menus, [102]);
        }

        function test_slow_right_click() {
            mousePress(list, 200, 100, Qt.RightButton);
            wait(1200);
            sample();
            mouseRelease(list, 200, 100, Qt.RightButton);
            compare(menus, [102]);
        }

        function test_left_click_while_the_list_moves() {
            mousePress(list, 200, 100, Qt.LeftButton);
            sample();
            wait(50);
            mouseRelease(list, 200, 100, Qt.LeftButton);
            compare(clicks, [102]);
        }

        function test_a_finger_taps_while_the_list_moves() {
            const touch = touchEvent(list);
            touch.press(1, list, 200, 100).commit();
            sample();
            wait(50);
            touch.release(1, list, 200, 100).commit();
            compare(menus, [102]);
        }

        function test_a_finger_scrolls() {
            const touch = touchEvent(list);
            touch.press(1, list, 200, 300).commit();
            for (let y = 290; y >= 100; y -= 10) {
                touch.move(1, list, 200, y).commit();
                wait(5);
            }
            touch.release(1, list, 200, 100).commit();
            verify(list.contentY > 0, "the list scrolls");
            compare(menus, []);
            compare(clicks, []);
        }

        // the order moves again after a click, and without waiting for a release that may never come: a press that leaves
        // the row, a pressed row that goes away, and a list that closes
        function test_the_list_moves_again_data() {
            const all = [{ tag: "click", by: "left" }];
            for (const by of ["left", "right", "finger"])
                for (const how of ["leaves", "goes", "closes"])
                    all.push({ tag: by + " " + how, by: by, how: how });
            return all;
        }
        function test_the_list_moves_again(data) {
            verify(sample(), "it moves before");
            const button = data.by === "right" ? Qt.RightButton : Qt.LeftButton;
            const touch = data.by === "finger" ? touchEvent(list) : null;
            if (touch)
                touch.press(1, list, 200, 100).commit();
            else
                mousePress(list, 200, 100, button);
            if ("heldRow" in hold)
                verify(!sample(), "it waits while pressed");
            if (data.how === "leaves" && touch)
                touch.move(1, list, 200, 350).commit();
            else if (data.how === "leaves")
                mouseMove(list, 200, 350);
            if (data.how === "goes") {
                rows.clear();
                wait(20);
                for (let i = 0; i < 60; i++)
                    rows.append({ pid: 100 + i });
            }
            if (data.how === "closes") {
                hold.visible = false;
                wait(20);
                hold.visible = true;
            }
            if (data.how)
                tryVerify(() => sample(), 1000, "it moves before the release");
            if (touch)
                touch.release(1, list, 200, 100).commit();
            else
                mouseRelease(list, 200, 100, button);
            tryVerify(() => sample(), 1000, "it moves after the release");
        }
    }
}
