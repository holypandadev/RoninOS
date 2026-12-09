# RoninHub: install downloaded files — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Double-clicking a downloaded `.deb`, `.flatpak`, `.flatpakref` or AppImage opens RoninHub on a page for that file, where the user installs it (or adds it to their apps), then opens it and later removes it from Library.

**Architecture:** File inspection runs in the app, unprivileged, on a worker thread (`dpkg-deb`, `apt-get -s`, libflatpak, `unsquashfs`); nothing from the file is ever executed. Only a `.deb` needs root: the helper gets one new method, `InstallFile(path)`, behind its own polkit action that asks for the admin password. Flatpak files go into the user's own Flatpak installation and AppImages into `~/Applications`, so neither needs root or a password.

**Tech Stack:** as milestone 1 (C++20, Qt 6.8, libflatpak, polkit-qt6), plus `squashfs-tools` (`unsquashfs`) and `libfuse2t64`.

**Spec:** `docs/roninhub/2026-12-08-roninhub-concept.md` §5.6 (added with this plan) and the owner's decisions of 2026-12-09.

## Global Constraints

- English, plain words; never "Flathub".
- **Downloaded .deb:** asks for the admin password every time a fresh authorisation is needed. The polkit action is `org.roninos.hub.install-file`, with `auth_admin_keep`. The `50-roninhub.rules` rule must not say YES to it. RoninHub's other actions stay password-free.
- **Helper input:** `InstallFile(s path)`.
  - The helper opens the path once with `O_NOFOLLOW`. It must be a regular file, owned by the caller or readable by everyone, and at most 2 GiB.
  - It copies the file through that same descriptor into `/var/lib/roninhub/spool` (root-only, mode 0700). Every check and the install use only the copy.
  - The copy must be a valid .deb with a valid package name and an architecture dpkg accepts ("all", the native architecture, or a foreign one dpkg has). It must not be a protected or important installed package.
  - Install command: `apt-get -y install --no-remove -- <spool copy>`. No other arguments ever.
  - Installed package names are recorded in `/var/lib/roninhub/files/<name>`. `RemoveDeb` accepts those names as well as catalogue apps.
- **Flatpak files** go into the per-user installation (`flatpak --user`), with no password. A new app source is added for this user only, never system-wide.
- **AppImages:**
  - The file moves to `~/Applications`, created if missing. A copy plus delete is used when the file is on another filesystem. The file is made executable.
  - The launcher is `~/.local/share/applications/roninhub-appimage-<slug>.desktop` and the icon is `~/.local/share/roninhub/appimages/<slug>.<png|svg>`.
  - Metadata is read with `unsquashfs -o <offset>` into a private temp dir. The AppImage is never executed.
- **Warnings, in this exact wording:**
  - Every file: "This app doesn't come from RoninOS. Only install apps from sites you trust."
  - A new source: "It also adds its own app source, so it will get updates from there."
  - AppImage: "AppImages aren't sandboxed: it can read and change all your files."
  - .deb: "Installing it asks for your password."
- **Package:**
  - `Depends` adds `libfuse2t64` and `squashfs-tools`.
  - `org.roninos.Hub.desktop` has `Exec=roninhub %f` and `MimeType=application/vnd.debian.binary-package;application/vnd.flatpak;application/vnd.flatpak.ref;application/vnd.appimage;application/x-iso9660-appimage;`.
- Tests, builds and commits are the same as milestone 1. Every heavy command goes through pclock.

## Review Focus

1. **A file that changes after the user picks it:** a symlink or a swapped file. The helper checks and installs only its own copy. Covered by the bats test "a symlink is refused".
2. **A .deb that claims to be part of RoninOS** (for example `bash` or `roninos-desktop`): refused with "This file would replace part of RoninOS." Covered by tst_helperrules `file_that_replaces_the_system_is_refused`.
3. **A .deb whose dependencies can't be met:** the page says what is missing and offers no Install. Covered by the bats file-info case and tst_localfile parse cases.
4. **Odd AppImage names or Exec lines** (spaces, quotes, `%`, `$`): the launcher stays valid and points only at the AppImage. Covered by tst_localfile `launcher_quotes_and_field_codes` and by `desktop-file-validate` in bats.
5. **No network while installing** a .deb that needs downloads, or a .flatpakref: a plain message, never a raw error. Covered by bats offline cases.

