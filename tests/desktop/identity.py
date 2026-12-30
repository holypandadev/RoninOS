"""With KDE and GNOME installed beside it, the system still says RoninOS: in their "About" pages and in GNOME's and
KDE's login screens. And RoninOS's own login screen stays until another is chosen."""
import re
import subprocess
import sys
import time

import common


def test(d):
    def written(name):
        """What can be read on both screens; None when it is next to nothing."""
        d.seen(name)
        said = " ".join(" ".join(subprocess.run(["tesseract", f"{d.out}/{name}-{screen}.png", "-", "--psm", "11"],
                                                capture_output=True, text=True, check=True).stdout for screen in (0, 1)).split())
        print(f"   text of {name}: {said[:500]}", flush=True)
        return said if len(re.findall(r"[^\W\d_]{4,}", said)) >= 2 else None

    def about(name, what, with_version):
        # the window takes its time on a slow machine: read again until there is something to read
        end = time.time() + 60
        while (said := written(name)) is None and time.time() < end:
            time.sleep(5)
        if said is None:
            d.missing(f"{what}: no text")
            print("   programs:", d.root("pgrep -u 1000 -af 'gnome-control-center|kinfocenter'; journalctl -b --no-pager -o cat _UID=1000"
                  " | grep -iE 'control-center|kinfocenter' | tail -n 15", 20)[-1500:], flush=True)
            return
        system = r"Ronin[O0][Ss]" + (r"\s*" + version.replace(".", "[.,]") if with_version else "")
        d.check(re.search(system, said) is not None, f"{what} says RoninOS{' and its version' if with_version else ''}")
        d.check("ebian" not in said and not re.search(r"R[o0]nin[Oo0][Ss5]\s*13\b", said), f"{what} says neither Debian nor 13")

    def start(command):
        print("  ", d.user(f"systemd-run --user --collect {command} 2>&1 | tail -n 1", 20), flush=True)

    version = d.root(". /etc/os-release; echo $VERSION_ID", 15)
    if not re.fullmatch(r"\d+(\.\d+)*", version):
        raise common.Stop(f"the version of RoninOS cannot be read: {version}")
    said = d.root("echo logos=$(readlink -f /usr/share/images/vendor-logos) base=$(dpkg-query -W -f='${db:Status-Status}' desktop-base 2>/dev/null)", 20)
    print("   before:", said, flush=True)
    d.check("logos=/usr/share/roninos/vendor-logos" in said, "the logo other desktops take as the system's is RoninOS's")

    for name in ("kde-plasma-desktop", "gnome-core"):
        said = d.user(f"timeout 90 systemd-run --user --wait --pipe --collect roninhub --cli install {name} deb", 100)
        print("   RoninHub:", said[-300:], flush=True)
        d.check("No app called" in said, f"RoninHub does not offer {name}")
        d.install_more(name)
    d.install_more("sddm kinfocenter", recommends=False, t=900)
    said = d.root("echo screen=$(cat /etc/X11/default-display-manager); grep -h 'could not be set' /var/tmp/*.log", 20)
    print("   after:", said, flush=True)
    d.check("screen=/usr/sbin/greetd" in said and "could not" not in said, "with both installed, the login screen is still RoninOS's")

    d.restart()
    d.log_in()
    time.sleep(10)
    if "saved" not in d.session("save"):
        raise common.Stop("the login screen's files were not saved")
    d.session("enter 3 startplasma-wayland")
    d.wait("pgrep -u 1000 -x plasmashell", 90, "Plasma")
    time.sleep(30)
    start("kinfocenter")
    d.wait("pgrep -u 1000 kinfocenter", 40, "KDE's About this System")
    time.sleep(12)
    about("kde-about", "KDE's About this System", True)
    d.root("pkill -u 1000 kinfocenter; true", 15)
    d.key("meta_l")
    time.sleep(4)
    d.shot("kde-menu")
    d.key("esc")
    time.sleep(1)
    d.root("loginctl lock-sessions", 15)
    time.sleep(6)
    d.shot("kde-lock")
    d.session("back")
    d.log_in()
    time.sleep(10)

    d.session(f"enter 3 '{common.GNOME}' GNOME")
    d.wait("pgrep -u 1000 -x gnome-shell", 90, "GNOME")
    time.sleep(25)
    d.key("esc")
    time.sleep(2)
    # tall enough for the whole page, and out of the overview GNOME starts in
    d.user("gsettings set org.gnome.Settings window-state '(1100, 1100, false)'", 20)
    start("gnome-control-center system about")
    d.wait("pgrep -u 1000 -f gnome-control-center", 40, "GNOME's About")
    time.sleep(12)
    overview = "gdbus call --session -d org.gnome.Shell -o /org/gnome/Shell -m org.freedesktop.DBus.Properties."
    print("   overview:", d.user(f"{overview}Set org.gnome.Shell OverviewActive '<false>'; sleep 2; {overview}Get org.gnome.Shell OverviewActive", 30), flush=True)
    about("gnome-about", "GNOME's About", False)
    d.root("pkill -u 1000 -f gnome-control-center; true", 15)
    time.sleep(2)
    d.key("meta_l")
    time.sleep(4)
    d.shot("gnome-menu")
    d.session("back")
    d.log_in()

    for name, process in (("gdm3", "pgrep -x gnome-shell"), ("sddm", "pgrep -f sddm-greeter")):
        d.login_screen(name)
        d.restart()
        d.wait(process, 150, f"the login screen {name}")
        time.sleep(25)
        d.mount_guest()
        said = written(name)
        if said is None:
            d.missing(f"{name}: no text on the login screen")
        else:
            d.check("ebian" not in said, f"{name}: the login screen does not say Debian")

    d.login_screen("greetd")
    d.restart()
    d.log_in()
    time.sleep(10)
    d.shot("roninos-again")
    d.check(d.root("pgrep -u 1000 -x Hyprland | wc -l", 15) == "1", "RoninOS starts as always afterwards")
    said = d.root("DEBIAN_FRONTEND=noninteractive apt-get purge -y sddm-theme-debian-breeze > /var/tmp/purge.log 2>&1; echo rc=$?; "
                  "echo left=$(ls -d /usr/share/sddm/themes/debian-breeze 2>/dev/null | wc -l)", 300)
    if "rc=0" not in said:
        raise common.Stop(f"KDE's login screen theme was not removed: {said}")
    d.check("left=0" in said, "KDE's login screen theme removed, nothing of it is left")


if __name__ == "__main__":
    sys.exit(common.run(test))
