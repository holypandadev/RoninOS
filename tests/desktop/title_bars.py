"""The title bar RoninOS draws follows the light or dark mode: its colour, its corners, its title and its buttons, on
an app already open, on a new one, after several changes in a row and after a restart. Its X closes the window."""
import sys
import time

import common


def test(d):
    d.install_more("kcalc", recommends=False, t=900)
    # the account's file has to be the package's: one somebody changed stays as it is, and would hide the package's
    same = d.root("cmp -s /usr/share/roninos/session/home/.config/hypr/roninos/titlebars.lua "
                  "/home/tester/.config/hypr/roninos/titlebars.lua && echo same || echo other", 15)
    if same != "same":
        raise common.Stop("the account does not have the title bars of the package under test")

    d.open_kcalc()
    d.shell_mode("dark")
    d.title_bar("1-dark", "dark")
    d.shell_mode("light")
    d.title_bar("2-light-already-open", "light")
    d.close_kcalc()
    d.open_kcalc()
    d.title_bar("3-light-new", "light")
    d.shell_mode("dark")
    d.title_bar("4-dark-already-open", "dark")
    for turn, last in enumerate(("light", "dark", "light"), 1):
        other = "dark" if last == "light" else "light"
        for mode in (other, last) * 3:
            d.shell_mode(mode, 0)
        time.sleep(12)
        d.title_bar(f"5-six-in-a-row-{turn}-{last}", last)

    d.restart()
    d.log_in()
    time.sleep(15)
    d.open_kcalc()
    d.title_bar("6-light-after-restart", "light")

    image, box = d.seen("7-before-the-x"), d.window("kcalc")
    row = box and d.title_bar_row(image, box)
    if row is None:
        d.missing("the X of the bar: no bar to click on")
    else:
        d.move(box[0] + box[2] - 24, row + 15)
        time.sleep(0.5)
        d.click()
        time.sleep(3)
        d.check(d.window("kcalc") is None, "the X of the bar closes the window")
    print("   Hyprland's configuration errors:", d.hyprctl("configerrors"), flush=True)


if __name__ == "__main__":
    sys.exit(common.run(test))
