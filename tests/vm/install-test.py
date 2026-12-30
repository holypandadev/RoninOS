#!/usr/bin/env python3
"""Install RoninOS from a release ISO onto a VM disk, then start the installed system from that
disk through the UEFI firmware and check it: login screen, password login, desktop.

  tests/vm/install-test.py <iso> whole|alongside|free|free-new-esp [--out DIR]

whole      a blank 64 GB disk
alongside  a 100 GB disk prepared like a Windows PC (EFI partition with Windows' boot loader,
           an NTFS partition full of files); Windows shrinks to 30 GB, its files must be intact,
           and the boot menu must offer Windows.
free       a 100 GB disk with another Linux on part of it (its EFI partition, an ext4 partition
           full of files); RoninOS goes in the free space, shares that EFI partition, the other
           Linux's files must be intact, and the boot menu must offer it.
free-new-esp  the same with no EFI partition on the disk: RoninOS makes its own in the free space,
           and the firmware's default path on it starts RoninOS.

In every layout the installed system then starts with Secure Boot ON (Microsoft keys), from the
RoninOS boot entry the install left in the firmware (shim -> GRUB): its boot menu must be only the
notice that says to turn Secure Boot off, and each of its entries and keys must do what it says
(tests/vm/secure_boot_menu.py). The checks of the running system come after, with Secure Boot off:
RoninOS needs it off (owner, 21 Dec).

"whole" then goes back to before an update (phase 3), and hibernates and wakes up (phase 4). Each
Nvidia case adds one of them, so no job carries both: nvidia-offline runs phase 3, as an earlier
version starts from an initramfs with the Nvidia modules in it; nvidia-580 runs phase 4, as the 580
package turns on Nvidia's suspend and hibernate services, which run at hibernation even with no card.
nvidia-internet runs neither: it installs the same 620 driver as nvidia-offline.

Phase 1 runs the live system from the ISO's kernel (the installer's backend is driven from a root
shell on the second serial port, as the app would run it). Phase 2 boots the disk only.
Exit 0 and "RONINOS-INSTALL-TEST: PASS" only when every check passed. Needs qemu, ovmf, xorriso.

INSTALL_TEST_NVIDIA=1 installs as on a PC with a recent NVIDIA card (RONINOS_NVIDIA_FLAVOUR=nvidia,
Secure Boot off for that step): the driver comes from the USB stick, or from the RoninOS repository
when the stick's copy cannot be used, and its modules must be in the new system with an initramfs
made for them. INSTALL_TEST_NVIDIA=offline does the same with the VM cut off from the internet, and
the driver must have come from the USB stick (review 20 Dec: with internet either way passed).
INSTALL_TEST_NVIDIA=580 installs as on a PC with an older card (Maxwell to Volta): the 580 branch, its
version pin first, from the USB stick with no internet too (owner 21 Dec). INSTALL_TEST_NVIDIA=internet
hides the stick's ready-made systems, so the system is made step by step from the live one, the way
the install falls back to, and the 620 driver must come from the RoninOS repository.
In every case the kernel modules come built already: DKMS builds none.
INSTALL_TEST_NVIDIA_DEBS=<dir> (internet): the build's Nvidia packages in <dir>
replace the published ones the install took, so the test runs the change under test.

INSTALL_TEST_UI=1 (whole only) installs through the installer's own screens instead, typing with
the keyboard as a person would, from the language to "Erase and install", and checks that the USB
stick opened the installer first and that it restarts the PC when done.

Development only: INSTALL_TEST_XFER=<dir> shares a folder as /mnt/x in the live system and
INSTALL_TEST_LIVE_SETUP=<shell command> runs there first (to try a new backend on an older ISO).
"""
import json, os, re, shutil, socket, subprocess, sys, time

NVIDIA = os.environ.get("INSTALL_TEST_NVIDIA", "")
if NVIDIA not in ("", "1", "offline", "internet", "580"):
    sys.exit("INSTALL_TEST_NVIDIA is 1, offline, internet or 580")
NV_PKG = "roninos-nvidia-legacy" if NVIDIA == "580" else "roninos-nvidia"

ISO = os.path.abspath(sys.argv[1]) if len(sys.argv) > 2 else sys.exit(__doc__)
MODE = sys.argv[2]
OUT = os.path.abspath(sys.argv[sys.argv.index("--out") + 1]) if "--out" in sys.argv else os.path.abspath("out/install-test-" + MODE)
assert MODE in ("whole", "alongside", "free", "free-new-esp"), __doc__
FREE, NEW_ESP = MODE.startswith("free"), MODE == "free-new-esp"
OTHER = "/dev/vda1" if NEW_ESP else "/dev/vda2"      # the other Linux's partition
os.makedirs(OUT, exist_ok=True)
UI = os.environ.get("INSTALL_TEST_UI") == "1"     # install through the installer's screens (whole disk only)
assert not (UI and MODE != "whole"), "INSTALL_TEST_UI=1 needs mode whole"
DISK = f"{OUT}/disk.qcow2"
USER = "tester"
# The password is typed as keys, and two of them are where the Spanish keyboard differs from the US one
# (audit 18 Dec: "roninpass1" typed the same on both, so a login on the wrong keyboard still passed):
# on Spanish the keys give "ronin-passñ1", on US "ronin/pass;1".
PASSWORD_KEYS = ["r", "o", "n", "i", "n", "slash", "p", "a", "s", "s", "semicolon", "1"]
PASSWORD = "ronin-pass\u00f11"
PASSWORD_SH = "printf 'ronin-pass\\303\\2611'"   # the password in a shell command: ASCII only on the serial line
PASSWORD_PART = "ronin-pass"                     # what a leak would show, in ASCII
GiB = 1024 ** 3
failures = []
LOG = open(f"{OUT}/test.log", "w")


def log(s):
    line = time.strftime("%H:%M:%S ") + s
    print(line, flush=True); LOG.write(line + "\n"); LOG.flush()


def check(ok, what):
    log(("ok   " if ok else "FAIL ") + what)
    if not ok: failures.append(what)
    return ok


def kernels_ok(images, own, brought):
    """Whether these are the kernels an install may leave: this ISO's own, and at most one more: RoninOS's one before
    it, and only when the published driver brought it ("brought")."""
    if re.fullmatch(r"vmlinuz-[0-9.]+-roninos", f"vmlinuz-{own}") is None or f"vmlinuz-{own}" not in images:
        return False
    number = lambda k: [int(n) for n in k.removesuffix("-roninos").split(".")]
    more = [i.removeprefix("vmlinuz-") for i in images if i != f"vmlinuz-{own}"]
    return not more or (more == [brought] and re.fullmatch(r"[0-9]+(\.[0-9]+)*-roninos", brought) is not None and number(brought) < number(own))


def no_failed_services(what):
    """Checks that no systemd unit failed, naming each one that did in the check and the log."""
    names = sh.run("systemctl --failed --no-legend --plain | awk '{print $1}'").split()
    check(not names, what + (" (failed: " + " ".join(names) + ")" if names else ""))


def screen_logs(why):
    """Why a screen did not come: the start's journal and Hyprland's own logs. Without them a black
    login screen in PR 86's ISO round could not be explained afterwards."""
    t0 = time.time()
    qmp.shot(f"late-screen-{int(t0)}")     # first: reading the logs gives the screen time to come
    log(f"{why}; the start's journal:\n" + sh.run("journalctl -b --no-pager -o short-monotonic | tail -n 600 | cut -c1-300", 120))
    log("the screens' programs:\n" + sh.run("ps -eo pid,etimes,user,args | grep -iE 'greet|hypr|plymouth|quickshell' | grep -v grep", 30))
    log("Hyprland's logs:\n" + sh.run("find /run/user /tmp /var/cache/dms-greeter -name 'hyprland*.log' 2>/dev/null | xargs -r tail -n 250 | cut -c1-300", 60))
    log(f"the logs took {time.time() - t0:.0f} s")


def login_screen_up(t=180):
    """Waits for the login screen before its password is typed: typed blind 25 s after the start, the
    keys once went to the text console (CI 19 Dec, phase 4), and the desktop never came."""
    start = time.time()
    # the greeter's own Hyprland (user greeter, greetd's config) has started the shell that draws the
    # login box: dms-greeter alone is up before Hyprland holds the screen
    up = settles("p=$(pgrep -o -u greeter -x Hyprland); [ -n \"$p\" ] && pgrep -P \"$p\" >/dev/null && echo U''P || echo NO", "UP", t)
    log(f"login screen {'up' if up else 'NOT up'} after {time.time() - start:.0f} s")
    time.sleep(10)  # its window drawn and the password field taking keys
    # it is there at once in every good start; late, it came up black (PR 86's ISO round)
    if not up or time.time() - start > 25: screen_logs("the login screen came late or not at all")
    return up

# GRUB's last words before the kernel: the normal entries' and the earlier versions'. The kernel
# starts quiet (loglevel=3) and prints no "Linux version" on the serial console: waiting for that ran
# out every time, 2 minutes per start (audit 21 Dec).
GRUB_DONE = (b"Loading initial ramdisk", b"Starting RoninOS as it was")

def grub_done(serial, seen=0, t=120):
    """True once GRUB has handed over to the kernel, after byte seen of the serial log: only then is
    anything typed into the shell's serial port, which GRUB's menu would read as keys (2026-12-12)."""
    end = time.time() + t
    while time.time() < end:
        try:
            with open(serial, "rb") as f:
                f.seek(seen)
                if any(m in f.read() for m in GRUB_DONE): return True
        except FileNotFoundError: pass
        time.sleep(0.5)
    log(f"GRUB did not say it was done in {t} s ({os.path.basename(serial)}): going on")
    return False

def settles(cmd, want, t=90):
    """Asks again until the answer is want (or t seconds pass): for questions that change nothing.
    The serial console now and then loses part of an answer (daily checks 2026-12-14: "r" for
    "active", nothing for "1"), and a state a moment away is not a failure either."""
    end = time.time() + t
    while True:
        got = sh.run(cmd, 30).strip()
        if got == want or time.time() > end:
            return got == want
        time.sleep(3)


def on_screen(layer, t=60):
    """Whether Hyprland shows a panel's layer of that name in the person's desktop."""
    return settles(f"d=$(ls -t /run/user/1000/hypr | head -n 1); runuser -u {USER} -- env XDG_RUNTIME_DIR=/run/user/1000 "
                   f"HYPRLAND_INSTANCE_SIGNATURE=$d hyprctl layers | grep -q 'namespace: {layer},' && echo Y''ES || echo NO", "YES", t)


