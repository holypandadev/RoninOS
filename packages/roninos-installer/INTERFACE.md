# roninos-installer: how the app and the backend talk

The app (a Textual text app in foot, runs as the live user) only asks questions and shows progress.
The backend (shell, runs as root through pkexec) does the work.

## 1. Disks: `/usr/lib/roninos-installer/roninos-install-probe`

Runs as the live user (no root needed), prints one JSON document on stdout, exit 0.

```json
{
  "minRoninOS": 42949672960,
  "disks": [
    {
      "path": "/dev/nvme0n1",
      "model": "Samsung 980 PRO",
      "size": 1000204886016,
      "ssd": true,
      "used": 312000000000,
      "contents": ["Windows"],
      "freeSpace": 0,
      "freeUsable": false,
      "windows": {
        "name": "Windows 11",
        "partition": "/dev/nvme0n1p3",
        "size": 999000000000,
        "minSize": 322000000000,
        "maxSize": 957000000000,
        "freeAfter": 0,
        "hibernated": false,
        "usable": true
      }
    }
  ],
  "nvidia": true,
  "nvidiaDriver": "nvidia",
  "broadcomWl": false,
  "secureBoot": true
}
```

- `broadcomWl`: a WiFi card that needs Broadcom's wl driver is present (its PCI id is in /usr/share/broadcom-sta/broadcom-sta.ids).
- `nvidia`: a graphics card made by Nvidia is present.
- `secureBoot`: the firmware has Secure Boot on. RoninOS installs only with Secure Boot off, on every PC (owner 21 Dec): its kernel and the drivers it signs on the PC don't start with it on. With it on the installer stops at one screen, the same for every PC, that says how to turn it off, with Back and a button to restart into the PC's firmware settings; there is no going past it. Each probe's answer counts: after the language, before the disk, and the disk step's own probe (the screen comes up by itself if it answers there); the install never starts with it on. `roninos-install` refuses too, before it touches anything (`FAILED Secure Boot is on. ...`).
- `nvidiaDriver`: the Nvidia driver the install puts in (roninos-install-nvidia; owner 18 Dec): in the ready-made system on the USB stick, built for its kernel already (owner 19 and 21 Dec); without that system, from the internet: `nvidia` (620, Turing and newer, PCI device id 0x1e00 on), `nvidia-legacy` (580, Maxwell to Volta, 0x1340 to 0x1dff) or "" (older cards keep nouveau). Not with Secure Boot on. When it cannot go in, what went in of it is taken out, the install goes on with the basic driver, says so on its last screen (`NOTE`) and leaves /var/lib/roninos/nvidia-pending; RoninHub's Drivers page offers the driver.
- `disks` never lists the disk the live system runs from. It may be empty (show "No disk found").
- `used`: bytes Windows uses (from `ntfsresize`), 0 when the disk has no Windows. The live system mounts nothing, so the space used by other file systems is not known.
- `contents`: what is on the disk, from its partitions' kinds (mounted or not): any of "Windows", "Linux", "encrypted data", "BitLocker", "data". EFI, Microsoft reserved and Windows recovery partitions are not counted. Empty only when the disk has no other partition; the card then says "empty".
- `tooSmall`: the disks left out for being smaller than `minRoninOS`, as `{"path", "model", "size"}`, so a PC whose only disk is too small is told so instead of "No disk found".
- `windows` is `null` unless Windows was found on that disk. `minSize`/`maxSize` bound the Windows side of the slider (bytes); the RoninOS side is `size of the Windows partition - chosen Windows size + freeAfter` (the free space right after the Windows partition, bytes), and is never below `minRoninOS`. If `hibernated` is true, "Install alongside Windows" is shown disabled with: "Windows is not fully shut down. Start Windows, turn off Fast Startup, and shut it down, then try again."
- `freeSpace`: bytes of the biggest free (unpartitioned) part of a GPT disk; 0 on an MBR disk or one with no partition table. `freeUsable`: RoninOS fits there next to what is on the disk (another Linux, data, Windows): at least `minRoninOS`, plus 1 GB when the disk has no EFI partition (RoninOS then makes its own). Never true for a disk with no partitions: "Use a whole disk" covers it. When true, the "how" step offers "Use the free space" first; nothing else on the disk changes.
- `usable`: "Install alongside Windows" is offered only when true. False and not hibernated means Windows has too little free space: "There isn't enough free space in Windows to put RoninOS next to it." (only "Use a whole disk" is offered).
- The model name is shown as given; disk kind: "Fast SSD" when `ssd`, else "Hard disk"; then the device name (`nvme0n1`), so two disks of the same model can be told apart; then "has …" from `contents`, or "empty".

