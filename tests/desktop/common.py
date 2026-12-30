"""What the desktop tests share: the VM, its root console, mouse, keyboard and screenshots, the packages under test,
KDE and GNOME installed beside RoninOS, and how a title bar looks.

A check says "ok" or "FAIL". What could not be read is never one of the two: it is "unread" and the test goes on, or
Stop and the test ends there. Either way the verdict is NOT MEASURED.

The console and QMP classes are the ones of tests/vm/install-test.py."""
import base64
import json
import os
import re
import shlex
import socket
import subprocess
import sys
import time
import traceback

from PIL import Image

REPO = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
OVMF = "/usr/share/OVMF"
_source = open(f"{REPO}/tests/vm/install-test.py").read()


def _take(space):
    """Shell, Qmp, USER and PASSWORD_KEYS of install-test.py, which runs a test when imported."""
    exec(_source[_source.index("class Shell:"):_source.index("def qemu(")], space)
    for name in ("USER", "PASSWORD_KEYS"):
        exec(re.search(rf"^{name} = .*$", _source, re.M).group(0), space)


VERDICTS = {0: "GOOD", 1: "FAILED", 3: "NOT MEASURED"}
# RoninOS's title bar in each mode, and the settings the tests read most
BAR = {"light": (227, 229, 231), "dark": (39, 44, 49)}
GTK_THEME, SCHEME = "org.gnome.desktop.interface gtk-theme", "org.gnome.desktop.interface color-scheme"
ICONS, FONT = "org.gnome.desktop.interface icon-theme", "org.gnome.desktop.interface font-name"
GTK_THEMES = {"light": "'adw-gtk3'", "dark": "'adw-gtk3-dark'"}
GNOME = ("env XDG_SESSION_TYPE=wayland XDG_CURRENT_DESKTOP=GNOME XDG_SESSION_DESKTOP=gnome DESKTOP_SESSION=gnome "
         "gnome-session")


def near(a, b, by=6):
    return all(abs(p - q) <= by for p, q in zip(a, b))


class Stop(Exception):
    """The test cannot go on: what it measured until here is neither good nor bad."""


