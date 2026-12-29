"""RoninOS, KDE and GNOME side by side keep each its own look: icons, theme, font and buttons of apps. After one visit,
after a power cut inside KDE, going in at once, with a service of KDE that hangs, the three in turn, and in a new
account that starts in KDE."""
import re
import sys
import time

import common
from common import FONT, GTK_THEME, ICONS, SCHEME


def test(d):
    def choose(*pairs):
        for name, value in pairs:
            d.user(f"gsettings set {name} \"{value}\"", 20)
        time.sleep(3)

    def colours():
        found = re.findall(r"sum=(\w+)", d.root("echo sum=$(sha256sum < /home/tester/.config/kdeglobals)", 15))
        return found[0] if found else "none"

    d.install_more("kde-plasma-desktop gnome-core")
    d.login_screen("greetd")
    d.restart()
    d.log_in()
    time.sleep(10)
    if "saved" not in d.session("save"):
        raise common.Stop("the login screen's files were not saved")
    first = d.look("first")
    d.check(d.owner() == "nobody", "with no other desktop used, nothing is written down")

    kde = d.enter_kde("kde-1")
    d.check(kde[ICONS] == "'breeze'", f"KDE has its own icons ({kde[ICONS]})")
    d.same_look("back from KDE", first, d.enter_roninos("roninos-1"))
    time.sleep(30)
    d.same_look("30 s later", first, d.look("roninos-1-later"))

    # colours go on following the shell
    before = colours()
    d.shell_mode("light", 10)
    light = d.look("light")
    d.check(light[GTK_THEME] == common.GTK_THEMES["light"] and "dark" not in light.get(SCHEME, "dark"), "light: GTK apps follow the shell")
    after = colours()
    d.check("none" not in (before, after) and before != after, "light: the colours of KDE apps follow the shell")
    d.shell_mode("dark", 10)
    d.look("dark")

    # what the person chose, and a power cut inside KDE
    choose((ICONS, "Adwaita"), (FONT, "'DejaVu Sans 12'"))
    chosen = d.look("chosen")
    if chosen[ICONS] != "'Adwaita'":
        raise common.Stop(f"the icons chosen were not set ({chosen[ICONS]})")
    d.enter_kde("kde-2")
    if "shortcuts=0" not in d.session("no-shortcut"):
        raise common.Stop("the login screen's own files are not back")
    d.restart(cut=True)
    d.log_in()
    time.sleep(12)
    d.same_look("power cut inside KDE", chosen, d.look("after-the-cut"))
    d.check(d.owner() == "roninos", "after the cut the look is RoninOS's")

    # at once, with KDE's services still alive; then with one that never ends
    d.enter_kde("kde-3")
    d.same_look("0 s after leaving KDE", chosen, d.enter_roninos("at-once", at_once=True))
    time.sleep(30)
    d.same_look("0 s after leaving KDE, 30 s later", chosen, d.look("at-once-later"))
    d.enter_kde("kde-4")
    if d.root("pkill -STOP -u 1000 -x kded6; pgrep -u 1000 -x kded6 | wc -l", 15) == "0":
        raise common.Stop("KDE's service is not running: nothing to hang")
    d.same_look("a service of KDE hangs", chosen, d.enter_roninos("hung", at_once=True))
    time.sleep(30)
    d.same_look("a service of KDE hangs, 30 s later", chosen, d.look("hung-later"))

    # the three in turn
    gnome = d.enter_gnome("gnome-1")
    d.check(gnome[ICONS] == "'Adwaita'", f"GNOME starts the first time with what there was ({gnome[ICONS]})")
    choose((ICONS, "Hatter-kde"), (SCHEME, "default"), ("org.gnome.desktop.interface accent-color", "green"))
    gnome = d.look("gnome-1-chosen")
    if gnome[ICONS] != "'Hatter-kde'":
        raise common.Stop(f"the icons chosen in GNOME were not set ({gnome[ICONS]})")
    kde = d.enter_kde("kde-5")
    d.check(kde[ICONS] == "'breeze'", f"KDE, from GNOME, has its own icons ({kde[ICONS]})")
    d.same_look("RoninOS after GNOME and KDE", chosen, d.enter_roninos("roninos-2"))
    d.same_look("GNOME keeps what was chosen in it", gnome, d.enter_gnome("gnome-2"))
    d.same_look("RoninOS once more", chosen, d.enter_roninos("roninos-3"))
    d.look_by_hand()

    if d.session("new-account").split()[-1:] != ["new"]:
        raise common.Stop("the account was not made new")
    d.enter_kde("new-account-kde")
    d.same_look("a new account that starts in KDE, against a new RoninOS", first, d.enter_roninos("new-account-roninos"))
    d.gdm_writes_nothing()


if __name__ == "__main__":
    sys.exit(common.run(test))