class Shell:
    def __init__(self, path):
        self.s = socket.socket(socket.AF_UNIX)
        for _ in range(200):
            try: self.s.connect(path); break
            except OSError: time.sleep(0.5)
        self.s.settimeout(1); self.n = int(time.time())

    # systemd resets the serial console now and then (after the install, for one): it throws away
    # output not yet sent, the end tag too, and turns echo back on. A command that only reads is
    # then set up again and run once more; one that changes things (the installer) never is.
    RESET = b"\x1b[!p"

    def run(self, cmd, t=300, again=True):
        self.n += 1; tag = f"QEND{self.n}"; buf = b""; reset_at = None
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
            if tag.encode() in buf:
                # The prompt follows the tag, sometimes in a later piece: take it now, so none of it is
                # left to show up in the next command's output (2026-12-14: "root@tester" + "-pc:/#").
                stop = time.time() + 2
                while not re.search(rb"[#$] ?$", buf.split(tag.encode(), 1)[1]) and time.time() < stop:
                    try:
                        d = self.s.recv(65536)
                        if d: buf += d
                    except socket.timeout: pass
                    except OSError: break
                break
            if again and reset_at is None and self.RESET in buf: reset_at = time.time()
            if reset_at is not None and time.time() > reset_at + 5:
                LOG.write(f"$ {cmd}\n(the console was reset; again)\n")
                self.up(); return self.run(cmd, t, again=False)
        out = buf.decode(errors="replace").split(f"echo QE''{tag[2:]}", 1)[-1].split(tag, 1)[0]   # nothing after the tag
        out = re.sub(r"\x1b\[[0-?]*[ -/]*[@-~]?|\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)?|\x1b", "", out)   # every CSI/OSC, even cut short
        out = "\n".join(l for l in out.splitlines() if not re.match(r"^\S+@\S+:.*[#$]\s*$", l.strip())).strip()   # no prompts
        LOG.write(f"$ {cmd}\n{out}\n"); LOG.flush()
        return out

    def up(self, tries=150):
        for _ in range(tries):
            said = self.run("echo U''P", 4)
            if "UP" in said:
                # No echo of the typed command, no wrapping at 80 columns: only the output comes back.
                self.run("stty -echo cols 4000", 4)
                return True
            # What is typed while the PC wakes up can arrive in part. With one quote lost, the shell took every
            # later command as more of the same text and the PC looked as if it had not started.
            if said.endswith(">"): self.s.sendall(b"\x03")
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

    def keys(self, ks):
        for k in ks:
            self.key(k); time.sleep(0.08)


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
        "-display", "none", "-device", "virtio-vga", "-nic", "user,model=virtio-net-pci" + (",restrict=on" if NVIDIA in ("offline", "580") else ""),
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


NVDEBS = os.environ.get("INSTALL_TEST_NVIDIA_DEBS", "")
NV_BUILT = []   # (package, version) of the build's Nvidia packages put in the installed system
PUBLISHED_ASKS_DEBIAN_HEADERS = False   # the published driver package the install took (see its check below)
if NVDEBS and os.environ.get("INSTALL_TEST_XFER"):
    sys.exit("INSTALL_TEST_NVIDIA_DEBS and INSTALL_TEST_XFER both share /mnt/x: set one")
_xfer = os.environ.get("INSTALL_TEST_XFER") or NVDEBS
XFER = ["-virtfs", f"local,path={_xfer},mount_tag=xfer,security_model=none"] if _xfer else []
OVMF = "/usr/share/OVMF"
subprocess.run(["qemu-img", "create", "-q", "-f", "qcow2", DISK, {"whole": "64G", "alongside": "160G"}.get(MODE, "100G")], check=True)
vars1 = f"{OUT}/vars-install.fd"; shutil.copy(f"{OVMF}/OVMF_VARS_4M.fd", vars1)

# ---- phase 1: live system, install ----------------------------------------------------------
listing = subprocess.run(["xorriso", "-indev", ISO, "-find", "/live", "-name", "vmlinuz-*"], capture_output=True, text=True).stdout
kernel = re.search(r"'(/live/vmlinuz-[^']+)'", listing).group(1)
initrd = kernel.replace("vmlinuz", "initrd.img")
subprocess.run(["xorriso", "-osirrox", "on", "-indev", ISO, "-extract", kernel, f"{OUT}/vmlinuz", "-extract", initrd, f"{OUT}/initrd"],
               capture_output=True, check=True)
log(f"phase 1: live system from {os.path.basename(ISO)}, mode {MODE}")
# The SMM build (secboot), with no keys enrolled yet: the plain build cannot write the secure flash
# this machine has, so the boot entry the install makes was gone at the next start (fifth audit)
q = qemu("live", f"{OVMF}/OVMF_CODE_4M.secboot.fd", vars1, ["-cdrom", ISO, "-kernel", f"{OUT}/vmlinuz", "-initrd", f"{OUT}/initrd",
         "-append", "boot=live components username=ronin hostname=roninos console=ttyS0 systemd.debug_shell=ttyS1"])
sh = Shell(f"{OUT}/shell.sock")
check(sh.up(), "the live system starts")
# The debug shell answers before /tmp is mounted. Mounted while a disk was being prepared below, it hid the file being
# copied to it: the command failed, the shell ended (set -e) and the test waited 15 minutes for it (CI, 21 Dec).
# Broadcom's service, looked at further down, runs before sysinit.target too.
sh.run("timeout 300 sh -c 'until systemctl is-active -q sysinit.target; do sleep 1; done'", 320)
LIVE_SETUP = os.environ.get("INSTALL_TEST_LIVE_SETUP")
if LIVE_SETUP:
    sh.run("mkdir -p /mnt/x; mount -t 9p -o trans=virtio xfer /mnt/x 2>/dev/null; true")
    log("live setup: " + sh.run(os.environ["INSTALL_TEST_LIVE_SETUP"], 1200)[-400:])

if MODE == "alongside":
    # A Windows-like disk: EFI partition with Windows' boot loader, Microsoft reserved, NTFS with files,
    # Windows' recovery partition after it, and more room left free at the end of the disk than
    # shrinking Windows makes: RoninOS must go in the room made right after Windows (audit 2026-12-15).
    out = sh.run("set -e; sgdisk --zap-all /dev/vda >/dev/null; "
                 "sgdisk -n1:0:+300M -t1:ef00 -c1:'EFI system partition' -n2:0:+16M -t2:0c01 -c2:'Microsoft reserved partition' "
                 "-n3:0:+90G -t3:0700 -c3:'Basic data partition' -n4:0:+1G -t4:2700 -c4:'Windows recovery' /dev/vda >/dev/null; "
                 "udevadm settle; "
                 "mkfs.fat -F 32 /dev/vda1 >/dev/null; mmd -i /dev/vda1 ::/EFI ::/EFI/Microsoft ::/EFI/Microsoft/Boot; "
                 "head -c 1500000 /dev/urandom > /tmp/bootmgfw.efi; mcopy -i /dev/vda1 /tmp/bootmgfw.efi ::/EFI/Microsoft/Boot/bootmgfw.efi; "
                 "head -c 32768 /dev/urandom > /tmp/BCD; mcopy -i /dev/vda1 /tmp/BCD ::/EFI/Microsoft/Boot/BCD; "
                 "mkntfs -Q -L Windows /dev/vda3 >/dev/null; mkdir -p /mnt/w; mount -t ntfs-3g /dev/vda3 /mnt/w; "
                 "mkdir -p /mnt/w/Data/Documents /mnt/w/Windows/System32; "
                 "for i in 1 2 3 4 5 6 7 8; do head -c 400M /dev/urandom > /mnt/w/Data/Documents/file$i.bin; done; "
                 "echo hello > /mnt/w/Windows/System32/ntoskrnl.exe; (cd /mnt/w && find . -type f -exec sha256sum {} + | sort -k2) > /tmp/win.sums; "
                 "umount /mnt/w; wc -l < /tmp/win.sums", 900)
    check(out.strip().endswith("9"), "a Windows-like disk is prepared (9 files)")

if FREE:
    # Another Linux on part of the disk: its EFI partition with its boot loader, an ext4 root with
    # what os-prober looks for (a loader library, os-release, a kernel and its initrd) and files.
    esp = ("sgdisk -n1:0:+30G -t1:8304 -c1:'Other Linux' /dev/vda >/dev/null; udevadm settle; " if NEW_ESP else
           "sgdisk -n1:0:+512M -t1:ef00 -c1:'EFI system partition' -n2:0:+30G -t2:8304 -c2:'Other Linux' /dev/vda >/dev/null; "
           "udevadm settle; mkfs.fat -F 32 /dev/vda1 >/dev/null; mmd -i /dev/vda1 ::/EFI ::/EFI/other; "
           "head -c 900000 /dev/urandom > /tmp/other.efi; mcopy -i /dev/vda1 /tmp/other.efi ::/EFI/other/grubx64.efi; ")
    out = sh.run("set -e; sgdisk --zap-all /dev/vda >/dev/null; " + esp +
                 f"mkfs.ext4 -q -L other {OTHER}; mkdir -p /mnt/o; mount {OTHER} /mnt/o; "
                 "mkdir -p /mnt/o/etc /mnt/o/lib64 /mnt/o/boot /mnt/o/srv/files; "
                 "printf 'NAME=\"Other Linux\"\\nID=otherlinux\\nPRETTY_NAME=\"Other Linux 1.0\"\\nVERSION_ID=1.0\\n' > /mnt/o/etc/os-release; "
                 "echo 'LABEL=other / ext4 defaults 0 1' > /mnt/o/etc/fstab; head -c 4096 /dev/urandom > /mnt/o/lib64/ld-linux-x86-64.so.2; "
                 "head -c 8M /dev/urandom > /mnt/o/boot/vmlinuz-6.1.0-other; head -c 8M /dev/urandom > /mnt/o/boot/initrd.img-6.1.0-other; "
                 "for i in 1 2 3 4; do head -c 200M /dev/urandom > /mnt/o/srv/files/file$i.bin; done; "
                 "(cd /mnt/o && find . -type f -exec sha256sum {} + | sort -k2) > /tmp/other.sums; "
                 "umount /mnt/o; wc -l < /tmp/other.sums", 900)
    check(out.strip().endswith("9"), "a disk with another Linux on part of it is prepared (9 files)")
    check(sh.run(f"mount -o ro {OTHER} /mnt/o && grep -c '^NAME=\"Other Linux\"$' /mnt/o/etc/os-release; umount /mnt/o") == "1",
          "the other Linux says what it is (os-release)")

