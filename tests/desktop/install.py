"""install.py <iso> <folder>: installs RoninOS on a blank disk with the installer, by keyboard, in Spanish.
Leaves disk.qcow2 and vars.fd (the firmware's variables) in the folder."""
import json
import os
import re
import shutil
import socket
import subprocess
import sys
import time

from PIL import Image

import common

ISO, OUT = sys.argv[1], os.path.abspath(sys.argv[2])
os.makedirs(OUT, exist_ok=True)
LIB = {"socket": socket, "time": time, "re": re, "os": os, "json": json, "LOG": open(f"{OUT}/install-console.log", "w"), "OUT": OUT}
common._take(LIB)


def say(text):
    print(time.strftime("%H:%M:%S"), text, flush=True)


def run(*command):
    return subprocess.run(command, check=True, capture_output=True, text=True).stdout


def shot(name):
    path = f"{OUT}/install-{name}.png"
    answer = qmp.cmd("screendump", filename=path, format="png")
    if "error" in answer:
        sys.exit(f"no screenshot: {answer}")
    return path


def stop(why):
    shot("stopped")
    say(f"STOPPED  {why}")
    sys.exit(3)


def step():
    """The installer's step: which of the seven dots at the top is lit; 0 when they are not there."""
    screen = Image.open(shot("now")).convert("RGB")
    if screen.size != (1280, 800):
        return 0
    lit = [i + 1 for i in range(7) if (p := screen.getpixel((575 + 20 * i, 167)))[0] > 200 and p[1] < 70]
    return lit[0] if len(lit) == 1 else 0


def wait_step(number, what, t=90):
    end = time.time() + t
    while step() != number:
        if time.time() > end:
            stop(f"the installer did not reach step {number} ({what})")
        time.sleep(0.1)
    say(f"step {number}: {what}")
    time.sleep(3)


def press(*keys):
    for k in keys:
        qmp.key(k)
        time.sleep(0.12)


run("qemu-img", "create", "-q", "-f", "qcow2", f"{OUT}/disk.qcow2", "120G")
shutil.copy(f"{common.OVMF}/OVMF_VARS_4M.fd", f"{OUT}/vars.fd")
kernel = re.search(r"'(/live/vmlinuz-[^']+)'", run("xorriso", "-indev", ISO, "-find", "/live", "-name", "vmlinuz-*")).group(1)
run("xorriso", "-osirrox", "on", "-indev", ISO, "-extract", kernel, f"{OUT}/vmlinuz",
    "-extract", kernel.replace("vmlinuz", "initrd.img"), f"{OUT}/initrd")
# The SMM build of the firmware: the plain one cannot write the boot entry the install leaves
vm = subprocess.Popen(
    ["qemu-system-x86_64", "-enable-kvm", "-cpu", "host", "-machine", "q35,smm=on",
     "-global", "driver=cfi.pflash01,property=secure,value=on",
     "-drive", f"if=pflash,format=raw,unit=0,readonly=on,file={common.OVMF}/OVMF_CODE_4M.secboot.fd",
     "-drive", f"if=pflash,format=raw,unit=1,file={OUT}/vars.fd", "-m", "4096", "-smp", "4",
     "-drive", f"file={OUT}/disk.qcow2,if=none,id=target,format=qcow2,cache=unsafe,discard=unmap",
     "-device", "virtio-blk-pci,drive=target,serial=TARGET",
     "-drive", f"file={ISO},if=none,id=usb,format=raw,readonly=on", "-device", "qemu-xhci",
     "-device", "usb-storage,drive=usb,serial=USB,removable=on", "-device", "usb-tablet",
     "-display", "none", "-device", "virtio-vga", "-nic", "user,model=virtio-net-pci,restrict=on", "-no-reboot",
     "-serial", f"file:{OUT}/install-serial.log", "-serial", f"unix:{OUT}/shell.sock,server,nowait",
     "-qmp", f"unix:{OUT}/qmp.sock,server,nowait", "-kernel", f"{OUT}/vmlinuz", "-initrd", f"{OUT}/initrd",
     "-append", "boot=live components=hostname,user-setup,sudo,locales,tzdata,keyboard-configuration,policykit,ssl-cert,util-linux,login,hooks "
                "quiet loglevel=3 splash username=ronin hostname=roninos nohibernate systemd.debug_shell=ttyS1"],
    stdin=subprocess.DEVNULL, stdout=open(f"{OUT}/install-qemu.log", "w"), stderr=subprocess.STDOUT)
try:
    shell = LIB["Shell"](f"{OUT}/shell.sock")
    qmp = LIB["Qmp"](f"{OUT}/qmp.sock")
    if not shell.up():
        stop("the USB's system does not start")
    wait_step(1, "language", 180)
    press(*"spanish", "spc", *"spain")
    time.sleep(1)
    press("ret")
    wait_step(2, "keyboard")
    press("ret")
    wait_step(3, "time zone")
    press(*"madrid")
    time.sleep(1)
    press("ret")
    wait_step(4, "account")
    press(*LIB["USER"], "tab", "tab", *LIB["PASSWORD_KEYS"], "tab", *LIB["PASSWORD_KEYS"])
    time.sleep(1)
    shot("account")
    press("ret")
    wait_step(5, "summary")
    press("ret")
    wait_step(6, "disk")
    for _ in range(60):     # the list of disks waits for the probe
        time.sleep(1)
        if "IDLE" in shell.run("pgrep -f roninos-install-prob[e] >/dev/null || echo ID''LE", 10):
            break
    time.sleep(3)
    shot("disk")
    press("ret")
    wait_step(7, "confirm")
    shot("confirm")
    press("ret")
    begun, seen = time.time(), False
    while True:
        out = shell.run("pgrep -f 'roninos-instal[l] --config' >/dev/null && echo RU''N || echo ID''LE", 10)
        if "RUN" in out:
            seen = True
        elif seen and "IDLE" in out:
            break
        if time.time() - begun > (900 if seen else 60):
            stop("the installation did not end" if seen else "the installation did not start")
        time.sleep(2)
    shell.up()
    time.sleep(2)
    shot("end")
    if shell.run("grep -ac '^=== done' /var/log/roninos-install.log").strip() != "1":
        print(shell.run("tail -n 40 /var/log/roninos-install.log"))
        stop("the installation failed")
    say(f"installed in {time.time() - begun:.0f} s")
    press("ret")            # "Restart now" has the focus; with -no-reboot the VM ends there
    try:
        vm.wait(90)
    except subprocess.TimeoutExpired:
        stop("the installer did not restart the PC")
    say("restarts")
finally:
    if vm.poll() is None:
        vm.kill()
        vm.wait()
    for name in ("vmlinuz", "initrd", "install-now.png"):
        if os.path.exists(f"{OUT}/{name}"):
            os.unlink(f"{OUT}/{name}")
