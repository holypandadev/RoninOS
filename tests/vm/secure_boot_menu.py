#!/usr/bin/env python3
"""With Secure Boot on, RoninOS's boot menu (the USB stick's or the installed system's) is only the
notice that says to turn it off, and each of its entries and keys does what the screen says (audit
21 Dec):

  the notice            Enter shows the steps and "Press Esc to go back to the menu."; other keys
                        leave them there, and Esc brings the menu back
  Turn off the PC       the PC powers off
  Restart into your PC's settings
                        the firmware's settings open (OVMF's front page)

  tests/vm/secure_boot_menu.py (--cdrom <iso> | --disk <qcow2> [--vars <OVMF vars>]) --out DIR

--vars: Microsoft's keys and the boot entries an install made (install-test.py passes them); without
it, OVMF's own variables with Microsoft's keys, which start the CD. A disk is opened read-only
(snapshot=on). GRUB draws the notice on its text console, which the firmware copies to the serial
port: the checks read it there, and DIR/sb-*.png are the screens. Exit 0 and
"RONINOS-SECURE-BOOT-MENU: PASS" only when every check passed. install-test.py calls run().
Needs qemu-system-x86_64 and ovmf; python3-pil for the PNGs.
"""
import json, os, re, shutil, socket, subprocess, sys, time

OVMF = "/usr/share/OVMF"
NOTICE = "Secure Boot is on. Turn it off to start RoninOS."
SETTINGS = "Restart into your PC's settings (BIOS or UEFI)"
OFF = "Turn off the PC"
STEPS = "RoninOS needs Secure Boot turned off, and kept off."
ESC_LINE = "Press Esc to go back to the menu."
# RoninOS's own entries, and a kernel starting. Not another Linux's: os-prober gives it an "Advanced
# options for <its name>" entry too, which stays (ISO round of PR 86)
RONINOS_ENTRY = re.compile(r"Start RoninOS|RoninOS GNU/Linux|safe graphics|Earlier versions of RoninOS")
ANSI = re.compile(r"\x1b(\[[0-9;=?]*[A-Za-z]|[()][A-Za-z0-9]|[=>78])")


class _Qmp:
    def __init__(self, path):
        self.s = socket.socket(socket.AF_UNIX)
        for _ in range(200):
            try: self.s.connect(path); break
            except OSError: time.sleep(0.25)
        self.f = self.s.makefile("rw"); self.f.readline(); self.cmd("qmp_capabilities")

    def cmd(self, name, **args):
        self.f.write(json.dumps({"execute": name, "arguments": args}) + "\n"); self.f.flush()
        while True:
            r = json.loads(self.f.readline())
            if "return" in r or "error" in r: return r

    def key(self, k):
        self.cmd("send-key", keys=[{"type": "qcode", "data": k}]); time.sleep(0.3)

    def shot(self, path):
        self.cmd("screendump", filename=path + ".ppm"); time.sleep(1)
        try:
            from PIL import Image
            Image.open(path + ".ppm").save(path + ".png"); os.unlink(path + ".ppm")
        except ImportError:
            pass


class _Vm:
    """One start of the VM with Secure Boot on: Microsoft's keys, the SMM firmware build."""
    def __init__(self, out, name, vars_src, drive):
        self.out, self.serial = out, f"{out}/serial-{name}.log"
        sock = f"{out}/qmp-{name}.sock"
        if os.path.exists(sock): os.unlink(sock)
        vars_file = f"{out}/vars-{name}.fd"; shutil.copy(vars_src, vars_file)
        kvm = ["-enable-kvm", "-cpu", "host"] if os.access("/dev/kvm", os.W_OK) else []
        self.q = subprocess.Popen(["qemu-system-x86_64", "-name", "roninos-secure-boot-menu", *kvm, "-machine", "q35,smm=on",
            "-global", "driver=cfi.pflash01,property=secure,value=on",
            "-drive", f"if=pflash,format=raw,unit=0,readonly=on,file={OVMF}/OVMF_CODE_4M.ms.fd",
            "-drive", f"if=pflash,format=raw,unit=1,file={vars_file}",
            "-m", "2048", "-smp", "2", *drive, "-display", "none", "-device", "virtio-vga",
            "-nic", "none", "-serial", f"file:{self.serial}", "-qmp", f"unix:{sock},server,nowait"],
            stdin=subprocess.DEVNULL, stdout=open(f"{out}/qemu-{name}.out", "w"), stderr=subprocess.STDOUT)
        self.qmp = _Qmp(sock)

    def text(self):
        try: raw = open(self.serial, "rb").read().decode("utf-8", "replace")
        except FileNotFoundError: return ""
        return ANSI.sub("", raw)

    def wait_for(self, s, count=1, t=120):
        """True once the serial console has shown s at least count times."""
        end = time.time() + t
        while time.time() < end:
            if self.text().count(s) >= count: return True
            if self.q.poll() is not None: return False
            time.sleep(0.5)
        return False

    def stop(self):
        if self.q.poll() is None:
            self.q.kill()
        self.q.wait()