probe = sh.run("RONINOS_PROBE_NO_SUDO=1 /usr/lib/roninos-installer/roninos-install-probe", 120)
LOG.write(probe + "\n")
check('"path": "/dev/vda"' in probe, "the installer offers the VM's disk")
check("/dev/sr0" not in probe, "the installer does not offer the ISO itself")
if MODE == "alongside":
    check('"usable": true' in probe, "the installer finds Windows and can put RoninOS next to it")
    # Fast Startup (audit 2026-12-15): Windows writes HIBR at the start of hiberfil.sys on the real NTFS
    sh.run("mount -t ntfs-3g /dev/vda3 /mnt/w && { printf HIBR; head -c 1048572 /dev/zero; } > /mnt/w/hiberfil.sys; umount /mnt/w")
    hib = sh.run("RONINOS_PROBE_NO_SUDO=1 /usr/lib/roninos-installer/roninos-install-probe")
    check('"hibernated": true' in hib and '"usable": false' in hib,
          "Windows stopped by Fast Startup is caught (hiberfil.sys), and not offered for shrinking")
    check("hibernat" in sh.run("mount -t ntfs-3g /dev/vda3 /mnt/w 2>&1; umount /mnt/w 2>/dev/null; true").lower(),
          "ntfs-3g agrees: it refuses to open that Windows for writing")
    sh.run("mount -t ntfs-3g -o remove_hiberfile /dev/vda3 /mnt/w && umount /mnt/w")
    probe = sh.run("RONINOS_PROBE_NO_SUDO=1 /usr/lib/roninos-installer/roninos-install-probe")
    check('"hibernated": false' in probe and '"usable": true' in probe, "once Windows is fully shut down, it can be shrunk again")
if FREE:
    check('"freeUsable": true' in probe and '"Linux"' in probe, "the installer sees the other Linux and offers the free space next to it")
check('"broadcomWl": false' in probe, "the installer sees no Broadcom WiFi card needing wl here")
# Broadcom's wl driver: off on a PC without one of its cards, built for this kernel, loaded for one.
if not LIVE_SETUP:   # an older ISO's live system set up for a backend test has no wl yet
    # /proc/modules, not lsmod: that one complains on the console about a module gone meanwhile (22 Dec)
    check(sh.run("systemctl is-active roninos-broadcom-wifi.service") == "active" and
          sh.run("awk '$1 == \"wl\"' /proc/modules | wc -l") == "0", "Broadcom's wl driver stays off on a PC without its card")
    wl = sh.run("f=/tmp/bcm; mkdir -p $f/sys/bus/pci/devices/0000:09:00.0 && echo 0x14e4 > $f/sys/bus/pci/devices/0000:09:00.0/vendor && "
                "echo 0x43a0 > $f/sys/bus/pci/devices/0000:09:00.0/device && RONINOS_SYSFS=$f/sys RONINOS_RUN=$f/run "
                "/usr/lib/roninos/broadcom-wifi; awk '$1 == \"wl\"' /proc/modules | wc -l; grep -c '^blacklist' $f/run/modprobe.d/roninos-broadcom-wifi.conf; "
                "modprobe -r wl", 120)
    LOG.write(wl + "\n")
    check(wl.split()[:2] == ["1", "7"], "Broadcom's wl driver is built for the RoninOS kernel and loads for a card that needs it")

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
    check(sh.run("pgrep -f 'roninos-[s]ession' >/dev/null && echo DESK''TOP || echo NO''NE").endswith("NONE"), "the desktop is not started yet")
    boot_id = sh.run("cat /proc/sys/kernel/random/boot_id")
    QCODE = {" ": "spc", "\n": "ret"}
    # The same keys as tui/tests/test_keys_only.py (KEYS); keep the two in step. The password is
    # typed as keys: the installer runs on the Spanish keyboard chosen, so they give PASSWORD.
    steps = [("spanish spain", "ret"), ("", "ret"), ("madrid", "ret"),
             (USER, "tab"), ("", "tab"), (PASSWORD_KEYS, "tab"), (PASSWORD_KEYS, "ret"), ("", "ret"), ("", "ret"), ("", "ret")]
    names = ["language", "keyboard", "timezone", "username", "hostname", "password", "account", "summary", "disk", "confirm"]
    for (text, key), name in zip(steps, names):
        for ch in text:      # a string: its characters; a list: those keys
            qmp.key(ch if isinstance(text, list) else QCODE.get(ch, ch)); time.sleep(0.12)
        time.sleep(1)
        if name in ("language", "account", "summary", "disk", "confirm"):
            qmp.shot(f"ui-2-{name}")
        qmp.key(key)
        time.sleep(20 if name == "summary" else 3)     # the disk list waits for the probe
    t0 = time.time()
    seen_backend = done = False
    for i in range(400):                              # up to ~30 min
        running = sh.run("pgrep -f 'roninos-instal[l] --config' >/dev/null && echo RU''N || echo IDLE", 10)
        if running.endswith("RUN"):
            seen_backend = True
            if i == 6: qmp.shot("ui-3-installing")
        elif seen_backend:
            took = time.time() - t0
            sh.up()   # the install resets the serial console (echo back on, 80 columns)
            time.sleep(2); qmp.shot("ui-4-done")
            log(f"install took {took:.0f} s (through the screens)")
            log("timings:\n" + sh.run("grep -a '^--- ' /var/log/roninos-install.log"))
            LOG.write(sh.run("tail -n 60 /var/log/roninos-install.log") + "\n")
            check(PASSWORD_PART not in sh.run("cat /var/log/roninos-install.log"), "the password is not in the install log")
            check(sh.run("grep -rl PASSWORD= /run/user /tmp 2>/dev/null; echo -").strip() == "-",
                  "the installer's answers (with the password) are deleted")
            # finished means the installer said so; a stopped installer may have failed
            done = sh.run("grep -c '^=== done' /var/log/roninos-install.log").strip() == "1"
            if not done:
                log("the installer stopped without finishing:\n" + sh.run("grep -a 'FAILED' /var/log/roninos-install.log | tail -n 3"))
            break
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
    cfg = (f"DISK=/dev/vda\nMODE={'free' if FREE else MODE}\nUSERNAME={USER}\nPASSWORD={PASSWORD}\nHOSTNAME={USER}-pc\n"
           f"LOCALE=es_ES.UTF-8\nKEYBOARD_LAYOUT=es\nKEYBOARD_VARIANT=\nTIMEZONE=Europe/Madrid\n")
    if MODE == "alongside":
        cfg += f"WINDOWS_SIZE={30 * GiB}\n"
    import base64

    def write_answers():
        sh.run("umask 077; : > /tmp/answers")
        for line in cfg.splitlines():    # one short command per line: the serial console loses the end of long lines
            sh.run("echo " + base64.b64encode(line.encode()).decode() + " | base64 -d >> /tmp/answers; echo >> /tmp/answers")

    if MODE != "whole":
        # A try that fails after shrinking Windows and making RoninOS's partition (the image can't get
        # an id of its own, nor can a file system be made for the copy file by file): the partition goes
        # again, so the next try is offered "next to Windows"
        # and uses the room as it is (audit 2026-12-13). The same for the free space.
        write_answers()
        for tool in ("btrfstune", "mkfs.btrfs"):
            sh.run(f"m=$(command -v {tool}); mv \"$m\" \"$m.real\"; printf '#!/bin/sh\\nexit 1\\n' > \"$m\"; chmod 755 \"$m\"")
        # Started the way the app starts it (no input, its own session), in the background, so a
        # try that never ends is caught with what was still running instead of stalling the shell.
        sh.run("rm -f /tmp/try.out; (setsid sh -c '/usr/lib/roninos-installer/roninos-install --config /tmp/answers"
               " </dev/null >/tmp/try.out 2>&1; echo RC=$? >>/tmp/try.out' </dev/null >/dev/null 2>&1 &)", again=False)
        end = time.time() + 600
        while time.time() < end and "RC=" not in sh.run("cat /tmp/try.out", 10):
            time.sleep(5)
        sh.up()
        out = sh.run("cat /tmp/try.out", 10)
        if "RC=" not in out:
            log("the failed try is still running after 10 minutes:\n"
                + sh.run("ps -eo pid,ppid,stat,wchan:24,args --forest | grep -v ' \\[' | tail -n 40", 30)
                + "\n" + sh.run("tail -n 30 /var/log/roninos-install.log", 10))
        for tool in ("btrfstune", "mkfs.btrfs"): sh.run(f"m=$(command -v {tool}); mv \"$m.real\" \"$m\"")
        check("RC=1" in out and "FAILED" in out, "a try that fails after making RoninOS's partition says it failed")
        check(sh.run("lsblk -lno TYPE /dev/vda | grep -c part").strip() == {"alongside": "4", "free": "2"}.get(MODE, "1"),
              "it takes RoninOS's partitions away again")
        again = sh.run("RONINOS_PROBE_NO_SUDO=1 /usr/lib/roninos-installer/roninos-install-probe", 120)
        if MODE == "alongside":
            check('"usable": true' in again, "the next try is offered next to Windows again")
        else:
            check('"freeUsable": true' in again, "the next try is offered the free space again")
        # A try that fails late, once RoninOS's boot loader is on the EFI partition (audit 2026-12-15:
        # it stayed there, first in the boot order, and the PC started a GRUB with nothing behind it).
        order = sh.run("efibootmgr | sed -n 's/^BootOrder: //p'").strip()
        write_answers()
        sh.run("rm -f /tmp/try.out; (setsid sh -c 'RONINOS_INSTALL_FAIL_AT=update-grub /usr/lib/roninos-installer/roninos-install"
               " --config /tmp/answers </dev/null >/tmp/try.out 2>&1; echo RC=$? >>/tmp/try.out' </dev/null >/dev/null 2>&1 &)", again=False)
        end = time.time() + 1200
        while time.time() < end and "RC=" not in sh.run("cat /tmp/try.out", 10):
            time.sleep(5)
        sh.up()
        # short answers only: the serial console drops lines of a long output
        # from the install's log: the console resets while the keyboard is set up, and /tmp/try.out
        # was found holding only RC=1 afterwards (2026-12-15)
        out = sh.run("grep -c '^RC=1' /tmp/try.out; "
                     "grep -a -A1 'failing here, as RONINOS_INSTALL_FAIL_AT asks' /var/log/roninos-install.log | grep -c '^FAILED: '; "
                     "grep -c 'failing here, as RONINOS_INSTALL_FAIL_AT asks' /var/log/roninos-install.log", 30)
        said = [l.strip() for l in out.strip().splitlines()][-3:] == ["1", "1", "1"]
        if not said:
            log("what that try said:\n" + sh.run("tail -n 4 /tmp/try.out", 10) + "\n"
                + sh.run("grep -a -A4 'failing here' /var/log/roninos-install.log | tail -n 6", 10))
        check(said, "a try that fails after the boot loader is installed says it failed")
        boot = sh.run("efibootmgr")
        check("RoninOS" not in boot and ("BootOrder: " + order) in boot, "the firmware's boot entries and order are as before")
        if MODE in ("alongside", "free"):
            check("RoninOS" not in sh.run("mkdir -p /mnt/e; mount -o ro /dev/vda1 /mnt/e && ls /mnt/e/EFI; umount /mnt/e"),
                  "RoninOS's boot loader is taken off the shared EFI partition again")
        check(sh.run("lsblk -lno TYPE /dev/vda | grep -c part").strip() == {"alongside": "4", "free": "2"}.get(MODE, "1"),
              "and its partitions are taken away again")
    if MODE == "whole" and not NVIDIA:
        # A damaged stick (its own list says another sum): said, with nothing on the disk changed
        write_answers()
        out = sh.run("rm -rf /tmp/bad; mkdir -p /tmp/bad/live; ln -s /run/live/medium/live/base.squashfs /tmp/bad/live/; "
                     "ln -s /run/live/medium/roninos /tmp/bad/; sed '/base.squashfs/s/^./x/' /run/live/medium/b3sum.txt > /tmp/bad/b3sum.txt; "
                     "head -c 4M /dev/vda | sha256sum > /tmp/before; RONINOS_LIVE_MEDIUM=/tmp/bad RONINOS_CHECK_STATE=/tmp/bad/state "
                     "/usr/lib/roninos-installer/roninos-install --config /tmp/answers </dev/null | grep '^FAILED' | sed 's/$/ ;/'; "
                     "head -c 4M /dev/vda | sha256sum | cmp - /tmp/before && echo SAME; lsblk -lno TYPE /dev/vda | grep -c part", 900, again=False)
        sh.up()
        # for its sum, and not because the list itself is missing: that also says "damaged"
        why = sh.run("grep -acF 'live/base.squashfs is damaged (it does not match b3sum.txt)' /var/log/roninos-install.log", 30)
        check(why.strip().splitlines()[-1:] == ["1"], "the log says which file is damaged, and that it was its sum")
        check("FAILED The USB stick is damaged" in out and out.count("FAILED") == 1,
              "a damaged USB stick is found before the install starts, and nothing else is said")
        check("SAME" in out and out.strip().endswith("0"), "and nothing on the disk was changed")
    write_answers()
    t0 = time.time()
    since = sh.run("date +%s")
    nv = ""
    if NVIDIA:
        nv = ("RONINOS_NVIDIA_FLAVOUR=" + ("nvidia-legacy" if NVIDIA == "580" else "nvidia") + " RONINOS_SECURE_BOOT=0 "
              + ("RONINOS_READY_DIR=/nonexistent RONINOS_NVIDIA_OFFLINE=/nonexistent " if NVIDIA == "internet" else ""))
    out = sh.run(nv + "/usr/lib/roninos-installer/roninos-install --config /tmp/answers </dev/null; echo RC=$?", 3600, again=False)
    took = time.time() - t0
    sh.up()   # the install resets the serial console (echo back on, 80 columns)
    log(f"install took {took:.0f} s")
    log("timings:\n" + sh.run("grep -a '^--- ' /var/log/roninos-install.log"))
    LOG.write(sh.run("tail -n 60 /var/log/roninos-install.log") + "\n")
    check("RC=0" in out and "\nDONE" in out, "the installer finished (DONE)")
    if failures:
        log("RONINOS-INSTALL-TEST: FAIL " + "; ".join(failures)); stop(q, sh); sys.exit(1)
    check(re.findall(r"PROGRESS (\d+)", out) == sorted(re.findall(r"PROGRESS (\d+)", out), key=int), "progress only goes up")
    # The new system's package scripts run in a chroot with a /run of its own: they never reach the
    # live system's systemd (which reloaded itself and reset the console when they did).
    touched = sh.run(f"journalctl -b --since @{since} --no-pager -o cat 2>/dev/null | grep -cE 'Reloading requested|Reexecuting requested|Reload requested' || true", 60)
    LOG.write(sh.run(f"journalctl -b --since @{since} --no-pager -o short 2>/dev/null | grep -E 'Reload|Reexecut' | head -n 5", 60) + "\n")
    check(touched.strip() == "0", "the install never reaches the live system's services")
    check("No such file" in sh.run("ls /tmp/answers 2>&1"), "the answers file (with the password) is deleted")
    check(PASSWORD_PART not in sh.run("cat /var/log/roninos-install.log"), "the password is not in the install log")

