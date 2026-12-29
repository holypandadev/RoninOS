"""With "Apply GTK colors" pressed in the shell's settings, GTK and KDE apps follow light and dark before and after a
visit to KDE. The screenshots of KCalc and of a GTK 3 window in each mode are to be looked at: nothing reads them."""
import sys
import time

import common


def test(d):
    def apps(name, mode):
        d.shell_mode(mode, 10)
        d.open("python3 /mnt/guest/gtk3-window.py")
        gtk = d.window_opens("square-icon")
        time.sleep(4)
        d.seen(f"{name}-{mode}-gtk3")
        d.root("pkill -u 1000 -f gtk3-window[.]py; true", 15)
        time.sleep(2)
        d.open("kcalc")
        kde = d.window_opens("kcalc")
        time.sleep(6)
        d.keys("1", "2", "3", "kp_add", "4", "5", "6", "kp_enter")
        time.sleep(2)
        d.seen(f"{name}-{mode}-kcalc")
        d.close_kcalc()
        if not (gtk and kde):
            d.missing(f"{name} {mode}: GTK 3 window {gtk}, KCalc {kde}")

    d.install_more("kde-plasma-desktop kcalc python3-gi gir1.2-gtk-3.0")
    d.login_screen("greetd")
    d.restart()
    d.log_in()
    time.sleep(10)
    if "saved" not in d.session("save"):
        raise common.Stop("the login screen's files were not saved")
    # what the button runs
    said = d.user("bash $(find /usr/share /etc/xdg -path '*scripts/gtk.sh' 2>/dev/null | head -n 1) /home/tester/.config apply false; echo button=$?")
    print("   the button:", said, flush=True)
    if not said.endswith("button=0"):
        raise common.Stop("the colours were not applied to GTK")

    before = d.follow_shell("before")
    d.follows("before KDE", before)
    apps("before", "light")
    apps("before", "dark")
    look = d.look("before-kde")
    d.enter_kde("kde")
    d.same_look("back from KDE", look, d.enter_roninos("roninos"))
    after = d.follow_shell("after")
    d.follows("after KDE", after)
    d.check(before == after, "light and dark are the same as before KDE")
    apps("after", "light")
    apps("after", "dark")


if __name__ == "__main__":
    sys.exit(common.run(test))