`roninos-install-probe --keyboard <layout> [<variant>]` switches the live desktop's keyboard to that XKB layout (for the test field on screen 2). Exit 0 on success.

The time zone is never looked up online: it is preselected from the language chosen, and the person can change it.

## 2. Install: `pkexec /usr/lib/roninos-installer/roninos-install --config <file>`

The app writes `<file>` with mode 0600 in `$XDG_RUNTIME_DIR`, one `KEY=value` per line, values taken literally to the end of the line (no quoting, no escapes). A value must not contain a newline; the app refuses such input.

```
DISK=/dev/nvme0n1
MODE=whole                  # whole | alongside | free
WINDOWS_SIZE=480000000000   # bytes, only with MODE=alongside
USERNAME=maria
PASSWORD=the password as typed
HOSTNAME=maria-pc
LOCALE=es_ES.UTF-8
KEYBOARD_LAYOUT=es
KEYBOARD_VARIANT=
TIMEZONE=Europe/Madrid
```

The backend deletes the file as soon as it has read it.

Standard output, one line per event:

```
PROGRESS 12 Preparing the disk
PROGRESS 64 Copying the system
NOTE NVIDIA's driver could not be installed. RoninHub's Drivers page can put it in.
DONE
```
`NOTE` lines are parts that did not go in without failing the install; the app shows them on its last screen.
or, on failure, a last line
```
FAILED Plain words for the person
```
(exit code non-zero). The full log is at `/var/log/roninos-install.log`. `PROGRESS` numbers only go up, 0–100.

### The check of the USB stick

`/usr/lib/roninos-installer/roninos-install-check` reads the installed system's image (`/live/base.squashfs`, a btrfs filesystem whatever its name says) and, on a PC with an Nvidia card, what its driver adds (`/roninos/<nvidia|nvidia-legacy>.sfs`, `.gone` and `.initrd`), all on the stick, made by `live/installed-system.sh`, and checks them against the stick's `/b3sum.txt` (BLAKE3 sums, made by `0600-installed-system.hook.binary`). The app starts it in the background when it opens (`roninos-install-check.service`, through sudo); the backend runs it too, before it changes any disk: it waits for one already running and does not read again what that one found good. While it waits, the app gets `PROGRESS <n> Checking the USB stick`. A damaged stick ends with `FAILED The USB stick is damaged: ...` and no disk changed. With clear room in memory the files stay in it, and the copy reads them from there. It does not read while `/run/user/<uid>/roninos-installer/quiet` is less than 20 seconds old: the installer leaves that file when it closes to open again with another keyboard, and removes it once open; its session leaves it when the desktop opens.

## 3. Rules the app enforces before step 5

- Username: `^[a-z_][a-z0-9_-]{0,31}$`, not `root`, `ronin`, or any name in `/etc/passwd` or `/etc/group` (the install checks both again before it touches a disk).
- Password: any, not empty, no line break; under 12 characters the app recommends a longer one (owner 18 Dec); confirm must match.
- Computer name: `^[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?$`; suggested as `<username>-pc` until the person edits it.
- Restart at the end: `systemctl --no-wall reboot`.