# The firmware's boot entries the install left (next to Windows, the RoninOS entry is the only way in).
entries = sh.run("efibootmgr -v 2>&1 | cut -c1-160", 30)
log("boot entries after the install:\n" + entries)
if MODE != "whole":
    first = re.search(r"BootOrder: ([0-9A-F]{4})", entries)
    check(bool(first) and re.search(rf"Boot{first.group(1)}\* RoninOS\s+HD\(\d+,GPT,.*\\EFI\\RoninOS\\shimx64\.efi", entries) is not None,
          "the firmware starts RoninOS first (its boot entry)")

OWN = sh.run("uname -r").strip()     # the kernel of the ISO under test: the live system runs it
# What is on the disk now (mounted read-only from the live system).
sh.run("mkdir -p /mnt/t; mount -o ro,subvol=@ LABEL=RoninOS /mnt/t; mount -o ro,subvol=@home LABEL=RoninOS /mnt/t/home")
check("btrfs" in sh.run("findmnt -no FSTYPE /mnt/t"), "the system is on btrfs (subvolumes @ and @home)")
check(sh.run(f"ls -d /mnt/t/home/{USER}").endswith(f"/home/{USER}"), "the account's home exists")
check(sh.run("chroot /mnt/t dpkg -l live-boot live-config roninos-installer cage foot python3-textual-image "
             "2>/dev/null | grep -c '^ii' || true").strip() == "0",
      "no live-only packages, no installer and no installer-only programs (foot, cage) on the installed system")
if NVIDIA:
    if NVIDIA in ("offline", "580"):
        want = "nvidia-legacy" if NVIDIA == "580" else "nvidia"
        check(sh.run(f"grep -acx -- \"--- with the ready-made driver for this PC's graphics: {want}\" /var/log/roninos-install.log || true").strip() == "1",
              "with no internet, the NVIDIA driver came from the USB stick, ready-made")
    if NVIDIA == "internet":
        check(sh.run("grep -ac 'ready-made driver for this\\|from the USB stick' /var/log/roninos-install.log || true").strip() == "0",
              "the driver was put in on the PC, with the NVIDIA driver from the internet, not the USB stick")
    LOG.write(sh.run("ls /mnt/t/lib/modules/*/updates/dkms/; chroot /mnt/t dpkg -l roninos-nvidia roninos-nvidia-legacy "
                     "roninos-nvidia-legacy-pin nvidia-kernel-open-dkms nvidia-kernel-dkms 2>/dev/null | tail -n 5") + "\n")
    check(sh.run("ls /mnt/t/lib/modules/*/updates/dkms/ | grep -c '^nvidia.*\\.ko' || true").strip() not in ("", "0"),
          "the NVIDIA driver's modules are in the new system")
    # built already (packages/roninos-modules): the install spends no time on it, and needs no compiler
    if NVIDIA in ("offline", "580"):
        check(sh.run("ls -d /mnt/t/var/lib/dkms/nvidia/*/*-roninos 2>/dev/null | wc -l").strip() == "0"
              and sh.run(f"chroot /mnt/t dpkg -S /lib/modules/$(ls /mnt/t/lib/modules | tail -n 1)/updates/dkms/nvidia.ko.xz").startswith(NV_PKG + "-modules-"),
              "they came built already: DKMS built none during the install")
    check(sh.run(f"chroot /mnt/t dpkg -l {NV_PKG} 2>/dev/null | grep -c '^ii' || true").strip() == "1", f"{NV_PKG} is installed")
    if NVDEBS:
        # The internet gives the published RoninOS packages; the change under test may be in its own
        # roninos-nvidia* packages (audit 20 Dec: a fix to 580's was never what this test ran). Each
        # one the install put in is replaced by the build's, before the new system first starts.
        # /mnt/t is mounted read-only above; it is writable only for this, with /dev, /proc and /sys
        # for the packages' scripts. A copy or dpkg that fails prints NOT, whatever the version says
        # (the first run of this, on 9ca0e04, failed to copy and a same-version 620 passed anyway).
        asked = sh.run(f"chroot /mnt/t dpkg-query -W -f='${{Depends}}' {NV_PKG}")
        PUBLISHED_ASKS_DEBIAN_HEADERS = re.search(r"\blinux-headers-amd64\b", asked) is not None
        out = sh.run("mkdir -p /mnt/x; mountpoint -q /mnt/x || mount -t 9p -o trans=virtio xfer /mnt/x; "
                     "mount -o remount,rw /mnt/t || echo 'NOT writable /mnt/t'; "
                     "for d in dev proc sys; do mount --bind /$d /mnt/t/$d; done; "
                     # its kernel modules first: the published driver may be from before they had a package
                     # (the build has them for the kernel before this one too, which is not in here)
                     "k=$(ls /mnt/t/lib/modules | sort -V | tail -n 1); "
                     "cp /mnt/x/nvidia-kernel-open-dkms_*.deb /mnt/x/roninos-nvidia-modules_*.deb /mnt/x/roninos-nvidia-modules-${k}_*.deb /mnt/t/tmp/ && "
                     "chroot /mnt/t sh -c 'dpkg -i /tmp/nvidia-kernel-open-dkms_*.deb /tmp/roninos-nvidia-modules*.deb; r=$?; rm -f /tmp/nvidia-kernel-open-dkms_*.deb /tmp/roninos-nvidia-modules*.deb; exit $r' >/tmp/nv-dpkg.log 2>&1 "
                     "|| { echo 'NOT the modules'; tail -n 5 /tmp/nv-dpkg.log; }; "
                     "for f in /mnt/x/nvidia-kernel-open-dkms_*.deb /mnt/x/roninos-nvidia*.deb; do p=$(dpkg-deb -f $f Package); v=$(dpkg-deb -f $f Version); "
                     "chroot /mnt/t dpkg-query -W -f='${Status}' $p 2>/dev/null | grep -q 'install ok installed' || continue; "
                     "if cp $f /mnt/t/tmp/nv.deb && chroot /mnt/t dpkg -i /tmp/nv.deb >/tmp/nv-dpkg.log 2>&1; then "
                     "[ \"$(chroot /mnt/t dpkg-query -W -f='${Version}' $p)\" = \"$v\" ] && echo \"$p=$v\" || echo \"NOT $p=$v\"; "
                     "else echo \"NOT $p=$v (install failed)\"; tail -n 5 /tmp/nv-dpkg.log; fi; rm -f /mnt/t/tmp/nv.deb; done; "
                     "for d in sys proc dev; do umount /mnt/t/$d; done; mount -o remount,ro /mnt/t || echo 'NOT read-only again /mnt/t'", 1800)   # 620's kernel modules are built again
        log("this build's Nvidia packages: " + out.replace("\n", " "))
        NV_BUILT = re.findall(r"^(roninos-nvidia\S*|nvidia-kernel-open-dkms)=(\S+)$", out, re.M)
        check(re.search(re.escape(NV_PKG) + "=", out) is not None and "NOT " not in out,
              "this build's own roninos-nvidia packages replace the published ones")
    if NVIDIA != "580":
        check("+roninos" in sh.run("chroot /mnt/t dpkg-query -W -f='${Version}' nvidia-kernel-open-dkms"),
              "620's kernel modules are the ones with RoninOS's patches")
    if NVIDIA == "580":
        check(sh.run("chroot /mnt/t dpkg -l roninos-nvidia-legacy-pin roninos-nvidia nvidia-kernel-open-dkms 2>/dev/null | grep '^ii' | awk '{print $2}' | tr '\\n' ' '").strip()
              == "roninos-nvidia-legacy-pin", "580's version pin is in, and nothing of 620")
        check(sh.run("chroot /mnt/t dpkg-query -W -f='${Version}' nvidia-kernel-dkms 2>/dev/null").startswith("580."),
              "the kernel module is the 580 branch's")
    check(sh.run("test -e /mnt/t/var/lib/roninos/nvidia-pending && echo yes || echo no").strip() == "no", "nothing left pending")
    check(sh.run("chroot /mnt/t sh -c 'lsinitramfs /boot/initrd.img-" + OWN + "' 2>/dev/null | grep -c '^etc/modprobe.d/roninos-nvidia.conf$' || true").strip() == "1",
          "the initramfs is the one made with the driver (its settings are in it)")
