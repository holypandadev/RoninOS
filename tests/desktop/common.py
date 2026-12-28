"""What the desktop tests share: the VM, its root console, mouse, keyboard and screenshots.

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

REPO = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
OVMF = "/usr/share/OVMF"
_source = open(f"{REPO}/tests/vm/install-test.py").read()


def _take(space):
    """Shell, Qmp, USER and PASSWORD_KEYS of install-test.py, which runs a test when imported."""
    exec(_source[_source.index("class Shell:"):_source.index("def qemu(")], space)
    for name in ("USER", "PASSWORD_KEYS"):
        exec(re.search(rf"^{name} = .*$", _source, re.M).group(0), space)


class Stop(Exception):
    """The test cannot go on: what it measured until here is neither good nor bad."""


class Desktop:
    """An installed RoninOS running with two screens: 2560x1440, and 1920x1080 on its right."""

    def __init__(self, disk, firmware_vars, guest, out):
        self.out, self.failed = out, []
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
            ["qemu-system-x86_64", "-enable-kvm", "-cpu", "host", "-machine", "q35,smm=on", "-m", "6144", "-smp", "4",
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
        if not good:
            self.failed.append(what)
        return good

    def end(self):
        print(f"RESULT {len(self.failed)} failed: {self.failed}", flush=True)
        return 1 if self.failed else 0

    # --- commands
    def root(self, command, t=60):
        """The output of a command run as root. Asked again when the console lost it."""
        for _ in range(3):
            found = re.findall(r"VAL\[(.*?)\]END", self.shell.run(f"echo VA''L[$({command})]EN''D", t), re.S)
            if found:
                return found[-1].strip()
            time.sleep(1)
        raise Stop(f"no answer from the VM: {command[-200:]}")

    def user(self, command, t=60):
        """The same as the desktop's user, inside the session."""
        return self.root(
            "R=/run/user/1000; runuser -u tester -- env XDG_RUNTIME_DIR=$R DBUS_SESSION_BUS_ADDRESS=unix:path=$R/bus "
            "WAYLAND_DISPLAY=wayland-1 DISPLAY=:0 HOME=/home/tester HYPRLAND_INSTANCE_SIGNATURE=$(ls -t $R/hypr | head -n 1) "
            f"bash -lc {shlex.quote(command)} 2>&1", t)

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
        self.root("mkdir -p /mnt/guest; mountpoint -q /mnt/guest || mount -t 9p -o trans=virtio,ro guest /mnt/guest")
        # the screen does not go off, and no notice of updates comes up over the test
        self.user("for i in $(seq 60); do [ -s ~/.config/dms/settings.json ] && break; sleep 1; done; sleep 3; "
                  "sed -i -E 's/\"((ac|battery)[A-Za-z]*Timeout)\": [0-9]+/\"\\1\": 0/' ~/.config/dms/settings.json; "
                  "systemctl --user stop roninhub-check.timer roninhub-check.service; pkill -x roninhub; true", 90)
        self.shot("desktop")

    def install_packages(self):
        """Puts the packages under test on, checks they are the ones that run, and starts again."""
        print(self.root("cp /mnt/guest/debs/*.deb /var/tmp/; export DEBIAN_FRONTEND=noninteractive; apt-get update -qq; "
                        "apt-get install -y --no-install-recommends --allow-downgrades /var/tmp/*.deb > /var/tmp/apt.log 2>&1; echo apt=$?; "
                        # apt leaves a package with the same version as it is
                        "dpkg -i /var/tmp/*.deb > /var/tmp/dpkg.log 2>&1; echo dpkg=$?", 600), flush=True)
        self.check(self.root("dpkg --audit | head -n 5") == "", "the packages under test are all set up")
        wrong = self.root("cd /var/tmp; for d in *.deb; do p=$(dpkg-deb -f $d Package); v=$(dpkg-deb -f $d Version); "
                          "[ \"$(dpkg-query -W -f='${Version}' $p)\" = \"$v\" ] || echo $p; done; "
                          "[ \"$(dpkg-deb --fsys-tarfile hyprland_*.deb | tar -xO ./usr/bin/Hyprland | sha256sum)\" = "
                          "\"$(sha256sum < /usr/bin/Hyprland)\" ] || echo Hyprland-file", 90)
        if wrong:
            raise Stop(f"not the packages under test: {wrong}")
        print(self.root("cd /var/tmp; for d in *.deb; do p=$(dpkg-deb -f $d Package); "
                        "echo PACKAGE $p $(dpkg-query -W -f='${Version}' $p) $(sha256sum < $d | cut -d' ' -f1); done", 90), flush=True)
        self.shell.run("systemctl reboot", 5, again=False)
        time.sleep(5)
        self.connect()
        self.log_in()
        time.sleep(8)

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
    """main() of a test: <disk> <firmware variables> <folder for the guest> <folder for the results>."""
    desktop = Desktop(*sys.argv[1:5])
    try:
        desktop.log_in()
        desktop.install_packages()
        test(desktop)
        return desktop.end()
    except Stop as why:
        print(f"STOPPED  {why}", flush=True)
        return 3
    finally:
        desktop.stop()
