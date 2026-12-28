import QtQuick
import QtTest
import "Widgets"

// The panel's own DFocusGrab, with a grab that activates the way Quickshell's does: inside the change of its list
TestCase {
    name: "FocusGrab"

    Component {
        id: grab
        DFocusGrab {}
    }

    function test_the_bar_is_let_in_data() {
        return [{ tag: "panel's window first" }, { tag: "panel's window later", later: true }, { tag: "bar known from the start", early: true }];
    }

    function test_the_bar_is_let_in(row) {
        const g = createTemporaryObject(grab, this);
        for (const bars of [["bar"], ["bar", "second bar"]]) { // opened twice: the second time it had also lost it
            if (!row.later)
                g.keyboardWindow = "panel";
            if (row.early)
                g.peerWindows = bars;
            g.wanted = true;
            wait(20);
            g.keyboardWindow = "panel";
            wait(20);
            g.peerWindows = bars;
            wait(20);
            compare(g.admitted, ["panel"].concat(bars));
            // the first list sent held only the panel's window, or Hyprland could give the keyboard to the bar
            compare(g.first, ["panel"]);
            g.wanted = false;
            tryCompare(g, "active", false);
            compare(g.windows.length, 1);
            g.keyboardWindow = null;
            g.peerWindows = [];
        }
    }
}