class Desktop:
    """An installed RoninOS running with two screens: 2560x1440, and 1920x1080 on its right."""

    def __init__(self, disk, firmware_vars, guest, out):
        self.out, self.guest = out, guest
        self.checks, self.failed, self.unread = 0, [], []
        self.log = open(f"{out}/console.log", "w")
        self.lib = {"socket": socket, "time": time, "re": re, "os": os, "json": json, "LOG": self.log, "OUT": out}
        _take(self.lib)
        # a root shell on the second serial port, given to systemd as a credential: the disk stays as installed
        unit = ("[Unit]\nDefaultDependencies=no\n[Service]\nExecStart=/bin/sh\nStandardInput=tty-force\nStandardOutput=inherit\n"
                "TTYPath=/dev/ttyS1\nTTYReset=yes\nRestart=always\nIgnoreSIGPIPE=no\n"
                "Environment=TERM=dumb HOME=/root PATH=/usr/sbin:/usr/bin:/sbin:/bin\n")

        def credential(name, text):
            return ["-smbios", f"type=11,value=io.systemd.credential.binary:{name}={base64.b64encode(text.encode()).decode()}"]
        for name in ("shell.sock", "qmp.sock"):
            if os.path.exists(f"{out}/{name}"):
                os.unlink(f"{out}/{name}")
        self.vm = subprocess.Popen(
            ["qemu-system-x86_64", "-enable-kvm", "-cpu", "host", "-machine", "q35,smm=on", "-m", "8192", "-smp", "4",
             "-drive", f"if=pflash,format=raw,unit=0,readonly=on,file={OVMF}/OVMF_CODE_4M.fd",
             "-drive", f"if=pflash,format=raw,unit=1,file={firmware_vars}",
             "-drive", f"file={disk},if=none,id=d,format=qcow2,cache=unsafe,discard=unmap",
             "-device", "virtio-blk-pci,drive=d,serial=TARGET", "-display", "none",
             "-device", "virtio-vga,id=gpu0,xres=2560,yres=1440", "-device", "virtio-gpu-pci,id=gpu1,xres=1920,yres=1080",
             *credential("systemd.extra-unit.test-console.service", unit),
             *credential("systemd.unit-dropin.sysinit.target", "[Unit]\nWants=test-console.service\n"),
             "-serial", f"file:{out}/serial.log", "-serial", f"unix:{out}/shell.sock,server,nowait",
             "-qmp", f"unix:{out}/qmp.sock,server,nowait", "-nic", "user,model=virtio-net-pci",
             "-device", "qemu-xhci", "-device", "usb-tablet",
             "-virtfs", f"local,path={guest},mount_tag=guest,security_model=none,readonly=on"],
            stdin=subprocess.DEVNULL, stdout=open(f"{out}/qemu.log", "w"), stderr=subprocess.STDOUT)
        self.qmp = self.lib["Qmp"](f"{out}/qmp.sock")
        self.connect()

    def connect(self):
        time.sleep(25)      # the firmware and GRUB read this console too: a command sent now would reach them
        self.shell = self.lib["Shell"](f"{self.out}/shell.sock")
        if not self.shell.up():
            raise Stop("no root console")

    # --- results
    def check(self, good, what):
        print(("ok    " if good else "FAIL  ") + what, flush=True)
        self.checks += 1
        if not good:
            self.failed.append(what)
        return good

    def missing(self, what):
        """A reading that could not be made: the test goes on, and its verdict will be NOT MEASURED."""
        print(f"UNREAD  {what}", flush=True)
        self.unread.append(what)

    def end(self):
        if self.unread:
            print(f"NOT READ {len(self.unread)}: {self.unread}", flush=True)
        print(f"RESULT {len(self.failed)} failed: {self.failed}", flush=True)
        return 3 if self.unread or not self.checks else 1 if self.failed else 0

    # --- commands
    def root(self, command, t=60):
        """The output of a command run as root. Asked again when the console lost it."""
        for _ in range(3):
            found = re.findall(r"VAL\[(.*?)\]END", self.shell.run(f"echo VA''L[$({command})]EN''D", t), re.S)
            if found:
                return found[-1].strip()
            time.sleep(1)
        raise Stop(f"no answer from the VM: {command[-200:]}")

    def text(self, command, t=60):
        """The same with its lines and its accents as they are; root() joins the lines."""
        try:
            return base64.b64decode(self.root(f"{{ {command}; }} | base64 -w0", t), validate=True).decode(errors="replace")
        except ValueError:
            raise Stop(f"the console lost part of an answer: {command[-200:]}") from None

    def as_user(self, command):
        """The command, as the desktop's user inside the session."""
        return ("R=/run/user/1000; runuser -u tester -- env XDG_RUNTIME_DIR=$R DBUS_SESSION_BUS_ADDRESS=unix:path=$R/bus "
                "WAYLAND_DISPLAY=wayland-1 DISPLAY=:0 HOME=/home/tester HYPRLAND_INSTANCE_SIGNATURE=$(ls -t $R/hypr | head -n 1) "
                f"bash -lc {shlex.quote(command)} 2>&1")

    def user(self, command, t=60):
        return self.root(self.as_user(command), t)

    def wait(self, command, t, what):
        end = time.time() + t
        while time.time() < end:
            if self.root(f"{{ {command}; }} >/dev/null 2>&1 && echo yes || echo no", 20) == "yes":
                return
            time.sleep(1)
        self.shot("stopped")
        raise Stop(f"not in {t} s: {what}")

    # --- screen, mouse and keyboard
    def shot(self, name):
        """Both screens to files; the first one's is returned."""
        for screen in (0, 1):
            answer = self.qmp.cmd("screendump", filename=f"{self.out}/{name}-{screen}.png", format="png", device=f"gpu{screen}")
            if "error" in answer:
                raise Stop(f"no screenshot: {answer}")
        return f"{self.out}/{name}-0.png"

    def seen(self, name):
        """A screenshot with something on it, opened."""
        image = Image.open(self.shot(name)).convert("RGB")
        if max(high for _, high in image.getextrema()) < 30:
            raise Stop(f"the screen is black: {name}")
        return image

    def move(self, x, y):
        self.qmp.cmd("input-send-event", events=[
            {"type": "abs", "data": {"axis": axis, "value": int(v * 32767 / size)}} for axis, v, size in (("x", x, 2560 + 1920), ("y", y, 1440))])

    def click(self, button="left"):
        for down in (True, False):
            self.qmp.cmd("input-send-event", events=[{"type": "btn", "data": {"down": down, "button": button}}])
            time.sleep(0.08)

    def key(self, name):
        self.qmp.cmd("send-key", keys=[{"type": "qcode", "data": k} for k in name.split("+")])
        time.sleep(0.25)

    def keys(self, *names):
        for name in names:
            self.key(name)

    # --- the desktop
    def hyprctl(self, what):
        return self.user(f"timeout 5 hyprctl {what}", 20)

    def layers(self):
        return self.hyprctl("layers -j | jq -r '.[].levels[][]|.namespace' | sort -u").split()

    def log_in(self):
        self.wait("pgrep -f dms-greeter && pgrep -x Hyprland", 120, "the login screen")
        time.sleep(8)
        self.shot("login")
        for k in self.lib["PASSWORD_KEYS"]:
            self.key(k)
        self.key("ret")
        self.wait("pgrep -u 1000 -x Hyprland && test -S /run/user/1000/bus", 60, "the desktop")
        time.sleep(12)
        self.quiet()
        self.shot("desktop")

    def mount_guest(self):
        self.root("mkdir -p /mnt/guest; mountpoint -q /mnt/guest || mount -t 9p -o trans=virtio,ro guest /mnt/guest")

    def quiet(self):
        """The screen does not go off, and no notice of updates comes up over the test."""
        self.mount_guest()
        self.user("for i in $(seq 60); do [ -s ~/.config/dms/settings.json ] && break; sleep 1; done; sleep 3; "
                  "sed -i -E 's/\"((ac|battery)[A-Za-z]*Timeout)\": [0-9]+/\"\\1\": 0/' ~/.config/dms/settings.json; "
                  "systemctl --user stop roninhub-check.timer roninhub-check.service; pkill -x roninhub; true", 90)

    def restart(self, cut=False):
        """Starts the VM again, as the menu does or as a power cut. It is at the login screen, or on its way."""
        if cut:
            self.qmp.cmd("system_reset")
        else:
            self.shell.run("systemctl reboot", 5, again=False)
        time.sleep(5)
        self.connect()

    # --- packages
    def show_packages(self):
        """Every package under test as this system has it: version, sha256, and whether its files are that package's."""
        self.mount_guest()      # a test may end at a login screen, just after a restart
        lines = [line.split() for line in self.text("sh /mnt/guest/packages.sh", 120).splitlines() if line.startswith("PACKAGE ")]
        for line in lines:
            print(*line, flush=True)
        here = [name for name in os.listdir(f"{self.guest}/debs") if name.endswith(".deb")]
        wrong = [line[1] for line in lines if line[-1] != "installed"]
        if wrong or not here or len(lines) != len(here):
            raise Stop(f"not the packages under test: {wrong}, {len(lines)} read of {len(here)}")

    def install_packages(self):
        """Puts the packages under test on, checks they are the ones that run, and starts again."""
        print("SYSTEM", self.root(". /etc/os-release; echo $PRETTY_NAME; uname -r"), flush=True)
        print("APT", self.root("apt-config dump APT::Install-Recommends"), flush=True)
        said = self.root("cp /mnt/guest/debs/*.deb /var/tmp/; export DEBIAN_FRONTEND=noninteractive; apt-get update -qq; "
                         "apt-get install -y --no-install-recommends --allow-downgrades /var/tmp/*.deb > /var/tmp/apt.log 2>&1; echo apt=$?; "
                         # apt leaves a package with the same version as it is
                         "dpkg -i /var/tmp/*.deb > /var/tmp/dpkg.log 2>&1; echo dpkg=$?", 600)
        print(said, flush=True)
        if said.split()[-2:] != ["apt=0", "dpkg=0"]:
            print(self.text("tail -n 15 /var/tmp/apt.log /var/tmp/dpkg.log"), flush=True)
            raise Stop("the packages under test were not installed")
        self.check(self.root("dpkg --audit | head -n 5") == "", "the packages under test are all set up")
        self.show_packages()
        # The shell's compiled code goes by the date of its files, which is the same in two builds of one version: what
        # an earlier build left would run instead of the one under test. Deleted with the shell stopped.
        said = self.root("bash /mnt/guest/session.sh forget-shell", 90)
        print("shell's compiled code:", said, flush=True)
        count = {k: int(v) for k, v in re.findall(r"(\w+)=(\d+)", said)}
        if count.get("alive") != 0 or count.get("after") != 0 or not count.get("files") or count.get("touched") != count["files"]:
            raise Stop("the shell could run code compiled before")
        self.restart()
        self.log_in()
        time.sleep(8)

    def install_more(self, names, recommends=True, t=2400):
        """Other packages, from the repositories, as a person would. The ones under test must stay as they were."""
        said = self.root("export DEBIAN_FRONTEND=noninteractive; apt-get update -qq; apt-get install -y "
                         f"--{'' if recommends else 'no-'}install-recommends {names} > /var/tmp/more.log 2>&1; echo apt=$?", t)
        if said.split()[-1:] != ["apt=0"]:
            print(self.text("tail -n 15 /var/tmp/more.log"), flush=True)
            raise Stop(f"apt did not install {names}: {said}")
        self.check(self.root("dpkg --audit | head -n 5") == "", f"all set up after installing {names}")
        self.show_packages()

    # --- apps and windows
    def open(self, command):
        self.user(f"hyprctl dispatch 'hl.dsp.exec_cmd({json.dumps(command)})'", 20)

    def json(self, what):
        said = self.text(self.as_user(f"timeout 5 hyprctl {what} -j"), 20)
        try:
            return json.loads(said[said.index("["):])
        except ValueError:
            raise Stop(f"Hyprland did not say its {what}: {said[-200:]}") from None

    def window(self, name):
        """[x, y, width, height] of the first window whose class has that name; None when there is none."""
        return next((w["at"] + w["size"] for w in self.json("clients") if name in w["class"].lower()), None)

    def window_opens(self, name, t=40):
        end = time.time() + t
        while not self.window(name):
            if time.time() > end:
                return False
            time.sleep(1)
        return True

    def open_kcalc(self):
        self.open("kcalc")
        if not self.window_opens("kcalc"):
            raise Stop("KCalc did not open")
        time.sleep(6)

    def close_kcalc(self):
        self.root("pkill -u 1000 -x kcalc; true", 15)
        time.sleep(3)

    def shell_mode(self, mode, wait=12):
        self.user(f"dms ipc call theme {mode}", 20)
        time.sleep(wait)

    def setting(self, name):
        """A setting that is text, with its quotes."""
        found = re.findall(r"'[^']*'", self.user(f"gsettings get {name}", 20))
        if not found:
            raise Stop(f"the setting {name} cannot be read")
        return found[-1]

    # --- a title bar RoninOS draws: KCalc's
    def title_bar(self, name, mode):
        """Checks the bar of the open KCalc in a new screenshot: its colour, its corners and what is written on it."""
        image, box = self.seen(name), self.window("kcalc")
        if not box:
            self.missing(f"{name}: KCalc has no window")
            return
        x, y, w, _ = box
        row = self.title_bar_row(image, box)
        if row is None:
            self.check(False, f"{name}: the window has neither title bar, light nor dark")
            return
        colour = image.getpixel((x + w // 4, row + 15))
        image.crop((x - 12, row - 12, x + w + 12, row + 90)).resize(((w + 24) * 2, 204)).save(f"{self.out}/{name}-bar.png")
        self.check(near(colour, BAR[mode]), f"{name}: the bar is {colour}, {BAR[mode]} in {mode} mode")
        # where the app's rounded border meets the bar, on both sides: only colours of the mode
        corners = [image.getpixel((a, b)) for b in range(row + 18, row + 44) for a in (*range(x + 2, x + 10), *range(x + w - 10, x + w - 2))]
        other = [p for p in corners if (sum(p) < 450 if mode == "light" else sum(p) > 330)]
        self.check(not other, f"{name}: {len(other)} of {len(corners)} pixels of the corners are of the other mode {sorted(set(other))[:4]}")
        written = [image.getpixel((a, b)) for b in range(row + 5, row + 25)
                   for a in (*range(x + w // 2 - 40, x + w // 2 + 40), *range(x + w - 110, x + w - 8))]
        far = max(written, key=lambda p: abs(sum(p) - sum(colour)))
        self.check(abs(sum(far) - sum(colour)) > 400, f"{name}: title and buttons can be read, {far} on {colour}")

    def title_bar_row(self, image, box):
        """The first row of the bar, light or dark; None when there is no bar."""
        x, y, w, _ = box
        return next((v for v in range(max(0, y - 35), y + 45) if any(near(image.getpixel((x + w // 4, v)), b) for b in BAR.values())), None)

    # --- KDE and GNOME beside RoninOS
    def session(self, command, t=90):
        said = self.root(f"bash /mnt/guest/session.sh {command} 2>&1", t)
        print("   session", command, "->", said, flush=True)
        return said

    def login_screen(self, name):
        said = self.session(f"login-screen {name}")
        if not said.startswith("rc=0 ") or name not in said:
            raise Stop(f"the login screen is not {name}: {said}")

    def look(self, name):
        """The settings and files that decide how apps look, with a screenshot."""
        self.seen(name)
        found = {}
        for line in self.text("bash /mnt/guest/look-settings.sh", 60).splitlines():
            m = re.match(r"SET (\S+ \S+) (.*)$", line) or re.match(r"(FILE \S+) (.*)$", line) or re.match(r"(LINE \S+ [^=]+)=(.*)$", line)
            if m:
                found[m[1]] = m[2].strip()
        if len(found) < 20 or GTK_THEME not in found or ICONS not in found:
            raise Stop(f"{name}: the settings cannot be read ({len(found)})")
        print(f"   {name}: {len(found)} settings", flush=True)
        return found

    def still_look(self, name, limit=120):
        """The same, once two readings 10 seconds apart are equal: KDE and GNOME go on writing after they start."""
        end, before = time.time() + limit, self.look(name)
        while time.time() < end:
            time.sleep(10)
            now = self.look(name)
            if now == before:
                return now
            before = now
        raise Stop(f"{name}: the settings go on changing")

    def same_look(self, what, before, after):
        changed = {k: (before.get(k), after.get(k)) for k in sorted({*before, *after}) if before.get(k) != after.get(k)}
        for k, (old, new) in changed.items():
            print(f"    {k}: {old} -> {new}", flush=True)
        return self.check(not changed, f"{what}: the look is the same ({len(changed)} changes)")

    def owner(self):
        """Whose look the account has now, as RoninOS wrote it down; 'nobody' when nothing is written."""
        said = re.findall(r"owner=(\S+)", self.root("bash /mnt/guest/session.sh owner", 20))
        if not said:
            raise Stop("the owner of the look cannot be read")
        return said[0]

    def enter_kde(self, name, delay=3):
        self.session(f"enter {delay} startplasma-wayland")
        self.wait("pgrep -u 1000 -x plasmashell", 90, "Plasma")
        time.sleep(30)
        found = self.still_look(name)
        self.check(self.owner() == "plasma", f"{name}: the look is KDE's")
        return found

    def enter_gnome(self, name):
        self.session(f"enter 3 '{GNOME}' GNOME")
        self.wait("pgrep -u 1000 -x gnome-shell", 90, "GNOME")
        time.sleep(25)
        found = self.still_look(name)
        self.check(self.owner() == "gnome", f"{name}: the look is GNOME's")
        return found

    def enter_roninos(self, name, at_once=False):
        """From the login screen, or 0 seconds after the other desktop ends."""
        if at_once:
            self.session("enter 0 roninos-session")
            self.wait("pgrep -u 1000 -x Hyprland && test -S /run/user/1000/bus", 60, "the desktop")
            self.quiet()
        else:
            self.session("back")
            self.log_in()
        time.sleep(12)
        found = self.look(name)
        self.check(self.owner() == "roninos", f"{name}: the look is RoninOS's")
        return found

    def follow_shell(self, name):
        """[mode, GTK theme, colour scheme, KDE's window colour] with the shell in light and in dark mode."""
        found = []
        for mode in ("light", "dark"):
            self.shell_mode(mode, 0)
            for _ in range(8):
                time.sleep(3)
                now = self.look(f"{name}-{mode}")
                if now[GTK_THEME] == GTK_THEMES[mode]:
                    break
            time.sleep(3)
            kde = re.findall(r"window=(\S+)", self.root("bash /mnt/guest/session.sh kde-colour", 20))
            if not kde:
                raise Stop("KDE's colours cannot be read")
            found.append((mode, now[GTK_THEME], now.get(SCHEME), kde[0]))
        print(f"   {name}: {found}", flush=True)
        return found

    def follows(self, name, found):
        self.check([f[1] for f in found] == list(GTK_THEMES.values()), f"{name}: GTK apps follow the shell, light and dark")
        self.check("none" not in (found[0][3], found[1][3]) and found[0][3] != found[1][3], f"{name}: KDE apps follow the shell, light and dark")

    def look_by_hand(self):
        """RoninOS's own program, to GNOME's look and back."""
        before = self.look("by-hand-before")
        said = self.root("bash /mnt/guest/session.sh look-by-hand", 40)
        print("   by hand:", said, flush=True)
        # a program that did not run changes nothing: the same look would then say nothing
        if self.check(said.count("rc=0") == 2, "by hand, to GNOME's look and back, it ends well"):
            self.same_look("by hand, there and back", before, self.look("by-hand-after"))

    def gdm_writes_nothing(self):
        self.login_screen("gdm3")
        self.restart()
        self.wait("pgrep -x gnome-shell", 120, "GNOME's login screen")
        time.sleep(20)
        self.seen("gdm")
        said = re.findall(r"files=(\d+)", self.root("echo files=$(find /var/lib/gdm3 /run/gdm3 -path '*roninos*' 2>/dev/null | wc -l)", 30))
        if not said:
            raise Stop("GDM's folders cannot be read")
        self.check(said[0] == "0", "GNOME's login screen does not keep a look")

    def stop(self):
        try:
            self.qmp.cmd("quit")
        except (OSError, ValueError):
            pass
        try:
            self.vm.wait(20)
        except subprocess.TimeoutExpired:
            self.vm.kill()


def run(test):
    """main() of a test: <disk> <firmware variables> <folder for the guest> <folder for the results>.
    The last line is the verdict, and so is what it returns: 0, 1 or 3."""
    desktop, code = None, 3
    try:
        iso = os.environ.get("ISO_SHA256")
        if not iso:
            raise Stop("ISO_SHA256 is not set: the ISO this disk was installed from has to be in the log")
        print("ISO sha256", iso, flush=True)
        desktop = Desktop(*sys.argv[1:5])
        desktop.log_in()
        desktop.install_packages()
        test(desktop)
        desktop.show_packages()
        code = desktop.end()
    except Stop as why:
        print(f"STOPPED  {why}", flush=True)
    except Exception as why:        # a fault of the test, or a VM that went away: it says nothing about the packages
        traceback.print_exc(file=sys.stdout)
        print(f"STOPPED  {type(why).__name__}: {why}", flush=True)
    finally:
        if desktop:
            if code == 3 and desktop.failed:
                print(f"failed before that: {desktop.failed}", flush=True)
            desktop.stop()
    print(f"VERDICT {VERDICTS[code]}", flush=True)
    return code
