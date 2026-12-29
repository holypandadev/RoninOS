<p align="center"><img src="branding/logos/roninos-textlogo-3d.png" alt="RoninOS" width="480"></p>

> **RoninOS is an experimental project. Nothing here is ready for daily use yet.**

RoninOS is a Linux distribution for people coming from Windows or macOS who want a system they can work on without surprises after an update, and still play recent games.

- **Base:** Debian 13 "trixie": stable underneath, with a newer kernel, built by RoninOS from kernel.org's with CachyOS's changes, and newer Mesa and firmware from Debian backports.
- **Desktop:** Hyprland with [Dux Modular Shell](https://github.com/duxlabs-dev/dux-shell) (bar, dock, launcher, notifications), Snap Assist and an Overview of open windows.
- **RoninHub:** one app for software (Flathub), drivers, updates, the desktop's look and its settings.
- **Updates that can be undone:** system updates are downloaded first and installed on restart, before the desktop starts. The system takes a snapshot of itself before each one, and the boot menu can start RoninOS as it was before. Personal files are never part of a snapshot.
- **Graphics drivers:** AMD and Intel work out of the box. The installer puts in the right Nvidia driver for the card: the newest open driver, or the 580 branch for older cards, both from the USB stick (no internet needed). RoninHub's Drivers page installs it later if it could not, and switches between the two.
- **Ready to use:** the Firefox browser, codecs, gaming support (Wine, MangoHud, 32-bit graphics, controllers, the Xbox Wireless Adapter), driverless printing and developer tools (the Zed editor, Rust, Python, Node.js, Go) are set up, so apps work on the first launch.
- **Tested before anyone receives it:** a daily check looks for new versions of Mesa, the firmware, the Nvidia drivers and Firefox. It builds and tests RoninOS with them, and publishes them only if every test passes.
- **No terminal needed** for everyday tasks (work in progress).

## What a PC needs

- A 64-bit (x86-64) PC that starts in **UEFI** mode, as nearly every PC made since 2012 does. The USB stick does not start in the old BIOS ("Legacy" or "CSM") mode: if the PC's settings have it, turn UEFI on.
- **43 GB** of disk: a whole disk, or free room next to Windows (the installer can make it by shrinking Windows).
- **Secure Boot off:** RoninOS installs and starts only with it off. If it is on, the USB stick's menu says how to turn it off.

## Known limits

- Japanese comes ready to write in (Ctrl+Shift+Space): by itself with RoninOS in Japanese, or from **Japanese Keyboard** in the app menu. Chinese and Korean need one more package (`fcitx5-chinese-addons`, `fcitx5-hangul`), and the installer itself types only Latin letters.
- No screen reader yet.

## Repository layout

| Path | What it is |
|---|---|
| `packages/` | Debian packaging for everything RoninOS adds on top of Debian |
| `kernel/` | the RoninOS kernel: its sources, pinned, and its settings |
| `mirror/` | lists of the Debian backports and Firefox packages RoninOS serves, each with its checksum |
| `versions.toml` | the version and checksum of the upstream files the packages are built from |
| `live/` | live-build configuration for the ISO |
| `branding/` | the logos |
| `tools/` | build, publish and check scripts |
| `tests/` | automated tests, including installs in virtual machines |
| `docs/` | notes on the design and on [software shipped as its maker built it](docs/third-party-binaries.md) |

## Status

Under active development. There is no installable release yet.

## License

GPL-3.0, see [LICENSE](LICENSE). Packaged third-party software keeps its own license.
