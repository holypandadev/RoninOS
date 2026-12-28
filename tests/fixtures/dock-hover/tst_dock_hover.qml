// The dock's own DockHoverBounce.qml: an icon goes up under the pointer and down when it leaves, button or not
import QtQuick
import QtTest

TestCase {
    name: "DockHover"

    DockHoverBounce { id: icon }

    function init() {
        icon.suppressed = false;
        icon.barHosted = false;
        icon.hovered = false;
        icon.offset = 0;
        wait(80);
    }

    function test_up_and_down() {
        icon.hovered = true;
        tryCompare(icon, "offset", -8);
        icon.hovered = false;
        tryCompare(icon, "offset", 0);
    }

    function test_down_when_it_leaves_with_the_button_down() {
        icon.hovered = true;
        tryCompare(icon, "offset", -8);
        icon.suppressed = true;
        icon.hovered = false;
        tryCompare(icon, "offset", 0, 1000);
        icon.suppressed = false;
        wait(100);
        compare(icon.offset, 0);
    }

    function test_does_not_go_up_with_the_button_down() {
        icon.suppressed = true;
        icon.hovered = true;
        wait(100);
        compare(icon.offset, 0);
    }

    function test_up_again_after_a_drag() {
        icon.hovered = true;
        tryCompare(icon, "offset", -8);
        icon.suppressed = true;
        icon.hovered = false;
        icon.suppressed = false;
        wait(100);
        icon.hovered = true;
        tryCompare(icon, "offset", -8);
        icon.hovered = false;
        tryCompare(icon, "offset", 0);
    }

    function test_still_in_the_bar() {
        icon.barHosted = true;
        icon.hovered = true;
        wait(100);
        compare(icon.offset, 0);
    }
}