def run(out, vars_src, drive, log, check, others=()):
    """Both starts; each finding goes to check(ok, what). Returns nothing: check keeps the verdict.
    others: the names of the PC's other systems the menu must still offer (Windows, another Linux)."""
    os.makedirs(out, exist_ok=True)
    # -- first start: the notice, its steps, Esc, then Turn off the PC
    vm = _Vm(out, "sb-menu", vars_src, drive)
    try:
        menu = vm.wait_for(NOTICE)
        vm.qmp.shot(f"{out}/sb-1-menu")
        check(menu, "with Secure Boot on, the boot menu starts on the notice that says to turn it off")
        text = vm.text()
        log("the menu, as the firmware's serial copy shows it:\n" + text[text.find(NOTICE) - 200 if NOTICE in text else 0:][:1200])
        check(OFF in text, "the menu offers to turn off the PC")
        check(SETTINGS in text, "the menu offers to restart into the PC's settings (this firmware can open them)")
        # the PC's other systems stay reachable: only RoninOS's own entries go (audit 21 Dec, PR 81)
        for name in others:
            check(name in text[text.find(NOTICE):] if NOTICE in text else False,
                  f"with Secure Boot on, the menu still offers {name}")
        check(not RONINOS_ENTRY.search(text),
              "no entry that starts RoninOS is in the menu (shim would refuse its kernel)")
        menus = text.count(OFF)
        vm.qmp.key("ret")
        shown = vm.wait_for(ESC_LINE, t=20)
        time.sleep(1); vm.qmp.shot(f"{out}/sb-2-steps")
        check(shown and STEPS in vm.text() and "Choose 'Restart into your PC's settings' in the menu." in vm.text(),
              "Enter on the notice shows the steps and says Esc goes back to the menu")
        # keys other than Esc leave the steps on the screen (the first notice said "any key")
        menus = vm.text().count(OFF)
        for k in ("ret", "down", "spc", "a"):
            vm.qmp.key(k)
        time.sleep(4)
        check(vm.text().count(OFF) == menus, "other keys leave the steps on the screen, as it says")
        vm.qmp.key("esc")
        back = vm.wait_for(OFF, menus + 1, t=20)
        time.sleep(1); vm.qmp.shot(f"{out}/sb-3-menu-after-esc")
        check(back, "Esc brings the menu back")
        # Esc on the menu itself: the stick's menu has nowhere to go back to, and the installed
        # system's opens the notice again (GRUB's help says "ESC to return previous menu")
        pos = len(vm.text())
        vm.qmp.key("esc"); time.sleep(4); vm.qmp.shot(f"{out}/sb-3b-esc-on-menu")
        later = vm.text()[pos:]
        check(vm.q.poll() is None and not RONINOS_ENTRY.search(later) and "Loading Linux" not in later,
              "Esc on the menu leads to no entry that starts RoninOS")
        # the menu comes back on the notice: two entries down is Turn off the PC
        vm.qmp.key("down"); vm.qmp.key("down"); time.sleep(1); vm.qmp.shot(f"{out}/sb-4-turn-off-chosen")
        vm.qmp.key("ret")
        try: rc = vm.q.wait(60)
        except subprocess.TimeoutExpired: rc = None
        if rc is None: vm.qmp.shot(f"{out}/sb-4-still-on")
        check(rc == 0, "Turn off the PC powers it off")
    finally:
        vm.stop()
    # -- second start: Restart into your PC's settings
    vm = _Vm(out, "sb-settings", vars_src, drive)
    try:
        check(vm.wait_for(NOTICE), "the notice shows again at the next start")
        before = len(vm.text())
        vm.qmp.key("down"); vm.qmp.key("ret")
        # OVMF's settings, its front page, after the restart fwsetup asks the firmware for
        end, front = time.time() + 90, False
        while time.time() < end and not front:
            later = vm.text()[before:]
            front = "Device Manager" in later and "Boot Manager" in later
            time.sleep(1)
        time.sleep(2); vm.qmp.shot(f"{out}/sb-5-firmware-settings")
        if not front: log("after Restart into your PC's settings:\n" + vm.text()[before:][-1500:])
        check(front, "Restart into your PC's settings opens the firmware's settings")
    finally:
        vm.stop()


if __name__ == "__main__":
    args = sys.argv[1:]
    def opt(name):
        return args[args.index(name) + 1] if name in args else None
    out = os.path.abspath(opt("--out") or "out/vm-secure-boot")
    if opt("--cdrom"):
        drive = ["-cdrom", os.path.abspath(opt("--cdrom"))]
    elif opt("--disk"):
        drive = ["-drive", f"file={os.path.abspath(opt('--disk'))},if=virtio,format=qcow2,snapshot=on"]
    else:
        sys.exit(__doc__)
    os.makedirs(out, exist_ok=True)
    LOG = open(f"{out}/secure-boot-menu.log", "w")
    failures = []
    def log(s):
        print(s, flush=True); LOG.write(s + "\n"); LOG.flush()
    def check(ok, what):
        log(("PASS " if ok else "FAIL ") + what)
        if not ok: failures.append(what)
        return ok
    run(out, opt("--vars") or f"{OVMF}/OVMF_VARS_4M.ms.fd", drive, log, check)
    log("RONINOS-SECURE-BOOT-MENU: " + ("PASS" if not failures else "FAIL " + "; ".join(failures)))
    sys.exit(1 if failures else 0)
