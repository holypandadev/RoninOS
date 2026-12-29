"""Light and dark after a visit to KDE: GTK and KDE apps follow the shell exactly as before it. And a new account that
starts in KDE gets RoninOS's look in RoninOS."""
import sys
import time

import common


def test(d):
    d.install_more("kde-plasma-desktop gnome-core kcalc")
    d.login_screen("greetd")
    d.restart()
    d.log_in()
    time.sleep(10)
    if "saved" not in d.session("save"):
        raise common.Stop("the login screen's files were not saved")
    d.look("first")
    d.check(d.owner() == "nobody", "with no other desktop used, nothing is written down")

    before = d.follow_shell("before")
    d.follows("before KDE", before)
    look = d.look("first-after-colours")
    time.sleep(10)
    d.same_look("nothing moves by itself", look, d.look("first-again"))
    d.enter_kde("kde")
    d.same_look("back from KDE", look, d.enter_roninos("roninos"))
    after = d.follow_shell("after")
    d.follows("after KDE", after)
    d.check(before == after, "light and dark are the same as before KDE")
    d.open_kcalc()
    d.seen("kcalc")     # to be looked at: nothing reads it
    d.close_kcalc()
    d.look_by_hand()

    if d.session("new-account").split()[-1:] != ["new"]:
        raise common.Stop("the account was not made new")
    d.enter_kde("new-account-kde")
    d.same_look("a new account that starts in KDE, against a new RoninOS", look, d.enter_roninos("new-account-roninos"))
    d.gdm_writes_nothing()


if __name__ == "__main__":
    sys.exit(common.run(test))
