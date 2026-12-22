# RoninHub: disks, and where apps install

Status: approved by the owner on 2026-12-22.

## Why

People with a second disk should be able to use it without a terminal: see it, mount it, have it ready
at every start, and send new apps there when the main disk is small.

## Not in this change

Formatting, erasing, repairing or resizing a disk; moving apps already installed; opening encrypted
disks inside RoninHub (it opens GNOME Disks, already on RoninOS).

## Approaches

1. **RoninHub's root helper writes `/etc/fstab` and systemd mounts the disk (proposed).** RoninOS
   already mounts through fstab. The helper decides what is protected, whatever the window asks for,
   and can put fstab back byte for byte. More code of our own.
2. UDisks2 for everything. Less code, but protecting RoninOS's own partitions and restoring fstab
   exactly would depend on another program.
3. Mounting at login from the user's session. Never touches the boot, but apps on the disk would not
   be ready when the desktop starts.

## Disks page (sidebar, This PC)

- One row per file system: name, free space, **Mount at start** and Mount / Unmount.
- Protected, with no controls, and refused by the helper too: every partition RoninOS uses (/, /home,
  /boot/efi, swap and the rest of fstab). EFI, recovery and Microsoft reserved partitions are not listed.
- Mount point: `/media/<label>`. Options: `nosuid,nodev`; for Windows formats, the person's own uid.
  Steam's Flatpak already has access to `/media`, so its game library can live there.
- Mount at start: one fstab line by UUID with `nofail` and `x-systemd.device-timeout=5s`, fsck pass 0.
  Turning it off removes exactly that line. Written to a new file, then renamed.
- Mounting and unmounting ask for no password from an administrator at the PC; changing what mounts at
  start, or where apps install, asks for it once and keeps it a few minutes.
- The mount works from the host's mount namespace (the helper has ProtectHome, so its own mounts would
  not be seen outside): systemd does it.

| Case | What happens |
|---|---|
| Encrypted (LUKS, BitLocker) | "Encrypted"; the button opens GNOME Disks |
| Windows hibernated or not shut down | Not mounted, never forced: start Windows, choose Restart |
| In use | Not unmounted, never forced: names the app that uses it |
| Missing | The PC starts; the row says it isn't connected; the switch can still be turned off |
| Damaged | The PC starts; the row says it can't be read and offers GNOME Disks |

## Install new apps on (Settings)

- The main disk by default. Another disk needs a Linux format (ext4, btrfs, xfs, f2fs). NTFS, exFAT and
  FAT are listed but can't be picked, with the reason.
- Choosing a disk turns on Mount at start for it.
- What goes there: apps from Discover (Flatpak), in a second system installation
  (`/etc/flatpak/installations.d`), with every runtime they need.
- What stays on the main disk: RoninOS packages (.deb), downloaded .deb and Flatpak files, AppImages,
  and each app's own data (`~/.var/app`: saves, settings, Steam's default game library).
- Changing the disk moves nothing: installed apps stay, open and update where they are.
- Disk missing: its apps leave the menu until it is back; Library says which disk they need. A new
  install stops and says to connect the disk or pick the main one. It never goes to the main disk quietly.
- Unmounting a disk that holds apps says how many first.

## Found while checking (Flatpak 1.16.6, in roninhub-dev)

- With the disk missing, `flatpak list` as root made an empty repo in the mount folder, on the main
  disk. The empty mount folder must refuse writes, and RoninHub checks the mount before an install.
- An app on the disk that shares a runtime with the main disk loses it to `uninstall --unused` there.
  So the disk carries its own runtimes.
- `roninos-session` lists two Flatpak folders for the app menu, read only at login. RoninHub links the
  disk's launchers into the person's `~/.local/share` instead: an app shows at once, with no new login.

## Tests

Written first and seen failing: disk listing and protection (real `lsblk` output), fstab add and
remove byte for byte, helper refusals, install target, missing disk, both pages. In a VM with no window: mount, unmount,
restart with the disk, restart without it, damaged disk, hibernated NTFS, one app installed on a
second disk and opened from the menu. Screenshots in dark and light.