# the installed system makes the boot entry again on this PC if the firmware loses it (audit 20 Dec)
check(re.fullmatch(r"\S+ first", sh.run("cat /mnt/t/var/lib/roninos/boot-entry-seen 2>&1").strip()) is not None,
      "this PC is recorded for RoninOS's boot entry")
# the install's log goes with the system, with how long each step took (owner 23 Dec)
sh.run("mkdir -p /mnt/l; mount -o ro,subvol=@log LABEL=RoninOS /mnt/l")
check(sh.run("grep -acE '^--- [0-9]+s .*: took [0-9.]+ s$' /mnt/l/roninos-install.log || true").strip() not in ("", "0"),
      "the install's log, with its timings, is on the installed system")
check(PASSWORD_PART not in sh.run("grep -rh ronin-pass /mnt/l 2>/dev/null | head -n 3; umount /mnt/l"), "with no password in it")
check(sh.run("cat /sys/block/zram0/disksize; swapon --noheadings --show=NAME").strip().endswith("/dev/zram0"),
      "the live system keeps its own swap, in memory")
check(sh.run("cat /mnt/t/etc/hostname") == f"{USER}-pc", "the computer name is set")
check(sh.run("readlink /mnt/t/etc/localtime").endswith("Europe/Madrid"), "the time zone is set")
if MODE == "alongside":
    # next to Windows the PC's clock itself keeps local time, as Windows reads it (CI 18 Dec: hwclock
    # was missing and the clock stayed in UTC, said only in the log)
    rtc = sh.run("cat /sys/class/rtc/rtc0/since_epoch; date +%s; TZ=Europe/Madrid date +%z")
    log("RTC since epoch, now, offset: " + rtc.replace("\n", " "))
    try:
        r, now, off = rtc.split()
        offset = (1 if off[0] == "+" else -1) * (int(off[1:3]) * 3600 + int(off[3:5]) * 60)
        rtc_local = abs(int(r) - (int(now) + offset)) < 120
    except ValueError:
        rtc_local = False
    check(rtc_local, "with Windows, the PC's clock is set to local time")
check('XKBLAYOUT="es"' in sh.run("cat /mnt/t/etc/default/keyboard"), "the keyboard is set")
check("LANG=es_ES.UTF-8" in sh.run("cat /mnt/t/etc/default/locale"), "the language is set")
check("/usr/lib/roninos/greeter-start" in sh.run("cat /mnt/t/etc/greetd/config.toml") and "initial_session" not in sh.run("cat /mnt/t/etc/greetd/config.toml"),
      "a login screen with a password, no automatic login")
check(f'"lastSuccessfulUser": "{USER}"' in sh.run("cat /mnt/t/var/cache/dms-greeter/.local/state/memory.json") and
      "roninos-theme.json" in sh.run("grep customThemeFile /mnt/t/var/cache/dms-greeter/settings.json"),
      "the login screen has the RoninOS look and the account already chosen")
check(PASSWORD_PART not in sh.run(f"grep -r {PASSWORD_PART} /mnt/t/etc /mnt/t/var/log 2>/dev/null | head -n 3; echo end"),
      "the password is in no file on the installed system (only its hash in /etc/shadow)")
# the drivers DKMS built are for RoninOS's own kernel, the one it starts with. Nothing signs them:
# RoninOS runs with Secure Boot off, and its kernel does not check signatures (kernel/config.sh)
kernels = sh.run("ls /mnt/t/lib/modules")
log("kernels installed: " + kernels.replace("\n", " "))
images = sh.run("cd /mnt/t/boot && ls vmlinuz-*").split()
# One more is right in one case: with a new kernel under test the published driver is still the one for the kernel
# before it, and its modules' package asks for that kernel (the daily check of 30 Dec, with 7.3.11).
brought = ""
if NVDEBS and NVIDIA == "internet":
    # with this system's shell and apt: the installed one is mounted read-only here, with no /dev and no room for
    # apt's temporary files, and both answered with an error instead (30 Dec)
    brought = sh.run("for k in $(ls /mnt/t/lib/modules); do [ $k != " + OWN + " ] || continue; "
                     "chroot /mnt/t dpkg-query -W -f='${Status} ${Depends}' roninos-nvidia-modules-$k 2>/dev/null | grep -q \"^install ok installed .*linux-image-$k\" && "
                     "apt-mark -o Dir=/mnt/t showauto linux-image-$k 2>/dev/null | grep -qx linux-image-$k && echo $k; done").strip()
    log("the kernel the published driver brought: " + (brought or "none"))
check(kernels_ok(images, OWN, brought), "the installed system has RoninOS's own kernel and no other")
# Nor the headers of another, which make a folder there too. One exception, from the internet: the
# roninos-nvidia published until RoninOS had its own kernel asks for Debian's headers, and the install
# takes that one. It ends by itself once the published package no longer asks for them (PR 86's round).
others = [k for k in kernels.split() if not re.fullmatch(r"[0-9.]+-roninos", k)]
if PUBLISHED_ASKS_DEBIAN_HEADERS and others:
    log("the published driver package still asks for Debian's headers: " + " ".join(others))
    check(all(re.fullmatch(r"[0-9.]+\+deb13-amd64", k) for k in others) and
          sh.run("ls -d " + " ".join(f"/mnt/t/lib/modules/{k}/kernel" for k in others) + " 2>/dev/null | wc -l").strip() == "0",
          "what the published driver package brought is only headers, no kernel")
else:
    check(not others, "nor the headers of any other kernel")
mods = sh.run("find /mnt/t/lib/modules/*-roninos/updates/dkms -name '*.ko*' | sort")
log("DKMS modules: " + mods.replace("\n", " "))
check(re.search(rf"/{re.escape(OWN)}/\S*v4l2loopback\.ko", mods) is not None, "DKMS built the drivers for RoninOS's kernel")
grubcfg = sh.run("cat /mnt/t/boot/grub/grub.cfg")
# the boot menu GRUB itself wrote: its recovery entries are "safe graphics" ones that start to a login,
# never Debian's root shell, which refuses with root locked (audit 18 Dec: only the settings were tested)
safe = re.findall(r"menuentry '[^']*\(safe graphics\)'.*?\n\s*linux\s+([^\n]*)", grubcfg, re.S)
log("safe graphics entries: " + " | ".join(safe))
check(bool(safe) and all(" nomodeset" in l and not re.search(r"(^|\s)(single|recovery)(\s|$)", l) for l in safe)
      and "(recovery mode)" not in grubcfg, "the boot menu's recovery entries start with safe graphics to a login")
sh.run("umount /mnt/t/home /mnt/t")
efi = sh.run("mkdir -p /mnt/e; mount -o ro LABEL=EFI /mnt/e 2>/dev/null || mount -o ro /dev/vda1 /mnt/e; find /mnt/e -iname '*.efi' | sort; umount /mnt/e")
check("/EFI/RoninOS/shimx64.efi" in efi and "/EFI/RoninOS/grubx64.efi" in efi, "the boot loader is Debian's signed shim + GRUB")
if MODE == "whole":
    check("/EFI/BOOT/BOOTX64.EFI" in efi.upper().replace("/MNT/E", "") or "/EFI/BOOT/BOOTX64.EFI" in efi, "the firmware's default path starts it too")
elif FREE:
    if NEW_ESP:
        check(sh.run("lsblk -lno PARTTYPE,LABEL /dev/vda | grep -i c12a7328-f81f-11d2-ba4b-00a0c93ec93b") .endswith("EFI"),
              "RoninOS made its own EFI partition in the free space")
        check("/EFI/BOOT/BOOTX64.EFI" in efi or "/EFI/BOOT/bootx64.efi" in efi, "the firmware's default path on it starts RoninOS")
    else:
        check("/EFI/other/grubx64.efi" in efi, "the other Linux's boot loader is still there")
        check(settles("lsblk -lno PARTTYPE /dev/vda | grep -ci c12a7328-f81f-11d2-ba4b-00a0c93ec93b", "1"),
              "the EFI partition already there is shared (no second one)")
        check(not re.search(r"/EFI/BOOT/BOOTX64\.EFI", efi, re.I), "the other Linux's default boot path is left alone")
    check(sh.run("lsblk -lno TYPE /dev/vda | grep -c part").strip() == "3", "RoninOS added only its own partitions, in the free space")
    check("Other Linux" in grubcfg, "the boot menu offers the other Linux")
    sh.run(f"mount -o ro {OTHER} /mnt/o")
    if not check(sh.run("cd /mnt/o && sha256sum -c --quiet /tmp/other.sums && echo SUMS-OK", 600).endswith("SUMS-OK"), "every file of the other Linux is intact"):
        log("what the live system's /tmp holds: " + sh.run("ls -la /tmp | head -n 20; findmnt /tmp; findmnt | wc -l; "
                                                          "journalctl -b --no-pager | grep -iE 'tmp\\.mount|Unmount' | tail -n 15", 60))
    sh.run("umount /mnt/o")
