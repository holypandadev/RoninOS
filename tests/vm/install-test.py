#!/usr/bin/env python3
"""Install RoninOS from a release ISO onto a VM disk, then start the installed system from that
disk through the UEFI firmware and check it: login screen, password login, desktop.

  tests/vm/install-test.py <iso> whole|alongside [--out DIR]

whole      a blank 64 GB disk; the installed system then boots with Secure Boot ON
           (Microsoft keys), through the firmware's default path (shim -> GRUB -> kernel).
alongside  a 100 GB disk prepared like a Windows PC (EFI partition with Windows' boot loader,
           an NTFS partition full of files); Windows shrinks to 30 GB, its files must be intact,
           and the boot menu must offer Windows.

Phase 1 runs the live system from the ISO's kernel (the installer's backend is driven from a root
shell on the second serial port, as the app would run it). Phase 2 boots the disk only.
Exit 0 and "RONINOS-INSTALL-TEST: PASS" only when every check passed. Needs qemu, ovmf, xorriso.

INSTALL_TEST_UI=1 (whole only) installs through the installer's own screens instead, typing with
the keyboard as a person would, from the language to "Erase and install", and checks that the USB
stick opened the installer first and that it restarts the PC when done.

Development only: INSTALL_TEST_XFER=<dir> shares a folder as /mnt/x in the live system and
INSTALL_TEST_LIVE_SETUP=<shell command> runs there first (to try a new backend on an older ISO).
"""
import os, re, shutil, socket, subprocess, sys, time

ISO = os.path.abspath(sys.argv[1]) if len(sys.argv) > 2 else sys.exit(__doc__)
MODE = sys.argv[2]
OUT = os.path.abspath(sys.argv[sys.argv.index("--out") + 1]) if "--out" in sys.argv else os.path.abspath("out/install-test-" + MODE)
assert MODE in ("whole", "alongside"), __doc__
os.makedirs(OUT, exist_ok=True)
UI = os.environ.get("INSTALL_TEST_UI") == "1"     # install through the installer's screens (whole disk only)
assert not (UI and MODE != "whole"), "INSTALL_TEST_UI=1 needs mode whole"
DISK = f"{OUT}/disk.qcow2"
USER, PASSWORD = "tester", "roninpass1"      # test values: lower case letters and digits (typed with QMP keys)
GiB = 1024 ** 3
failures = []
LOG = open(f"{OUT}/test.log", "w")


def log(s):
    line = time.strftime("%H:%M:%S ") + s
    print(line, flush=True); LOG.write(line + "\n"); LOG.flush()


def check(ok, what):
    log(("ok   " if ok else "FAIL ") + what)
    if not ok: failures.append(what)


class Shell:
    def __init__(self, path):
        self.s = socket.socket(socket.AF_UNIX)
        for _ in range(200):
            try: self.s.connect(path); break
            except OSError: time.sleep(0.5)
        self.s.settimeout(1); self.n = int(time.time())

    def run(self, cmd, t=300):
        self.n += 1; tag = f"QEND{self.n}"; buf = b""
        data = (cmd + f"; echo QE''{tag[2:]}\n").encode()    # typed split, so the echoed line never matches
        for i in range(0, len(data), 32):      # the emulated serial port drops bytes of long bursts
            self.s.sendall(data[i:i + 32]); time.sleep(0.03)
        end = time.time() + t
        while time.time() < end:
            try:
                d = self.s.recv(65536)
                if d: buf += d
            except socket.timeout: pass
            except OSError: break
            if tag.encode() in buf: break
        out = buf.decode(errors="replace").split(f"echo QE''{tag[2:]}", 1)[-1].replace(tag, "")
        out = re.sub(r"\x1b\[[0-9;?]*[a-zA-Z]", "", out)
        out = "\n".join(l for l in out.splitlines() if not re.match(r"^\S+@\S+:.*[#$]\s*$", l.strip())).strip()   # no prompts
        LOG.write(f"$ {cmd}\n{out}\n"); LOG.flush()
        return out

    def up(self, tries=150):
        for _ in range(tries):
            if "UP" in self.run("echo U''P", 4): return True
            time.sleep(2)
        return False


