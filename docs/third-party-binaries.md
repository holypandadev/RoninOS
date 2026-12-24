# Programs RoninOS ships as someone else built them

Most of RoninOS comes from Debian, or is built here from source. A few programs are shipped as their own
authors built them: a ready-made binary or `.deb`. This page says which ones, why, and the rules every one
of them follows. `tests/third-party.bats` checks the rules that a machine can check.

## The rules

1. **Only from the authors' own release page**, over https: their GitHub (or Codeberg) releases, or their
   own download site. Never a mirror, a third-party build or a random upload.
2. **Pinned**: an exact version and the sha256 of every file, in `versions.toml`. The build stops if a file
   ever changes, so a release replaced upstream can't slip in.
3. **Licence known**: the licence must allow redistribution. When it is copyleft, the source code of the
   exact version is published next to the packages (`tools/publish-sources.sh`, the `sources` release).
4. **Prebuilt only when needed**: when Debian has the program in a recent enough version, or it builds here
   without trouble, that is used instead. Each prebuilt program says why below.
5. **Updates go through the daily check** (`tools/watch/upstream.py`), never by hand:
   - apps and tools (`MOVE` there) move to a new version on their own, so security fixes reach people
     fast. Before it moves, each new file must match the sha256 its authors publish in the release's
     checksums file; a mismatch holds it back and is reported. A release without one is checked only
     against GitHub's digest of the file, which catches a broken download and nothing else: whoever
     can replace a release's files can replace its checksums too. The new version is published only if every test passes: packages, the ISO started in a
     VM, and the installed system;
   - the desktop itself and what it is made of (`REPORT` there: the shell, its login screen, matugen,
     Decibels) are only reported; a person updates them after trying them.
6. **A new prebuilt program, or a reported update, is reviewed** before it is merged:
   - the release is the authors' own (same account, same signing as their earlier releases);
   - its release notes, for security fixes and for changes in what it collects or sends;
   - the checksum against the one the authors publish, when they publish one;
   - the full CI passes.
7. **New ones are added to this page** in the same change that pins them, in one of the two lists below.

## Prebuilt programs

| Pinned as | What it is | Why prebuilt |
|---|---|---|
| `files.dms` | Dux Modular Shell (`dms`) and its helpers `dsearch`, `dgop` | Go programs released together with the shell's QML; the versions must match |
| `files.dms-greeter` | the login screen | one binary with its UI inside, released with the shell |
| `files.matugen` | colour scheme generator | the shell needs the version it was made for |
| `files.zed` | Zed editor | a very large Rust build |
| `mirror.peazip` | PeaZip archive manager | its Qt6 build needs a Free Pascal/Lazarus toolchain |
| `pkg.uv` | uv, Python package manager (developer tools) | releases every few days; Debian 13 lags far behind or has none |
| `pkg.fnm` | fnm, Node.js version manager (developer tools) | same |
| `pkg.roninos-go` | the Go toolchain (developer tools) | same |

Broadcom's wl WiFi driver (`deb.broadcom-sta`) is Debian's non-free `broadcom-sta`, rebuilt here: its
core is an object file Broadcom built, linked into a module for our kernel on the PC itself (DKMS). It
loads only on PCs with one of the older Broadcom cards that no free driver handles.

The Nvidia driver comes from NVIDIA's own apt repository, signed by NVIDIA, with its versions pinned in
`packages/roninos-nvidia*/mirror.list`. One package of the 620 driver is changed: the source of its open
kernel modules (`files.nvidia-kernel-open-dkms`, MIT or GPL-2), with the patches in `packages/nvidia-kernel-open-dkms/patches`. The rest of
that package is NVIDIA's, and its version ends in `+roninos`.

The kernel modules of both Nvidia drivers, of Broadcom's Wi-Fi, of xone and xpadneo (Xbox controllers) and
of v4l2loopback (the virtual camera) are built here for RoninOS's two latest kernels (`packages/roninos-modules`, `files.roninos-modules`), from
the same `-dkms` packages RoninOS ships, so no PC compiles them. Two of them contain a binary part of the
driver's maker that nobody else can build: Nvidia 580's and Broadcom's. On another kernel, DKMS builds them
on the PC, as before.

Firefox, the web browser, and its language packs come from Mozilla's own apt repository
(`[mirrorset.firefox]`, `mirror/firefox.list`, written by `tools/firefox/make-list.sh`): its index must be
signed with Mozilla's key kept in `tools/firefox/mozilla-repo.gpg`, and each package's sha256 comes from
that signed index. The daily check moves it to each new Firefox release, like the apps above, and its
source code is published next to the packages. Helium, the browser before it, is no longer shipped.

The Xbox Wireless Adapter's firmware is Microsoft's, and Microsoft's terms of use do not let RoninOS copy
it, so no package or ISO carries it. roninos-xone downloads it on the PC the first time an adapter is
plugged in, from Microsoft's Windows Update servers, and installs it only if the .cab and the file inside
match the sha256 pinned in `packages/roninos-xone/files/firmware.list` (the files xone's own
`install/firmware.sh` pins). Its driver, xone, is Debian's `xone-dkms` rebuilt here (`deb.xone-dkms`).

## Built here from source

`files.roninos-themes`, `pkg.python3-textual-image`, `pkg.adw-gtk3`, `pkg.game-devices-udev`,
`pkg.darkly`, `pkg.decibels`, `pkg.dux-qt-runtime` (the Qt runtime `dms` and `dms-greeter` load; it
uses private Qt APIs, so it is rebuilt here against Debian's Qt rather than taken prebuilt), and the
Debian packages rebuilt from newer Debian sources (`deb.*`).