---

### Task 1: File inspection (pure parts)
**Files:** `src/core/localfile.{h,cpp}`, `tests/tst_localfile.cpp`.
**Produces:**
- `FileKind detectKind(path)`. Deb is `!<arch>\ndebian-binary`; flatpakref is a keyfile with `[Flatpak Ref]`; AppImage is ELF plus `AI\x02` at offset 8 (type 1: `AI\x01`, refused as too old); flatpak bundle is decided by extension `.flatpak` plus libflatpak.
- `QHash<QString,QString> parseControl(text)`.
- `bool addsAptSource(dataPaths, scripts)`.
- `QStringList simulatedInstalls(sim, self)` and `QString missingFromSimulation(sim)`.
- `QStringList plainPermissions(metadataKeyfile)`.
- `qint64 elfEnd(header bytes)`.
- `QString appImageSlug(fileName)`.
- `QString makeLauncher(embeddedDesktop, appImagePath, iconPath, slug)`.
- `QString quoteExecArg(arg)`.

**Tests (RED first):**
- `detects_each_kind`
- `apt_source_from_list_file_or_script`
- `simulation_lists_what_gets_pulled_in`
- `missing_dependency_is_named`
- `permissions_in_plain_words` (network, x11, home, `host:ro`, devices=all, talk-name `org.freedesktop.Flatpak`)
- `elf_end_finds_the_squashfs`
- `launcher_quotes_and_field_codes`
- `launcher_has_no_mime_types`
- `slug_is_safe`

### Task 2: Helper `InstallFile`
**Files:** `src/helper/rules.{h,cpp}`, `service.{h,cpp}`, `data/polkit/*`, `tests/tst_helperrules.cpp`, `tests/roninhub.bats`, `tests/fixtures/polkit-rule-test.js`, fixtures `tests/fixtures/thirdparty-deb`.

**Produces:**
- `FileVerdict checkDebFile(fields, archs, protectedNames, important)`.
- `CallerFileVerdict checkCallerFile(mode, ownerUid, callerUid, size)`.
- D-Bus `InstallFile(s) -> s`.
- `RemoveDeb` accepts recorded file packages.

**Tests:**
- tst_helperrules:
  - `wrong_architecture_is_refused`
  - `file_that_replaces_the_system_is_refused`
  - `bad_name_is_refused`
  - `foreign_file_not_readable_by_everyone_is_refused`
- bats:
  - "a downloaded .deb installs through the helper with its dependencies and is removed"
  - "files that are not packages, links and other architectures are refused"
  - "a downloaded .deb needs the admin password"
  - "a downloaded .deb that needs downloads fails plainly offline"
- The polkit rule test gets the case `admin-install-file none`.

### Task 3: Client side: HelperClient, Flatpak files, AppImages, Hub, CLI
**Files:** `helperclient.*`, `backends.h`, `flatpakbackend.*`, `src/core/appimages.{h,cpp}`, `hub.*`, `cli.cpp`, `main.cpp`, `tests/fakes.h`, `tests/tst_hub.cpp`, bats.

**Produces:**
- `IDebs::installFile(path, name)` and `IDebs::installedFromFiles()`.
- `IFlatpak::installBundle(path, name)` and `IFlatpak::installRef(path, name)`.
- The user installation appears in `installedApps()`, `updates()` and `updateAll()`.
- `remove()` finds the installation that holds the ref.
- `IFiles` provides `inspect`, `appImages`, `addAppImage` and `removeAppImage`.
- Hub:
  - `file` property.
  - `openFile(path)`, `installFile()` and `openInstalledFile()`.
  - Library rows: kind `appimage`, plus debs installed from files.
- CLI:
  - `file-info <path>` and `install-file <path>`.
  - `installed` lists AppImages and file debs.
  - `remove <id> appimage`.