class Qmp:
    def __init__(self, path):
        self.s = socket.socket(socket.AF_UNIX)
        for _ in range(200):
            try: self.s.connect(path); break
            except OSError: time.sleep(0.5)
        self.f = self.s.makefile("rw"); self.f.readline(); self.cmd("qmp_capabilities")

    def cmd(self, name, **args):
        import json
        self.f.write(json.dumps({"execute": name, "arguments": args}) + "\n"); self.f.flush()
        while True:
            r = json.loads(self.f.readline())
            if "return" in r or "error" in r: return r

    def shot(self, name):
        self.cmd("screendump", filename=f"{OUT}/{name}.ppm"); time.sleep(1)
        try:
            from PIL import Image
            Image.open(f"{OUT}/{name}.ppm").save(f"{OUT}/{name}.png"); os.unlink(f"{OUT}/{name}.ppm")
        except ImportError:
            pass

    def type(self, text):
        for ch in text:
            self.cmd("send-key", keys=[{"type": "qcode", "data": ch}]); time.sleep(0.08)

    def key(self, k):
        self.cmd("send-key", keys=[{"type": "qcode", "data": k}])


def qemu(name, code, vars_file, extra):
    for f in ("shell.sock", "qmp.sock"):
        try: os.unlink(f"{OUT}/{f}")
        except FileNotFoundError: pass
    kvm = ["-enable-kvm", "-cpu", "host"] if os.access("/dev/kvm", os.W_OK) else []
    return subprocess.Popen(["qemu-system-x86_64", "-name", "roninos-install-test", *kvm, "-machine", "q35,smm=on",
        "-global", "driver=cfi.pflash01,property=secure,value=on",
        "-drive", f"if=pflash,format=raw,unit=0,readonly=on,file={code}",
        "-drive", f"if=pflash,format=raw,unit=1,file={vars_file}",
        "-m", "4096", "-smp", "4", "-drive", f"file={DISK},if=virtio,format=qcow2",
        "-display", "none", "-device", "virtio-vga", "-nic", "user,model=virtio-net-pci",
        "-device", "qemu-xhci", "-device", "usb-tablet",
        "-serial", f"file:{OUT}/serial-{name}.log", "-serial", f"unix:{OUT}/shell.sock,server,nowait",
        "-qmp", f"unix:{OUT}/qmp.sock,server,nowait", *XFER, *extra],
        stdin=subprocess.DEVNULL, stdout=open(f"{OUT}/qemu-{name}.out", "w"), stderr=subprocess.STDOUT)


def stop(q, sh=None):
    if sh:
        try: sh.run("sync; systemctl poweroff -ff", 5)
        except OSError: pass
    try: q.wait(90)
    except subprocess.TimeoutExpired: q.kill(); q.wait()


XFER = ["-virtfs", f"local,path={os.environ['INSTALL_TEST_XFER']},mount_tag=xfer,security_model=none"] if os.environ.get("INSTALL_TEST_XFER") else []
OVMF = "/usr/share/OVMF"
subprocess.run(["qemu-img", "create", "-q", "-f", "qcow2", DISK, "100G" if MODE == "alongside" else "64G"], check=True)
vars1 = f"{OUT}/vars-install.fd"; shutil.copy(f"{OVMF}/OVMF_VARS_4M.fd", vars1)

# ---- phase 1: live system, install ----------------------------------------------------------
listing = subprocess.run(["xorriso", "-indev", ISO, "-find", "/live", "-name", "vmlinuz-*"], capture_output=True, text=True).stdout
kernel = re.search(r"'(/live/vmlinuz-[^']+)'", listing).group(1)
initrd = kernel.replace("vmlinuz", "initrd.img")
subprocess.run(["xorriso", "-osirrox", "on", "-indev", ISO, "-extract", kernel, f"{OUT}/vmlinuz", "-extract", initrd, f"{OUT}/initrd"],
               capture_output=True, check=True)