else:
    check("/EFI/Microsoft/Boot/bootmgfw.efi" in efi, "Windows' boot loader is still there")
    check("Windows" in grubcfg, "the boot menu offers Windows")
    sizes = sh.run("blockdev --getsize64 /dev/vda3; ntfsresize --info --force --no-progress-bar /dev/vda3 | grep -i 'Current volume size'")
    check(str(30 * GiB) in sizes, "Windows' partition is now 30 GB")
    check(settles("w=$(sgdisk -i 3 /dev/vda | sed -n 's/^Last sector: \\([0-9]*\\).*/\\1/p'); "
                  "r=$(sgdisk -p /dev/vda | awk '$NF == \"RoninOS\" {print $2}'); [ \"$r\" = $((w + 1)) ] && echo RIGHT-AFTER", "RIGHT-AFTER", 30),
          "RoninOS is in the room made right after Windows, not in the bigger free part at the end")
    sh.run("mount -t ntfs-3g -o ro /dev/vda3 /mnt/w")
    if not check(sh.run("cd /mnt/w && sha256sum -c --quiet /tmp/win.sums && echo SUMS-OK", 600).endswith("SUMS-OK"), "every Windows file is intact"):
        log("what the live system's /tmp holds: " + sh.run("ls -la /tmp | head -n 20; findmnt /tmp; findmnt | wc -l; "
                                                          "journalctl -b --no-pager | grep -iE 'tmp\\.mount|Unmount' | tail -n 15", 60))
    sh.run("umount /mnt/w")

# Phase 2 needs a console to check from: a test-only GRUB line adds the serial shell. With /run, as in
# the installer: os-prober asks udev for a partition's type, and without it this left Windows out of the
# menu the install had made with it (ISO round of PR 86).
sh.run("mount -o subvol=@ LABEL=RoninOS /mnt/t && mount LABEL=EFI /mnt/t/boot/efi 2>/dev/null || mount /dev/vda1 /mnt/t/boot/efi; "
       "for m in dev proc sys run; do mount --bind /$m /mnt/t/$m; done; "
       "echo 'GRUB_CMDLINE_LINUX=\"$GRUB_CMDLINE_LINUX console=ttyS0 systemd.debug_shell=ttyS1\"' > /mnt/t/etc/default/grub.d/zz-install-test.cfg; "
       "echo 'GRUB_TERMINAL_INPUT=console; GRUB_TERMINAL_OUTPUT=\"console serial\"; GRUB_SERIAL_COMMAND=\"serial --unit=0 --speed=115200\"' >> /mnt/t/etc/default/grub.d/zz-install-test.cfg; "
       "chroot /mnt/t update-grub >/dev/null 2>&1; for m in run sys proc dev boot/efi; do umount /mnt/t/$m; done; umount /mnt/t")
stop(q, sh)

# ---- phase 2: the installed system, from its own disk ---------------------------------------
# The boot entries the install left in the firmware (fifth audit: the test used to copy shim to the
# default path itself), so it starts the way a PC does, from the RoninOS entry.
subprocess.run(["virt-fw-vars", "-i", vars1, "--output-json", f"{OUT}/vars-install.json"], capture_output=True, check=True)
boot = json.load(open(f"{OUT}/vars-install.json"))
boot["variables"] = [v for v in boot["variables"] if re.fullmatch(r"Boot[0-9A-F]{4}|BootOrder", v["name"])]
json.dump(boot, open(f"{OUT}/vars-boot.json", "w"))
# First with Secure Boot on, Microsoft's keys, in every layout: shim would refuse RoninOS's kernel and
# drivers, so the boot menu is only the notice that says to turn it off (audit 21 Dec). The disk is
# opened read-only for it.
vars_sb = f"{OUT}/vars-sb.fd"
subprocess.run(["virt-fw-vars", "-i", f"{OVMF}/OVMF_VARS_4M.ms.fd", "-o", vars_sb, "--set-json", f"{OUT}/vars-boot.json"],
               capture_output=True, check=True)
log("phase 2: start from the disk with Secure Boot on")
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import secure_boot_menu
secure_boot_menu.run(OUT, vars_sb, ["-drive", f"file={DISK},if=virtio,format=qcow2,snapshot=on"], log, check,
                     others=["Windows"] if MODE == "alongside" else ["Other Linux"] if FREE else [])
# Then with Secure Boot off (the same firmware, no keys enrolled), as RoninOS runs, for every other check.
code, vars2 = f"{OVMF}/OVMF_CODE_4M.secboot.fd", f"{OUT}/vars-nosb2.fd"
subprocess.run(["virt-fw-vars", "-i", f"{OVMF}/OVMF_VARS_4M.fd", "-o", vars2, "--set-json", f"{OUT}/vars-boot.json"],
               capture_output=True, check=True)
log("phase 2: start from the disk with Secure Boot off")
q = qemu("installed", code, vars2, [])
qmp = Qmp(f"{OUT}/qmp.sock")
if MODE != "whole":
    time.sleep(6); qmp.shot("10-boot-menu")
    # GRUB also reads the serial port here: nothing is typed to it until its countdown is over, or a
    # letter of a command ("e") opens its editor and the start waits there (CI 2026-12-15, free-new-esp)
    grub_done(f"{OUT}/serial-installed.log")
sh = Shell(f"{OUT}/shell.sock")
check(sh.up(), "the installed system starts from its disk")
# The debug shell answers before /tmp is mounted. On a slow machine it was mounted while GRUB's update below
# ran, hid the file GRUB's package keeps there, and the update failed (29 Dec). sysinit.target comes after it.
sh.run("timeout 300 sh -c 'until systemctl is-active -q sysinit.target; do sleep 1; done'", 320)
check(sh.run("od -An -t u1 /sys/firmware/efi/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c 2>/dev/null | awk '{print $NF}'") in ("0", ""),
      "Secure Boot is off")
check("boot=live" not in sh.run("cat /proc/cmdline"), "it is the installed system, not the live one")
check(sh.run("uname -r").strip() == OWN, "it starts with this version's kernel")
current = sh.run("efibootmgr | sed -n 's/^BootCurrent: //p'")
check(bool(current) and re.search(rf"^Boot{current}\*? +RoninOS\b", sh.run("efibootmgr"), re.M) is not None,
      "it started from the RoninOS boot entry the install made")
# A GRUB or shim update runs grub-install; it must leave every boot entry alone (audit 10: without
# grub2/update_nvram false it deleted each entry named RoninOS, another disk's too). A second
# "RoninOS" entry stands in for another disk's; the order is put back after.
order = sh.run("efibootmgr | sed -n 's/^BootOrder: //p'")
other = "0077"
sh.run(f"efibootmgr -q -c -b {other} -d /dev/vda -p 1 -L RoninOS -l '\\EFI\\Other\\other.efi'")
check(re.search(rf"^Boot{other}\*? +RoninOS\b", sh.run("efibootmgr"), re.M) is not None, "a second RoninOS entry is made for the check")
# the firmware's default path is RoninOS's own (whole disk, its own EFI partition): every update writes
# it again, so a firmware that loses its entries (owner's PC, 18 Dec) starts today's shim and GRUB
own_default = MODE == "whole" or NEW_ESP
if own_default:
    sh.run("echo stale > /boot/efi/EFI/BOOT/BOOTX64.EFI")
# an automatic update: no one to answer a question (shim's asked about Secure Boot and failed). In
# the order apt runs them: GRUB's update leaves shim's Secure Boot check pending (a dpkg trigger),
# which dpkg runs before it ends; dpkg-reconfigure refuses a package with one pending (CI 16 Dec).
up = sh.run("export DEBIAN_FRONTEND=noninteractive; r=0; "
            "for s in 'dpkg-reconfigure grub-efi-amd64' 'dpkg --configure --pending' 'dpkg-reconfigure shim-signed-common' "
            "'dpkg-reconfigure shim-signed' 'dpkg --configure --pending'; do "
            "$s >> /tmp/reconf.log 2>&1 || { r=1; echo \"failed: $s\" >> /tmp/reconf.log; }; done; "
            "echo RC=$r; tail -n 8 /tmp/reconf.log", 600)
log("GRUB and shim set up again:\n" + up)
check(up.startswith("RC=0") and sh.run("dpkg --audit | wc -l") == "0", "GRUB's and shim's updates finish on their own, Secure Boot off")
after = sh.run("efibootmgr")
check(re.search(rf"^Boot{other}\*? +RoninOS\b", after, re.M) is not None and
      re.search(rf"^Boot{current}\*? +RoninOS\b", after, re.M) is not None,
      "a GRUB update leaves the boot entries alone, another RoninOS's included")
if own_default:
    check(sh.run("cmp -s /boot/efi/EFI/BOOT/BOOTX64.EFI /boot/efi/EFI/RoninOS/shimx64.efi && echo SAME") == "SAME",
          "a GRUB update writes the firmware's default path again (RoninOS's own)")
elif MODE == "free":
    check(sh.run("ls /boot/efi/EFI/BOOT/BOOTX64.EFI /boot/efi/EFI/BOOT/bootx64.efi 2>/dev/null | wc -l") == "0",
          "a GRUB update leaves another system's default path alone")
sh.run(f"efibootmgr -q -b {other} -B; efibootmgr -q -o {order}")
check(sh.run("efibootmgr | sed -n 's/^BootOrder: //p'") == order, "the boot order is as the install left it")
# A firmware that loses RoninOS's entry (owner's PC after a hang, 18 Dec) gets it back at the next
# start: roninos-boot-entry ran at this one and left the entry alone, and makes it again once gone.
check(sh.run("systemctl is-enabled roninos-boot-entry; systemctl show -p Result --value roninos-boot-entry").split() == ["enabled", "success"],
      "the boot entry check runs at every start")
sh.run(f"efibootmgr -q -b {current} -B; systemctl start roninos-boot-entry")
again = re.search(r"^Boot([0-9A-F]{4})\*? +RoninOS\b", sh.run("efibootmgr"), re.M)
check(again is not None and "\\EFI\\RONINOS\\" in sh.run(f"efibootmgr -v | grep '^Boot{again.group(1)}'").upper(),
      "a boot entry the firmware lost is made again")
if again:
    sh.run(f"efibootmgr -q -o {order.replace(current, again.group(1))}")
# the process itself: earlyoom's command line names dms-greeter too and matched a looser grep (18 Dec)
check(settles("pgrep -f '^/usr/bin/dms-greeter ' >/dev/null && echo Y''ES || echo NO", "YES", 120), "the login screen runs")
check("LANG=es_ES.UTF-8" in sh.run("tr '\\0' '\\n' < /proc/$(pgrep -o -f '^/usr/bin/dms-greeter ')/environ | grep '^LANG='"),
      "the login screen speaks the chosen language")
