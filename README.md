<p align="center"><img src="branding/logos/roninos-textlogo-3d.png" alt="RoninOS" width="480"></p>

> **RoninOS is an experimental project. Nothing here is ready for daily use yet.**

RoninOS is a Linux distribution for people coming from Windows or macOS who want a system they can work on without surprises after an update, and still play recent games.

- **Base:** Debian 13 "trixie": stable underneath, with a newer kernel, built by RoninOS from kernel.org's with CachyOS's changes, and newer Mesa and firmware from Debian backports.
- **Desktop:** Hyprland with [Dux Modular Shell](https://github.com/duxlabs-dev/dux-shell) (bar, dock, launcher, notifications), Snap Assist and an Overview of open windows.
- **RoninHub:** one app for software (Flathub), drivers, updates, the desktop's look and its settings.
- **Graphics drivers:** AMD and Intel work out of the box. The installer puts in the right Nvidia driver for the card: the newest open driver (from the USB stick, no internet needed), or the 580 branch for older cards (from the internet). RoninHub's Drivers page installs it later if it could not, and switches between the two.
- **Ready to use:** codecs, gaming support (Wine, MangoHud, 32-bit graphics, controllers) and developer tools (Rust, Python, Node.js, Go) are set up, so apps work on the first launch.
- **Tested updates:** a daily check builds and tests RoninOS with each new Mesa, firmware or Nvidia driver before anyone receives it. System updates will install on restart, so a power cut cannot leave the system half-updated (work in progress).
- **No terminal needed** for everyday tasks (work in progress).

## What a PC needs

- A 64-bit (x86-64) PC that starts in **UEFI** mode, as nearly every PC made since 2012 does. The USB stick does not start in the old BIOS ("Legacy" or "CSM") mode: if the PC's settings have it, turn UEFI on.
- **43 GB** of disk: a whole disk, or free room next to Windows (the installer can make it by shrinking Windows).
- **Secure Boot off:** RoninOS installs and starts only with it off. If it is on, the USB stick's menu says how to turn it off.

## Known limits

- No input method for Chinese, Japanese or Korean yet: those keyboards type Latin letters, so installing works, but writing in those languages does not. It will come from RoninHub.
- No screen reader yet.

## Repository layout

| Path | What it is |
|---|---|
| `packages/` | Debian packaging for everything RoninOS adds on top of Debian |
| `live/` | live-build configuration for the ISO |
| `tools/` | build, publish and check scripts |
| `tests/` | automated tests, including a VM boot test |

## Status

Under active development. There is no installable release yet.

## License

GPL-3.0, see [LICENSE](LICENSE). Packaged third-party software keeps its own license.