- `roninhub <path>` opens the file page.

**Tests:**
- tst_hub:
  - `opening_a_deb_shows_its_page`
  - `installing_each_kind_uses_its_backend`
  - `library_lists_appimages_and_file_debs`
  - `bad_file_cannot_be_installed`
- bats:
  - "a Flatpak bundle shows its permissions, installs for the user and is removed"
  - "a .flatpakref from a new source warns, installs and is removed"
  - "a .flatpakref fails plainly offline"
  - "an AppImage is added to my apps without running it and removed"
  - "a file that is not an AppImage is refused plainly"

### Task 4: File page (QML) and MIME plumbing
**Files:** `qml/FilePage.qml`, `Main.qml`, `qml/CMakeLists.txt`, `data/org.roninos.Hub.desktop`, `debian/control`, `tests/tst_ui.cpp`.

**Tests:**
- tst_ui:
  - `file_page_shows_warnings_and_password_note`
  - `file_page_shows_permissions`
  - `bad_file_page_has_no_install`
- bats:
  - The desktop file lists the 5 MIME types.
  - `Exec` has `%f`.
  - `Depends` has `libfuse2t64` and `squashfs-tools`.

**Screenshots:** file pages for a .deb, a .flatpakref and an AppImage.

### Task 5: Full suites, fresh review, one fix pass, commit, report

---

## Part 2: updates for apps installed from files (owner decision 2026-12-09, later the same day)

**Choices this part makes:**
- **AppImage updates** use a small zsync client inside RoninHub (`src/core/zsync.cpp`, about 150 lines on Qt Network). trixie has no zsync2 and no zsync library. Its `zsync` 0.6.2 tool can't fetch over HTTPS, and AppImage updates are published over HTTPS (GitHub releases).
  - The client reads the `.zsync` control file, which holds the block size, `Hash-Lengths`, the per-block weak sum and MD4 prefix, the length and the SHA-1.
  - It finds the blocks the installed file already has with zsync's rolling sum. With `seq_matches` 2 it needs two blocks in a row, as zsync does. It confirms each block with MD4 and downloads only the missing ranges with HTTP `Range` requests.
  - The assembled file must match the control file's SHA-1 and length. If it doesn't, the whole file is downloaded once and checked again. If that fails too, the update fails and the old file is untouched.
  - The new file is written next to the old one in `~/Applications` (hidden `.name.part`), checked, and its launcher and icon are re-read from it. Only then does it replace the old one with `rename()`, so the old file stays until the new one is in place.
  - Checking for an update compares the control file's SHA-1 with the installed file's.
- **Update information** is read from the AppImage's `.upd_info` ELF section by parsing the section headers. The AppImage is never run.
  - Supported forms: `zsync|<url>` and `gh-releases-zsync|<owner>|<repo>|<tag or latest>|<file glob>`.
  - For the GitHub form, the GitHub releases API is asked for the asset URL.
  - `pling-v1-zsync` is not supported: Pling has no stable public API to ask. Those apps get the "Updates from the developer's website" mark.
- **External .deb sources:**
  - The helper snapshots `/etc/apt/sources.list.d` before and after it installs a downloaded .deb, and records the new source files in `/var/lib/roninhub/files/<package>`, one path per line. A package's own `.list` file counts too.
  - With a source, the package's updates come through `apt-get update`/`full-upgrade` like the rest. Updates lists them as their own rows ("<app> · from its own source · installs at restart") inside the staged batch.
  - Without a source, Library says "Updates from the developer's website".
- **App sources list** (Library → App sources):
  - It lists every `.list`/`.sources` file in `/etc/apt/sources.list.d` that is not RoninOS's or Debian's, with a name (the package it came with, else the file name) and its URL.
  - Remove goes through the helper as `RemoveSource(path)`, under polkit `org.roninos.hub.install-file`, so it asks for the password.
  - The path must be a direct child of `sources.list.d` and in that list. Its `signed-by` keyring is deleted too when no package owns it and it lives in `/etc/apt/keyrings`, `/usr/share/keyrings` or `/etc/apt/trusted.gpg.d`.