# one firewall, ufw, with RoninOS's rules (the ports above 1024 open, as Fedora's; tested with real
# packets in tests/firewall-netns.sh): no other one beside it (audit 18 Dec: two were on, and ufw
# kept dropping what the other opened)
ufw = sh.run("ufw status verbose")
check("Status: active" in ufw and "1025:65535/tcp" in ufw and "1025:65535/udp" in ufw,
      "the firewall (ufw) opens the ports above 1024")
tables = sh.run("nft list tables 2>&1")
log("nft tables: " + tables.replace("\n", " | "))
check(set(t for t in tables.split("\n") if t) <= {"table ip filter", "table ip6 filter"}, "ufw is the only firewall (no other nft table)")
check(all(sh.run(f"systemctl is-enabled {u} 2>/dev/null || true") in ("", "disabled", "masked", "not-found")
          for u in ("nftables.service", "firewalld.service")), "no other firewall service is on")
# RoninHub's helper as systemd runs it: SIGTERM to the helper alone, stopped before the network goes
helper = sh.run("systemctl show roninhub-helper.service -p KillMode -p TimeoutStopUSec -p After")
log("roninhub-helper: " + helper.replace("\n", " | "))
check("KillMode=mixed" in helper and "TimeoutStopUSec=30min" in helper and "network.target" in helper,
      "RoninHub's helper finishes an install at shutdown, before the network goes")
# kernel TLS works again: 7.3.10 has the fix for CVE-2026-145930, which kept it off before
# (a program asks for it with TCP_ULP "tls", which loads the module on demand)
sh.run("python3 -c \"import socket; socket.socket().setsockopt(6, 31, b'tls')\" 2>/dev/null; true")
check(sh.run("grep -c '^tls ' /proc/modules || true").strip() == "1", "kernel TLS loads when a program asks for it")
log("boot time: " + sh.run("systemd-analyze time 2>&1 | head -n 2", 60))
log("slowest units:\n" + sh.run("systemd-analyze blame 2>&1 | head -n 12", 60))
log("critical chain:\n" + sh.run("systemd-analyze critical-chain 2>&1 | head -n 25", 60))
LOG.write(sh.run("systemctl --failed --no-legend --plain 2>&1; journalctl -b -p err --no-pager 2>&1 | tail -n 30") + "\n")
if NVDEBS and NVIDIA == "internet":
    # the count below is of this start, the first one with this build's Nvidia packages in
    running = sh.run("dpkg-query -W -f='${Package}=${Version}\\n' 'roninos-nvidia*' nvidia-kernel-open-dkms 2>/dev/null")
    log("Nvidia packages in the started system: " + running.replace("\n", " "))
    check(bool(NV_BUILT) and all(f"{p}={v}" in running.split() for p, v in NV_BUILT),
          "the started system runs this build's roninos-nvidia packages")
if NVIDIA:
    # no Nvidia card in this VM, so no nvidia driver: the persistence daemon is not started, and not
    # failed (it starts when the driver comes up; audit 20 Dec)
    state = sh.run("systemctl is-enabled nvidia-persistenced.service 2>&1; systemctl is-active nvidia-persistenced.service 2>&1").split()
    log("nvidia-persistenced: " + " ".join(state))
    check(state[-1:] == ["inactive"] and "enabled" not in state, "with no Nvidia card the persistence daemon is neither started nor failed")
no_failed_services("no service failed during start-up")
# Debian's security fixes reach the installed PC: the source automatic updates take them from (audit
# 18 Dec: no test looked at it)
srcs = sh.run("cat /etc/apt/sources.list /etc/apt/sources.list.d/*.list /etc/apt/sources.list.d/*.sources 2>/dev/null")
check(re.search(r"^deb https?://security\.debian\.org/\S* ?trixie-security main", srcs, re.M) is not None or
      re.search(r"^URIs: https?://security\.debian\.org/[\s\S]*?^Suites: .*trixie-security", srcs, re.M) is not None,
      "the installed system's sources include trixie-security")
log("apt-cache policy:\n" + sh.run("apt-cache policy 2>&1 | grep -E 'trixie|RoninOS' | head -n 20", 60))
# What the person chose works in the running system, not only in its files.
check(sh.run("timedatectl show -p Timezone --value") == "Europe/Madrid", "the clock uses the chosen time zone")
check(sh.run("hostname") == f"{USER}-pc", "the computer has the chosen name")
groups = sh.run(f"id -nG {USER}").split()
check("sudo" in groups, "the account can run admin tasks (sudo group)")
check("input" not in groups, "the account is not in the input group (it would let any program read every keyboard)")
check(sh.run(f"{PASSWORD_SH} | runuser -u {USER} -- sudo -S -k true 2>/dev/null && echo PA''SS") == "PASS",
      "the chosen password works for admin tasks")
check(login_screen_up(), "the login screen is up")
qmp.shot("11-login-screen")
qmp.keys(PASSWORD_KEYS); qmp.key("ret")
check(settles(f"pgrep -u {USER} -x Hyprland >/dev/null && echo Y''ES || echo NO", "YES", 120),
      "the password logs in to the RoninOS desktop")
check(settles(f"pgrep -u {USER} -f '^/usr/bin/dms qs ' >/dev/null && echo Y''ES || echo NO", "YES", 120),
      "the desktop shell (DMS) runs after logging in from the login screen")
qmp.shot("12-after-login")
hypr = f"u=$(id -u {USER}); sig=$(ls /run/user/$u/hypr | head -n 1); runuser -u {USER} -- env XDG_RUNTIME_DIR=/run/user/$u HYPRLAND_INSTANCE_SIGNATURE=$sig hyprctl"
check("Spanish" in sh.run(hypr + " devices | grep -m1 'active keymap'"), "the desktop types with the chosen keyboard")
env = sh.run(f"tr '\\0' '\\n' < /proc/$(pgrep -o -u {USER} -x Hyprland)/environ | grep -E '^(LANG|LC_ALL|LANGUAGE)='")
log("desktop language: " + env.replace("\n", " "))
check("LANG=es_ES.UTF-8" in env, "the desktop runs in the chosen language")
check(sh.run(f"runuser -u {USER} -- date +%Z") in ("CET", "CEST"), "the desktop shows Madrid's time")
check("Status: active" in sh.run("ufw status verbose") and "deny (incoming)" in sh.run("ufw status verbose"),
      "the firewall is on: nothing comes in unless asked for")
check(sh.run("systemctl is-enabled apt-daily-upgrade.timer") == "enabled" and
      'Unattended-Upgrade "1"' in sh.run("apt-config dump APT::Periodic"), "security fixes install on their own")
mark = f"/home/{USER}/.local/state/roninos/first-login-done"
for _ in range(12):
    if sh.run(f"test -e {mark} && echo MA''RK") == "MARK": break
    time.sleep(5)
else:
    log(sh.run(f"systemctl --user -M {USER}@ status roninos-first-login.service graphical-session.target --no-pager 2>&1 | head -n 30"))
check(sh.run(f"test -e {mark} && echo MA''RK") == "MARK", "RoninHub's first-login welcome ran")
time.sleep(10); qmp.shot("13-desktop")

# The swap file the PC hibernates to: its own subvolume, as big as the RAM, used after zram, and the
# kernel told where to resume from; with Secure Boot off the kernel offers hibernation, so DMS shows
# Hibernate (it asks /sys/power/state). Phase 4 hibernates and wakes up ("whole").
swaps = sh.run("swapon --show=NAME,PRIO --noheadings --raw")
log("swap:\n" + swaps)
check(re.search(r"^/swap/swapfile 10$", swaps, re.M) is not None and re.search(r"^/dev/zram0 100$", swaps, re.M) is not None,
      "the swap file is on, after zram (priority 10 and 100)")