log(f"phase 1: live system from {os.path.basename(ISO)}, mode {MODE}")
q = qemu("live", f"{OVMF}/OVMF_CODE_4M.fd", vars1, ["-cdrom", ISO, "-kernel", f"{OUT}/vmlinuz", "-initrd", f"{OUT}/initrd",
         "-append", "boot=live components username=ronin hostname=roninos console=ttyS0 systemd.debug_shell=ttyS1"])
sh = Shell(f"{OUT}/shell.sock")
check(sh.up(), "the live system starts")
if os.environ.get("INSTALL_TEST_LIVE_SETUP"):
    sh.run("mkdir -p /mnt/x; mount -t 9p -o trans=virtio xfer /mnt/x 2>/dev/null; true")
    log("live setup: " + sh.run(os.environ["INSTALL_TEST_LIVE_SETUP"], 1200)[-400:])

if MODE == "alongside":
    # A Windows-like disk: EFI partition with Windows' boot loader, Microsoft reserved, NTFS with files.
    out = sh.run("set -e; sgdisk --zap-all /dev/vda >/dev/null; "
                 "sgdisk -n1:0:+300M -t1:ef00 -c1:'EFI system partition' -n2:0:+16M -t2:0c01 -c2:'Microsoft reserved partition' "
                 "-n3:0:0 -t3:0700 -c3:'Basic data partition' /dev/vda >/dev/null; udevadm settle; "
                 "mkfs.fat -F 32 /dev/vda1 >/dev/null; mmd -i /dev/vda1 ::/EFI ::/EFI/Microsoft ::/EFI/Microsoft/Boot; "
                 "head -c 1500000 /dev/urandom > /tmp/bootmgfw.efi; mcopy -i /dev/vda1 /tmp/bootmgfw.efi ::/EFI/Microsoft/Boot/bootmgfw.efi; "
                 "mkntfs -Q -L Windows /dev/vda3 >/dev/null; mkdir -p /mnt/w; mount -t ntfs-3g /dev/vda3 /mnt/w; "
                 "mkdir -p /mnt/w/Data/Documents /mnt/w/Windows/System32; "
                 "for i in 1 2 3 4 5 6 7 8; do head -c 400M /dev/urandom > /mnt/w/Data/Documents/file$i.bin; done; "
                 "echo hello > /mnt/w/Windows/System32/ntoskrnl.exe; (cd /mnt/w && find . -type f -exec sha256sum {} + | sort -k2) > /tmp/win.sums; "
                 "umount /mnt/w; wc -l < /tmp/win.sums", 900)
    check(out.strip().endswith("9"), "a Windows-like disk is prepared (9 files)")

probe = sh.run("RONINOS_PROBE_NO_SUDO=1 /usr/lib/roninos-installer/roninos-install-probe", 120)
LOG.write(probe + "\n")
check('"path": "/dev/vda"' in probe, "the installer offers the VM's disk")
check("/dev/sr0" not in probe, "the installer does not offer the ISO itself")
if MODE == "alongside":
    check('"usable": true' in probe, "the installer finds Windows and can put RoninOS next to it")