- **A broken source never blocks the system update:**
  - `Refresh` runs `apt-get update` and reads every failed source from its output: unreachable, bad or missing signature. It counts as a success when only external sources failed. Failures go to `/var/lib/roninhub/skipped` as `<source file>\t<reason>`.
  - `ListUpgrades` and `DownloadUpgrades` run with `-o Dir::Etc::SourceParts=/var/lib/roninhub/sources-ok.d`, which holds links to every source except the skipped ones.
  - apt keeps back an update it can't install with the rest. When a kept-back package came from a downloaded file, its source is recorded with the reason "its updates conflict with the rest of the system".
  - If the simulated `full-upgrade` fails outright, the external sources are dropped one at a time until it works, with the same reason.
  - The restart step of milestone 2 must install with the same `sources-ok.d`.
  - Updates shows one plain line per skipped source.
- **Flatpak files:**
  - A `.flatpakref`'s remote and a bundle that carries its origin URL update like store Flatpaks.
  - An installed user Flatpak whose remote has no URL gets the "Updates from the developer's website" mark.
- **Locale (bug from the ISO round):** the program sets `LC_CTYPE` (or `LC_ALL`) to `C.UTF-8` before Qt starts when the codeset is not UTF-8. bats compares `$stderr` and `$output` separately (`run --separate-stderr`).

### Task 5: Locale
- bats: "the CLI prints only its own message when the locale is not UTF-8".

### Task 6: External .deb sources and updates
- tst_helperrules: `new_sources_are_found`.
- tst_hub: `external_deb_updates_have_their_own_rows`, `debs_without_a_source_update_from_the_website`.
- bats: "a downloaded .deb's own source is recorded and its updates are staged with the system".

### Task 7: Flatpak files that can't update
- tst_hub: `flatpak_without_a_source_updates_from_the_website`.

### Task 8: AppImage updates
- tst_localfile: `update_info_is_read_from_the_elf_section`, `update_info_forms`, `zsync_header_is_read`.
- bats: "an AppImage with update information is updated with zsync and verified".
- bats: "an AppImage update with a bad checksum keeps the old file".

### Task 8b: zsync client
- tst_zsync: `rsum_is_zsyncs_weak_checksum`, `control_file_is_parsed`, `unchanged_blocks_come_from_the_old_file_even_when_moved` (single blocks and pairs), `nothing_in_common_means_everything_is_downloaded`.

### Task 9: App sources list
- tst_helperrules: `sources_list_parsing`, `only_external_sources_are_listed`.
- bats: "external sources are listed and removing one asks for the password".
- tst_ui: `library_lists_app_sources_and_removes_one`, `no_sources_filter_without_sources`, `updates_page_says_which_sources_were_skipped`.
- Library gets an "App sources" filter next to All / Apps / Add-ons, shown only when there are any.

### Task 10: Broken sources are skipped
- tst_helperrules: `failed_sources_from_apt_update_output`.
- bats: "an unreachable or badly signed source is skipped and the system update still stages".

### Task 12: App icon margin and the 3D logo (from the ISO round; owner: "Cambialos a 3D")
- `data/org.roninos.Hub.svg` was the flat R filling 98% of the canvas, so it looked bigger than Files or Terminal in the dock.
- It is now the 3D logo: `RoninOS-Logo-3D.png` from the branding session, cropped to its own outline and scaled to 512 px. It is embedded as a data: PNG, its longer side spanning the central 82% (x 9.0%–91.0%).
- In the app, `qml/components/Logo.qml` shows `components/logo-3d.png` (192 px, from the branding session) instead of the flat vector shape.
- bats case 1 runs `tests/fixtures/svg-artwork-box.py <icon> 0.075 0.80`. It needs at least 7.5% free on every side and the artwork spanning at least 80%.
  - It measures paths by their points and images by their frame. An embedded PNG must have no fully transparent edge row or column, or its frame would hide extra margin.
  - It fails on the old flat icon (margin 1.2%) and on the uncropped 1024×778 PNG (transparent border). It passes on the new icon.