check(sh.run("findmnt -no SOURCE /swap").endswith("[/@swap]"), "the swap file has its own subvolume, out of the snapshots")
ram_gib = -(-int(sh.run("awk '/^MemTotal:/ {print $2}' /proc/meminfo")) * 1024 // GiB)
check(sh.run("stat -c %s /swap/swapfile") == str(ram_gib * GiB), f"the swap file is as big as the RAM ({ram_gib} GiB)")
resume = f"resume=UUID={sh.run('findmnt -no UUID /')} resume_offset={sh.run('btrfs inspect-internal map-swapfile -r /swap/swapfile')}"
log("resume: " + resume)
check(f" {resume} " in f" {sh.run('cat /proc/cmdline')} ", "the kernel is told to resume from the swap file")
check("disk" in sh.run("cat /sys/power/state").split(), "the kernel offers hibernation (DMS shows Hibernate)")

# ---- phase 3: an update that breaks the start, the earlier version, Keep this version -------
if MODE == "whole" and NVIDIA in ("", "offline"):
    log("phase 3: snapshots")
    env_file = "/boot/efi/EFI/RoninOS/roninos.env"
    check(sh.run("findmnt -no OPTIONS /.snapshots").find("subvol=/@snapshots") >= 0, "the snapshots have their own subvolume at /.snapshots")
    check(all(o in sh.run("findmnt -no OPTIONS /.snapshots").split(",") for o in ("nosuid", "nodev")), "/.snapshots is mounted nosuid,nodev")
    check(sh.run("stat -c %a /.snapshots") == "750", "/.snapshots is root's only")
    check("roninos_boot=ok" in sh.run(f"grub-editenv {env_file} list"), "a good start is marked on the EFI partition")
    check(sh.run("snapper -c root list --columns number 2>&1 | tail -n +3 | wc -l") == "1", "snapper is set up (only its own snapshot 0)")
    sh.run(f"echo 'mine' > /home/{USER}/keep.txt; chown {USER}: /home/{USER}/keep.txt")
    for at in ("/var/lib/flatpak", "/var/log"):
        check(sh.run(f"findmnt -no SOURCE {at}").endswith(f"[/@{at.rsplit('/', 1)[1]}]"), f"{at} is its own subvolume, out of the snapshots")
    # An "update" that stops the login screen: a package whose install masks greetd.
    sh.run("rm -rf /tmp/brk; mkdir -p /tmp/brk/DEBIAN; printf 'Package: roninos-test-break\\nVersion: 1\\nArchitecture: all\\n"
           "Maintainer: test <t@t>\\nDescription: stops the login screen\\n' > /tmp/brk/DEBIAN/control; "
           "printf '#!/bin/sh\\nln -sf /dev/null /etc/systemd/system/greetd.service\\n' > /tmp/brk/DEBIAN/postinst; "
           "chmod 755 /tmp/brk/DEBIAN/postinst; dpkg-deb -b /tmp/brk /tmp/brk.deb >/dev/null")
    t0 = time.time()
    out = sh.run("apt-get install -y /tmp/brk.deb 2>&1 | tail -n 5", 600)
    # after the snapshot: an app installed from Flathub, a log line (both must still be there after going back)
    sh.run("mkdir -p /var/lib/flatpak/app/org.roninos.TestApp; echo app > /var/lib/flatpak/app/org.roninos.TestApp/mark; echo seen > /var/log/roninos-test.log")
    log(f"the update with its snapshot took {time.time() - t0:.0f} s")
    snaps = sh.run("snapper -c root list --columns number,type,description 2>&1 | tail -n +3")
    log("snapshots:\n" + snaps)
    pre = re.findall(r"^\s*(\d+)\s*[│|]\s*pre\s*[│|]\s*apt", snaps, re.M)
    check(len(pre) == 1, "the update made a snapshot before it")
    n = pre[-1] if pre else "0"
    grubcfg = sh.run("cat /boot/grub/grub.cfg")
    check("Earlier versions of RoninOS" in grubcfg and f"roninos.snapshot={n} " in grubcfg, "the boot menu lists the earlier version")
    check("menuentry 'Before installing software (" in grubcfg, "the boot menu says software was installed after that version")
    # The broken start: the login screen never comes, so the start is not marked good.
    boot_id = sh.run("cat /proc/sys/kernel/random/boot_id")
    sh.run("systemctl reboot", 5)
    serial = f"{OUT}/serial-installed.log"
    def next_boot(old, seen=None):
        # Type nothing into the shell's serial port before the new kernel is up: while the firmware
        # and GRUB are on screen the typed bytes reach GRUB's menu as keys (2026-12-12: "e", "c").
        grub_done(serial, os.path.getsize(serial) if seen is None else seen)
        for _ in range(90):
            time.sleep(4)
            try:
                b = sh.run("cat /proc/sys/kernel/random/boot_id", 4)
                if b and b != old and re.fullmatch(r"[0-9a-f-]{36}", b):
                    sh.up(); return b
            except OSError: pass
        return ""
    boot_id = next_boot(boot_id)
    check(bool(boot_id), "the PC restarts after the update")
    time.sleep(140)                                   # boot-ok gives the login screen 2 minutes
    check("greetd" not in sh.run("ps -eo comm | grep -x greetd || true"), "the broken update stopped the login screen")
    check("roninos_boot=started" in sh.run(f"grub-editenv {env_file} list"), "that start stays marked as not reaching the login screen")
    qmp.shot("14-broken-start")
    # The next start shows the menu by itself; down twice (past "Advanced options"), into the
    # earlier versions, the newest.
    seen = os.path.getsize(serial)
    sh.run("systemctl reboot", 5)
    shown = False
    for _ in range(120):
        time.sleep(0.5)
        with open(serial, "rb") as f:
            f.seek(seen); text = f.read().decode(errors="replace")
        if "Earlier versions of RoninOS" in text:
            shown = True; break
    check(shown, "after the broken start the boot menu shows by itself, with the earlier versions")
    time.sleep(1); qmp.shot("15-boot-menu-after-failed-start")
    for k in ("down", "down", "ret"):
        qmp.key(k); time.sleep(0.6)
    time.sleep(1); qmp.shot("16-earlier-versions")
    seen = os.path.getsize(serial)      # before the key: GRUB answers it at once, and that was missed (120 s)
    qmp.key("ret"); boot_id = next_boot(boot_id, seen)
    cmdline = sh.run("cat /proc/cmdline")
    check(f"roninos.snapshot={n} " in cmdline + " ", "the earlier version starts")
    check(sh.run("findmnt -no FSTYPE /") == "overlay", "it runs on a RAM overlay over the read-only snapshot")
    check(settles("pgrep -x greetd >/dev/null && echo Y''ES || echo NO", "YES", 120), "the earlier version has the login screen again")
    check("roninos-test-break" not in sh.run("dpkg -l roninos-test-break 2>&1 | grep ^ii || true"), "the earlier version does not have the update")
    check(sh.run(f"cat /home/{USER}/keep.txt") == "mine", "personal files are as they were left")
    check(sh.run("cat /var/lib/flatpak/app/org.roninos.TestApp/mark") == "app", "apps installed after the snapshot are still there")
    check(sh.run("cat /var/log/roninos-test.log") == "seen", "the logs written after the snapshot are still there")
    check(login_screen_up(), "the login screen is up on the earlier version")
    no_failed_services("nothing failed starting the earlier version")   # once all of it has started
    qmp.shot("17-earlier-version-login")
    qmp.keys(PASSWORD_KEYS); qmp.key("ret")
    if not check(settles(f"systemctl --user -M {USER}@ is-active roninos-snapshot-notice.service 2>&1", "active", 150),
                 "the notice asks whether to keep this version"):
        screen_logs("no notice after logging in")
    # the service asks 3 s after it starts: what the person has to see is the question, on the screen (29 Dec)
    if not check(settles("pgrep -f '^notify-send .*keep=Keep this versio[n]' >/dev/null && echo Y''ES || echo NO", "YES", 60)
                 and on_screen("dms:notification-popup"), "the question whether to keep this version is on the screen"):
        screen_logs("the notice is not on the screen")
    time.sleep(1); qmp.shot("18-keep-this-version")
    # Keep this version (what the notice's button runs, after the password).
    sh.run(f"roninos-restore {n}", 20)
    boot_id = next_boot(boot_id)
    check(bool(boot_id), "Keep this version restarts the PC")
    check("roninos.snapshot" not in sh.run("cat /proc/cmdline"), "it starts normally, from the disk")
    check(settles("pgrep -x greetd >/dev/null && echo Y''ES || echo NO", "YES", 120), "the login screen runs")
    check("roninos-test-break" not in sh.run("dpkg -l roninos-test-break 2>&1 | grep ^ii || true"), "the kept system is the one from before the update")
    check(sh.run(f"cat /home/{USER}/keep.txt") == "mine", "personal files are still there")
    check(sh.run("cat /var/lib/flatpak/app/org.roninos.TestApp/mark") == "app", "apps installed after the snapshot stay after keeping the earlier version")
    for _ in range(12):
        if sh.run("test -e /var/lib/roninos-snapshots/restored && echo WA''IT || echo DO''NE") == "DONE": break
        time.sleep(5)
    check("@previous" not in sh.run("btrfs subvolume list / 2>&1"), "the replaced system is deleted after a good start")
    check("roninos_boot=ok" in sh.run(f"grub-editenv {env_file} list"), "this start is marked good")
    no_failed_services("nothing failed after keeping the earlier version")
    qmp.shot("19-after-keep")
stop(q, sh)

# ---- phase 4: hibernation, with Secure Boot off ---------------------------------------------
# The same firmware with no keys enrolled (Secure Boot off) and the boot entries the install made.
if MODE == "whole" and NVIDIA in ("", "580"):
    log("phase 4: hibernate and wake up, Secure Boot off")
    vars3 = f"{OUT}/vars-nosb.fd"
    subprocess.run(["virt-fw-vars", "-i", f"{OVMF}/OVMF_VARS_4M.fd", "-o", vars3, "--set-json", f"{OUT}/vars-boot.json"],
                   capture_output=True, check=True)
    def kernel_up(name):
        # nothing typed into the shell's serial port while GRUB may read it as keys (see next_boot)
        grub_done(f"{OUT}/serial-{name}.log")
        return Shell(f"{OUT}/shell.sock")
    q = qemu("nosb", f"{OVMF}/OVMF_CODE_4M.secboot.fd", vars3, [])
    qmp = Qmp(f"{OUT}/qmp.sock")
    sh = kernel_up("nosb")
    check(sh.up(), "the installed system starts with Secure Boot off")
    check(sh.run("od -An -t u1 /sys/firmware/efi/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c 2>/dev/null | awk '{print $NF}'") in ("0", ""),
          "Secure Boot is off")
    check("disk" in sh.run("cat /sys/power/state").split(), "the kernel offers hibernation (DMS shows Hibernate)")
    check(settles("busctl call org.freedesktop.login1 /org/freedesktop/login1 org.freedesktop.login1.Manager CanHibernate", 's "yes"'),
          "logind says the PC can hibernate")
    check(login_screen_up(), "the login screen is up with Secure Boot off")
    qmp.keys(PASSWORD_KEYS); qmp.key("ret")
    settles(f"pgrep -u {USER} -x Hyprland >/dev/null && echo Y''ES || echo NO", "YES", 120)
    hypr_pid = sh.run(f"pgrep -o -u {USER} -x Hyprland")
    check(hypr_pid.isdigit(), "the desktop is up before hibernating")
    boot_id = sh.run("cat /proc/sys/kernel/random/boot_id")
    sh.run("echo still-here > /dev/shm/hibernate-test")       # RAM only: back only if the PC resumed
    env_list = "grub-editenv /boot/efi/EFI/RoninOS/roninos.env list | grep roninos_boot"
    check(settles(env_list, "roninos_boot=ok"), "this start is marked good before hibernating")
    # with the Frame, the look RoninOS comes with, the bar is drawn in its layer and there is no dms:bar
    check(on_screen("dms:frame"), "the panel is on the screen before hibernating")
    time.sleep(1); qmp.shot("20-before-hibernate")
    sh.run("systemctl hibernate", 5)
    try:
        q.wait(300); off = True
    except subprocess.TimeoutExpired:
        off = False
    check(off, "the PC hibernates and powers off")
    if not off:
        log("what the hibernating PC said:\n" + open(f"{OUT}/serial-nosb.log", errors="replace").read()[-3000:])
        q.kill(); q.wait()
    time.sleep(2)
    q = qemu("resume", f"{OVMF}/OVMF_CODE_4M.secboot.fd", vars3, [])
    qmp = Qmp(f"{OUT}/qmp.sock")
    sh = kernel_up("resume")
    check(sh.up(), "the PC starts again")
    check(sh.run("cat /proc/sys/kernel/random/boot_id") == boot_id and sh.run("cat /dev/shm/hibernate-test") == "still-here",
          "it wakes up from hibernation: the same start, what was in RAM is back")
    check(sh.run(f"pgrep -o -u {USER} -x Hyprland") == hypr_pid, "the desktop session is still there")
    log("resume in the journal:\n" + sh.run("journalctl -b -k --no-pager | grep -iE 'hibernat|restor|resum|image' | tail -n 12"))
    # GRUB wrote "started" to the disk while waking; the woken kernel may still hold the file as it
    # was before (ok): read what is on the disk
    check(settles("sync; echo 3 > /proc/sys/vm/drop_caches; " + env_list, "roninos_boot=ok"),
          "the wake-up counts as a good start: no failure menu next time")
    no_failed_services("nothing failed after waking up")
    time.sleep(5); qmp.shot("21-after-resume")
    stop(q, sh)

result = "PASS" if not failures else "FAIL " + "; ".join(failures)
log("RONINOS-INSTALL-TEST: " + result)
sys.exit(0 if not failures else 1)