if UI:
    # Through the installer's own screens, with the keyboard, as a person would.
    qmp = Qmp(f"{OUT}/qmp.sock")
    up = False
    for _ in range(90):
        if sh.run("pgrep -u ronin -f /usr/bin/roninos-installer >/dev/null && echo RU''N", 5).endswith("RUN"):
            up = True; break
        time.sleep(2)
    check(up, "the USB stick opens the installer first (before the desktop)")
    time.sleep(10); qmp.shot("ui-1-welcome")
    check("roninos-session" not in sh.run("pgrep -af roninos-session | grep -v pgrep; echo -"), "the desktop is not started yet")
    boot_id = sh.run("cat /proc/sys/kernel/random/boot_id")
    QCODE = {" ": "spc", "\n": "ret"}
    # The same keys as tui/tests/test_keys_only.py (KEYS); keep the two in step.
    steps = [("spanish spain", "ret"), ("", "ret"), ("madrid", "ret"),
             (USER, "tab"), (PASSWORD, "tab"), (PASSWORD, "ret"), ("", "ret"), ("", "ret"), ("", "tab"), ("", "ret")]
    names = ["language", "keyboard", "timezone", "username", "password", "account", "summary", "disk", "confirm-tab", "confirm"]
    for (text, key), name in zip(steps, names):
        for ch in text:
            qmp.key(QCODE.get(ch, ch)); time.sleep(0.12)
        time.sleep(1)
        if name in ("language", "account", "summary", "disk", "confirm-tab"):
            qmp.shot(f"ui-2-{name}")
        qmp.key(key)
        time.sleep(20 if name == "summary" else 3)     # the disk list waits for the probe
    t0 = time.time()
    seen_backend = done = False
    for i in range(400):                              # up to ~30 min
        running = sh.run("pgrep -f /usr/lib/roninos-installer/roninos-install >/dev/null && echo RU''N || echo IDLE", 10)
        if running.endswith("RUN"):
            seen_backend = True
            if i == 6: qmp.shot("ui-3-installing")
        elif seen_backend:
            took = time.time() - t0
            time.sleep(2); qmp.shot("ui-4-done")
            log(f"install took {took:.0f} s (through the screens)")
            log("timings:\n" + sh.run("grep -a '^--- ' /var/log/roninos-install.log"))
            LOG.write(sh.run("tail -n 60 /var/log/roninos-install.log") + "\n")
            check(PASSWORD not in sh.run("cat /var/log/roninos-install.log"), "the password is not in the install log")
            check(sh.run("grep -rl PASSWORD= /run/user /tmp 2>/dev/null; echo -").strip() == "-",
                  "the installer's answers (with the password) are deleted")
            done = True; break
        time.sleep(5)
    check(seen_backend, "the installer started the install after Erase and install")
    check(done, "the install finished")
    # The done screen waits for Restart now (it has the focus); the live system comes back (same kernel line).
    time.sleep(5)
    check(sh.run("cat /proc/sys/kernel/random/boot_id") == boot_id, "the done screen waits instead of restarting by itself")
    qmp.key("ret")
    rebooted = False
    for _ in range(60):
        time.sleep(5)
        try:
            if sh.up(3) and sh.run("cat /proc/sys/kernel/random/boot_id") not in ("", boot_id):
                rebooted = True; break
        except OSError:
            pass
    check(rebooted, "Restart now restarts the PC")
    if failures:
        log("RONINOS-INSTALL-TEST: FAIL " + "; ".join(failures)); stop(q, sh); sys.exit(1)
else:
    cfg = (f"DISK=/dev/vda\nMODE={MODE}\nUSERNAME={USER}\nPASSWORD={PASSWORD}\nHOSTNAME={USER}-pc\n"
           f"LOCALE=es_ES.UTF-8\nKEYBOARD_LAYOUT=es\nKEYBOARD_VARIANT=\nTIMEZONE=Europe/Madrid\n")
    if MODE == "alongside":
        cfg += f"WINDOWS_SIZE={30 * GiB}\n"
    import base64
    sh.run("umask 077; : > /tmp/answers")
    for line in cfg.splitlines():    # one short command per line: the serial console loses the end of long lines
        sh.run("echo " + base64.b64encode(line.encode()).decode() + " | base64 -d >> /tmp/answers; echo >> /tmp/answers")
    t0 = time.time()
    out = sh.run("/usr/lib/roninos-installer/roninos-install --config /tmp/answers; echo RC=$?", 1800)
    took = time.time() - t0
    log(f"install took {took:.0f} s")
    log("timings:\n" + sh.run("grep -a '^--- ' /var/log/roninos-install.log"))
    LOG.write(sh.run("tail -n 60 /var/log/roninos-install.log") + "\n")
    check("RC=0" in out and "\nDONE" in out, "the installer finished (DONE)")
    if failures:
        log("RONINOS-INSTALL-TEST: FAIL " + "; ".join(failures)); stop(q, sh); sys.exit(1)
    check(re.findall(r"PROGRESS (\d+)", out) == sorted(re.findall(r"PROGRESS (\d+)", out), key=int), "progress only goes up")
    check("No such file" in sh.run("ls /tmp/answers 2>&1"), "the answers file (with the password) is deleted")
    check(PASSWORD not in sh.run("cat /var/log/roninos-install.log"), "the password is not in the install log")

