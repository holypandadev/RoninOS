import QtQuick
import QtTest
import Quickshell.Wayland
import qs.Common

// All the panels of a screen share one window. What it asks of the keyboard while one takes over from another:
// 0 none, 2 on demand. A 0 on the way hands the keyboard to the app, and the panel does not get it back.
TestCase {
    id: test
    name: "PopoutHandOver"

    Component {
        id: windowOf
        Shared {}
    }
    Component {
        id: popoutOf
        Popout {}
    }

    property var win
    property var other
    property var a
    property var b
    property var c

    function init() {
        PopoutManager.currentPopoutsByScreen = {};
        PopoutManager.currentPopoutTriggers = {};
        win = createTemporaryObject(windowOf, test);
        other = createTemporaryObject(windowOf, test, { screenName: "two" });
        a = createTemporaryObject(popoutOf, test, { objectName: "a", window: win });
        b = createTemporaryObject(popoutOf, test, { objectName: "b", window: win });
        c = createTemporaryObject(popoutOf, test, { objectName: "c", window: win });
        PopoutManager.requestPopout(a, undefined, "a");
        tryCompare(win, "asked", 2);
        verify(a.grab.active);
        win.log = [];
    }

    function values() {
        return win.log.filter(x => typeof x === "number");
    }

    function test_another_panel_takes_over_data() {
        return [{ tag: "a click on the bar" }, { tag: "a shortcut", shortcut: true }, { tag: "slow to load", slow: 150 }];
    }
    function test_another_panel_takes_over(row) {
        b.slow = row.slow ?? 0;
        row.shortcut ? b.open() : PopoutManager.requestPopout(b, undefined, "b");
        verify(!a.shouldBeVisible);
        tryVerify(() => b._keyboardReady);
        wait(200);
        compare(values(), []);
        compare(win.asked, 2);
        verify(b.grab.active);
        verify(!a.grab.active);
        // the grab of the first one stays until the other's: with none, the keyboard goes to the app
        verify(win.log.indexOf("grab b") < win.log.indexOf("release a"));
        compare(win.hosts, [b]);
        b.close();
        compare(values(), [0]); // over: closing it lets go at once
    }

    // where the keyboard goes back to is the window that was in use when the panel opened, not when it took over
    function test_the_app_it_came_from_is_kept() {
        const app = Qt.createQmlObject('import Quickshell.Wayland; Toplevel {}', test);
        PopoutManager.requestPopout(b, undefined, "b");
        ToplevelManager.activeToplevel = app;
        tryVerify(() => b.grab.active);
        const kept = b.grab._restoreToplevel;
        compare(kept, app);
        ToplevelManager.activeToplevel = null;
        wait(100);
        compare(b.grab._restoreToplevel, app);
    }

    function test_a_third_one_before_the_second_is_there() {
        b.slow = 40;
        PopoutManager.requestPopout(b, undefined, "b");
        wait(10);
        PopoutManager.requestPopout(c, undefined, "c");
        tryVerify(() => c._keyboardReady);
        wait(200);
        compare(values(), []);
        verify(c.grab.active);
        compare(win.hosts, [c]);
    }

    function test_the_other_never_opens_data() {
        return [{ tag: "it never answers" }, { tag: "it is closed first", closed: true }];
    }
    function test_the_other_never_opens(row) {
        b.stuck = true;
        PopoutManager.requestPopout(b, undefined, "b");
        wait(20);
        compare(win.log, []);
        if (row.closed)
            b.close();
        tryCompare(win, "asked", 0);
        tryVerify(() => !a.grab.active);
        // the keyboard is let go before the grab, or Hyprland gives it back to the window that is closing
        compare(win.log.slice(0, 2), [0, "release a"]);
        tryVerify(() => win.hosts.length === 0);
    }

    function test_closing_for_real_data() {
        return [{ tag: "Esc or a click outside" }, { tag: "its own button", button: true }];
    }
    function test_closing_for_real(row) {
        row.button ? PopoutManager.requestPopout(a, undefined, "a") : a.close();
        compare(win.asked, 0);
        tryVerify(() => !a.grab.active);
        compare(win.log, [0, "release a"]);
    }

    function test_the_other_wants_no_keyboard_data() {
        return [{ tag: "a password is being asked", custom: 0 }, { tag: "something is being dragged", drag: true }];
    }
    function test_the_other_wants_no_keyboard(row) {
        if (row.drag)
            b.dragPassthrough = true;
        else
            b.customKeyboardFocus = row.custom;
        PopoutManager.requestPopout(b, undefined, "b");
        tryVerify(() => b._keyboardReady);
        tryCompare(win, "asked", 0, 100); // well before the limit
        tryVerify(() => !a.grab.active);
        compare(values(), [0]);
        verify(!b.grab.active);
    }

    function test_the_other_is_on_the_other_screen() {
        b.window = other;
        b.screen = { name: "two" };
        PopoutManager.requestPopout(b, undefined, "b");
        compare(win.asked, 0); // another window: this one lets go at once
        tryCompare(other, "asked", 2);
        compare(values(), [0]);
    }
}
