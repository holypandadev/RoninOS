import QtQuick
import QtTest
import Quickshell.Hyprland
import Quickshell.Wayland
import qs.Common
import qs.Services
import qs.Widgets

// Two screens, "one" and "two", with a panel of the bar open on "one"
TestCase {
    id: test
    name: "PopoutOutside"
    when: windowShown
    visible: true
    width: 600
    height: 200

    Component {
        id: surfaceOf
        DPopoutSurface {}
    }
    Component {
        id: panelOf
        Panel {}
    }
    Component {
        id: grabOf
        DFocusGrab {}
    }
    Component {
        id: stripOf
        Strip {}
    }
    Component {
        id: dockOf
        QtObject {
            property var screen: ({ name: "one" })
            property var hostWindow: "dock window"
            property rect clickBounds: Qt.rect(300, 540, 400, 60)
        }
    }

    property var surface
    property var a
    property var b
    property var dock: null

    function init() {
        CompositorService.focusedScreen = "one";
        CompositorService.isHyprland = true;
        PopoutManager.currentPopoutsByScreen = {};
        PopoutManager.currentPopoutTriggers = {};
        surface = createTemporaryObject(surfaceOf, test, { screen: { name: "one", width: 1000, height: 600 } });
        createTemporaryObject(surfaceOf, test, { screen: { name: "two", width: 1000, height: 600 } });
        a = createTemporaryObject(panelOf, test, { screen: { name: "one" } });
        b = createTemporaryObject(panelOf, test, { screen: { name: "two" } });
        PopoutManager.requestPopout(a, undefined, "a");
        tryVerify(() => Hyprland.grab !== null);
        wait(5);
        verify(a.shouldBeVisible);
    }

    function cleanup() {
        a.close();
        b.close();
        if (dock)
            KeyboardFocus.unregisterDock?.(dock);
        dock = null;
        wait(60);
        Hyprland.focusedWorkspace = null;
        Hyprland.toplevels = { values: [] };
        ToplevelManager.activeToplevel = null;
    }

    function putDock(props) {
        dock = createTemporaryObject(dockOf, test, props ?? {});
        KeyboardFocus.registerDock?.(dock);
        wait(0);
    }

    // ---- a click outside every window of the shell

    function test_a_window_of_the_other_screen_data() {
        return [{ tag: "the screen is known first" }, { tag: "the screen comes after", late: true }];
    }
    function test_a_window_of_the_other_screen(row) {
        if (!row.late)
            CompositorService.focusedScreen = "two";
        Hyprland.click("a window");
        CompositorService.focusedScreen = "two";
        tryVerify(() => !a.shouldBeVisible, 500);
    }

    function test_the_other_screen_with_a_menu_of_the_panel_open() {
        const menu = createTemporaryObject(grabOf, test, { keyboardWindow: "menu", wanted: true });
        wait(60);
        verify(menu.active);
        verify(a.shouldBeVisible);
        CompositorService.focusedScreen = "two";
        Hyprland.click("a window");
        tryVerify(() => !a.shouldBeVisible, 500);
    }

    function test_the_grab_ends_and_the_panel_stays_data() {
        return [
            { tag: "another grab of the shell takes its place, the pointer on the other screen", screen: "two", menu: true },
            { tag: "a window comes up on the panel's own screen", screen: "one" },
            { tag: "a password is being asked", screen: "two", busy: true },
            { tag: "the screen is not known", screen: "" }
        ];
    }
    function test_the_grab_ends_and_the_panel_stays(row) {
        a.busy = !!row.busy;
        CompositorService.focusedScreen = row.screen;
        const old = Hyprland.grab;
        if (row.menu)
            createTemporaryObject(grabOf, test, { keyboardWindow: "menu", wanted: true });
        else
            Hyprland.click("a window");
        tryVerify(() => !old.active);
        wait(150);
        verify(a.shouldBeVisible);
    }

    // ---- a click on a bar or a dock, whose windows the grab admits

    function strip(screenName) {
        return createTemporaryObject(stripOf, test, { screenName: screenName, panel: b });
    }

    function test_the_bar_of_the_other_screen_data() {
        return [{ tag: "a button", x: 20, done: [Qt.LeftButton] }, { tag: "nothing there", x: 80, done: [] }];
    }
    function test_the_bar_of_the_other_screen(row) {
        const bar = strip("two");
        mouseClick(bar, row.x, 20);
        tryVerify(() => !a.shouldBeVisible, 500);
        compare(bar.done, row.done);
    }

    function test_the_bar_of_its_own_screen_keeps_its_rules() {
        const bar = strip("one");
        mouseClick(bar, 20, 20);
        wait(60);
        verify(a.shouldBeVisible);
        compare(bar.done, [Qt.LeftButton]);
    }

    function test_a_button_that_opens_a_panel_data() {
        return [{ tag: "of the bar of the other screen", screen: "two" }, { tag: "of the dock", screen: "" }];
    }
    function test_a_button_that_opens_a_panel(row) {
        const buttons = strip(row.screen);
        mouseClick(buttons, 120, 20);
        wait(60);
        verify(!a.shouldBeVisible);
        verify(b.shouldBeVisible);
        mouseClick(buttons, 120, 20); // and its own button closes it
        tryVerify(() => !b.shouldBeVisible, 500);
    }

    function test_the_dock_data() {
        return [
            { tag: "an icon", x: 20, button: Qt.LeftButton, done: [Qt.LeftButton] },
            { tag: "the menu of an icon", x: 20, button: Qt.RightButton, done: [Qt.RightButton] },
            { tag: "another window", x: 20, button: Qt.MiddleButton, done: [Qt.MiddleButton] },
            { tag: "between two icons", x: 80, button: Qt.LeftButton, done: [] }
        ];
    }
    function test_the_dock(row) {
        const icons = strip("");
        mouseClick(icons, row.x, 20, row.button);
        tryVerify(() => !a.shouldBeVisible, 500);
        compare(icons.done, row.done);
    }

    function test_dragging_an_icon_of_the_dock() {
        const icons = strip("");
        mousePress(icons, 220, 20);
        for (let x = 230; x <= 300; x += 10)
            mouseMove(icons, x, 20);
        compare(icons.done, ["dragged"]);
        verify(a.shouldBeVisible); // not under the pointer's hand
        mouseRelease(icons, 300, 20);
        tryVerify(() => !a.shouldBeVisible, 500);
    }

    function test_a_password_is_not_lost_to_the_dock() {
        a.busy = true;
        const icons = strip("");
        mouseClick(icons, 20, 20);
        wait(60);
        verify(a.shouldBeVisible);
        compare(icons.done, [Qt.LeftButton]);
    }

    // ---- what the panel's window leaves to the dock

    function takes(x, y) {
        const window = CompositorService.isHyprland ? surface : surface.dismissWindows[0];
        return window.mask.has(x, y);
    }

    function test_the_dock_gets_its_clicks_data() {
        return [{ tag: "on Hyprland", hyprland: true }, { tag: "with a window for the clicks outside", hyprland: false }];
    }
    function test_the_dock_gets_its_clicks(row) {
        CompositorService.isHyprland = row.hyprland;
        tryVerify(() => row.hyprland || surface.dismissWindows.length === 1);
        putDock();
        tryVerify(() => takes(290, 570)); // beside it
        verify(!takes(310, 570));
        verify(!takes(690, 570));
        verify(takes(710, 570));
        verify(takes(500, 500));
        dock.clickBounds = Qt.rect(0, 0, 0, 0); // hidden
        verify(takes(500, 570));
        dock.clickBounds = Qt.rect(0, 100, 60, 400); // at the left
        verify(!takes(30, 300));
        verify(takes(30, 550));
    }

    function test_the_panel_over_the_dock_keeps_its_own() {
        a.body = Qt.rect(400, 300, 200, 300);
        putDock();
        verify(!takes(350, 570));
        verify(takes(500, 570));
    }

    function test_the_dock_of_the_other_screen_cuts_nothing() {
        putDock({ screen: { name: "two" } });
        verify(takes(500, 570));
    }

    function test_the_grab_admits_the_dock() {
        putDock();
        wait(20);
        verify(Array.from(Hyprland.grab.windows).indexOf("dock window") !== -1);
        // a click on the dock goes on closing the sheets that are not panels
        compare(Array.from(KeyboardFocus.grabPeerWindows).length, 0);
    }

    // ---- the window that had the keyboard before, and the only one of its desktop

    Component {
        id: windowOf
        Toplevel {}
    }

    function onlyWindow() {
        const window = createTemporaryObject(windowOf, test);
        Hyprland.focusedWorkspace = { id: 1 };
        Hyprland.toplevels = { values: [{ wayland: window, workspace: { id: 1 } }] };
        ToplevelManager.activeToplevel = window;
        return window;
    }
    // what Hyprland and RoninOS's windows.lua do: it goes to a hidden desktop, and no window is the active one
    function minimize(window) {
        Hyprland.toplevels = { values: [{ wayland: window, workspace: { id: -98, name: "special:minimized" } }] };
        ToplevelManager.activeToplevel = null;
    }
    // as the menus of the dock and of the bar do
    function closeMenu(menu) {
        menu.wanted = false;
        menu.releaseBeforeUnmap();
    }

    function test_minimized_from_a_menu_it_stays_minimized() {
        const window = onlyWindow();
        const menu = createTemporaryObject(grabOf, test, { keyboardWindow: "menu", wanted: true });
        wait(60);
        verify(menu.active);
        minimize(window);
        closeMenu(menu);
        wait(200);
        compare(window.asked, []);
    }

    function test_minimized_from_the_dock_with_a_panel_open_it_stays_minimized() {
        a.close();
        wait(60);
        const window = onlyWindow();
        PopoutManager.requestPopout(a, undefined, "a");
        wait(60);
        const icons = strip("");
        icons.doneChanged.connect(() => minimize(window)); // its icon: the active window is minimized
        mouseClick(icons, 20, 20);
        tryVerify(() => !a.shouldBeVisible, 500);
        wait(200);
        compare(window.asked, []);
    }

    function test_a_menu_that_closes_gives_the_keyboard_back() {
        const window = onlyWindow();
        const menu = createTemporaryObject(grabOf, test, { keyboardWindow: "menu", wanted: true });
        wait(60);
        ToplevelManager.activeToplevel = null;
        closeMenu(menu);
        tryCompare(window, "asked", ["to the front"]);
    }
}