# What is on the disk now (mounted read-only from the live system).
sh.run("mkdir -p /mnt/t; mount -o ro,subvol=@ LABEL=RoninOS /mnt/t; mount -o ro,subvol=@home LABEL=RoninOS /mnt/t/home")
check("btrfs" in sh.run("findmnt -no FSTYPE /mnt/t"), "the system is on btrfs (subvolumes @ and @home)")
check(sh.run(f"ls -d /mnt/t/home/{USER}").endswith(f"/home/{USER}"), "the account's home exists")
check(sh.run("chroot /mnt/t dpkg -l live-boot live-config roninos-installer cage foot python3-textual-image "
             "2>/dev/null | grep -c '^ii' || true").strip() == "0",
      "no live-only packages, no installer and no installer-only programs (foot, cage) on the installed system")
check(sh.run("cat /mnt/t/etc/hostname") == f"{USER}-pc", "the computer name is set")
check(sh.run("readlink /mnt/t/etc/localtime").endswith("Europe/Madrid"), "the time zone is set")
check('XKBLAYOUT="es"' in sh.run("cat /mnt/t/etc/default/keyboard"), "the keyboard is set")
check("LANG=es_ES.UTF-8" in sh.run("cat /mnt/t/etc/default/locale"), "the language is set")
check("dms-greeter" in sh.run("cat /mnt/t/etc/greetd/config.toml") and "initial_session" not in sh.run("cat /mnt/t/etc/greetd/config.toml"),
      "a login screen with a password, no automatic login")
check(f'"lastSuccessfulUser": "{USER}"' in sh.run("cat /mnt/t/var/cache/dms-greeter/.local/state/memory.json") and
      "roninos-theme.json" in sh.run("grep customThemeFile /mnt/t/var/cache/dms-greeter/settings.json"),
      "the login screen has the RoninOS look and the account already chosen")
check(PASSWORD not in sh.run(f"grep -r {PASSWORD} /mnt/t/etc /mnt/t/var/log 2>/dev/null | head -n 3; echo end"),
      "the password is in no file on the installed system (only its hash in /etc/shadow)")
grubcfg = sh.run("cat /mnt/t/boot/grub/grub.cfg")
sh.run("umount /mnt/t/home /mnt/t")
efi = sh.run("mkdir -p /mnt/e; mount -o ro LABEL=EFI /mnt/e 2>/dev/null || mount -o ro /dev/vda1 /mnt/e; find /mnt/e -iname '*.efi' | sort; umount /mnt/e")
check("/EFI/RoninOS/shimx64.efi" in efi and "/EFI/RoninOS/grubx64.efi" in efi, "the boot loader is Debian's signed shim + GRUB")
if MODE == "whole":
    check("/EFI/BOOT/BOOTX64.EFI" in efi.upper().replace("/MNT/E", "") or "/EFI/BOOT/BOOTX64.EFI" in efi, "the firmware's default path starts it too")
else:
    check("/EFI/Microsoft/Boot/bootmgfw.efi" in efi, "Windows' boot loader is still there")
    check("Windows" in grubcfg, "the boot menu offers Windows")
    sizes = sh.run("blockdev --getsize64 /dev/vda3; ntfsresize --info --force --no-progress-bar /dev/vda3 | grep -i 'Current volume size'")
    check(str(30 * GiB) in sizes, "Windows' partition is now 30 GB")
    sh.run("mount -t ntfs-3g -o ro /dev/vda3 /mnt/w")
    check(sh.run("cd /mnt/w && sha256sum -c --quiet /tmp/win.sums && echo SUMS-OK", 600).endswith("SUMS-OK"), "every Windows file is intact")
    sh.run("umount /mnt/w")

# Phase 2 needs a console to check from: a test-only GRUB line adds the serial shell.
sh.run("mount -o subvol=@ LABEL=RoninOS /mnt/t && mount LABEL=EFI /mnt/t/boot/efi 2>/dev/null || mount /dev/vda1 /mnt/t/boot/efi; "
       "for m in dev proc sys; do mount --bind /$m /mnt/t/$m; done; "
       "echo 'GRUB_CMDLINE_LINUX=\"$GRUB_CMDLINE_LINUX console=ttyS0 systemd.debug_shell=ttyS1\"' > /mnt/t/etc/default/grub.d/zz-install-test.cfg; "
       "chroot /mnt/t update-grub >/dev/null 2>&1; for m in sys proc dev boot/efi; do umount /mnt/t/$m; done; umount /mnt/t")
stop(q, sh)

# ---- phase 2: the installed system, from its own disk ---------------------------------------
if MODE == "whole":
    code, vars2 = f"{OVMF}/OVMF_CODE_4M.ms.fd", f"{OUT}/vars-sb.fd"
    shutil.copy(f"{OVMF}/OVMF_VARS_4M.ms.fd", vars2)        # Secure Boot on, Microsoft keys, no boot entries
else:
    code, vars2 = f"{OVMF}/OVMF_CODE_4M.fd", vars1          # the boot entry the installer wrote
log("phase 2: boot from the disk" + (" with Secure Boot" if MODE == "whole" else ""))
q = qemu("installed", code, vars2, [])
qmp = Qmp(f"{OUT}/qmp.sock")
if MODE == "alongside":
    time.sleep(6); qmp.shot("10-boot-menu")
sh = Shell(f"{OUT}/shell.sock")
check(sh.up(), "the installed system starts from its disk")
if MODE == "whole":
    check(sh.run("od -An -t u1 /sys/firmware/efi/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c | awk '{print $NF}'") == "1",
          "Secure Boot is on")
check("boot=live" not in sh.run("cat /proc/cmdline"), "it is the installed system, not the live one")
time.sleep(25)
check("dms-greeter" in sh.run("ps -eo args | grep -v grep | grep -m1 dms-greeter || true"), "the login screen runs")
qmp.shot("11-login-screen")
qmp.type(PASSWORD); qmp.key("ret"); time.sleep(30)
qmp.shot("12-after-login")
check(sh.run(f"pgrep -c -u {USER} -f -i 'hyprland|quickshell' || true").strip() not in ("", "0"),
      "the password logs in to the RoninOS desktop")
mark = f"/home/{USER}/.local/state/roninos/first-login-done"
for _ in range(12):
    if sh.run(f"test -e {mark} && echo MA''RK") == "MARK": break
    time.sleep(5)
else:
    log(sh.run(f"systemctl --user -M {USER}@ status roninos-first-login.service graphical-session.target --no-pager 2>&1 | head -n 30"))
check(sh.run(f"test -e {mark} && echo MA''RK") == "MARK", "RoninHub's first-login welcome ran")
time.sleep(10); qmp.shot("13-desktop")
stop(q, sh)

result = "PASS" if not failures else "FAIL " + "; ".join(failures)
log("RONINOS-INSTALL-TEST: " + result)
sys.exit(0 if not failures else 1)
