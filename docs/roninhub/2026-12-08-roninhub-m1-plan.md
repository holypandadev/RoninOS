# RoninHub milestone 1 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A RoninHub that runs and is tested: one store over the RoninOS repo and Flatpak apps (Discover, search, app page with the Package type choice), Library (Open/Remove), Updates (check, Update all: Flatpak live, the RoninOS batch downloaded and staged), and a small root helper whose fixed actions need no password.

**Architecture:** One C++ library (`roninhub-core`: catalogue, installed state, Flatpak backend, helper client, the `Hub` object QML talks to), a QML front end on top of it, and a separate root helper (`roninhub-helper`) started by D-Bus on demand that runs apt with fixed arguments after a polkit check. The app is a plain process that exists only while its window is open; nothing of RoninHub runs in the background in this milestone.

**Tech Stack:** C++20, Qt 6.8 (Core, Gui, Qml, Quick, QuickControls2 Basic style, DBus, Test), AppStreamQt 1.0 (`libappstreamqt-dev`), libflatpak 1.16 (`libflatpak-dev`), PolkitQt6-1 (`libpolkit-qt6-1-dev`, helper only), CMake + debhelper, bats for package tests.

**Spec:** `docs/roninhub/2026-12-08-roninhub-concept.md` (screens, flows, §8 how it talks to the system).

**Why C++/Qt (language choice):** every library RoninHub needs is packaged in trixie for C++ (Qt 6.8, libappstream with its Qt binding, libflatpak, polkit-qt6), so the package `Depends` stay at what the shlibs pull in, with no interpreter and no bindings layer. A compiled QML app (qmlcachegen) starts quickly and stays far lighter than Python/PySide6 or a web view. Rust has no packaged Qt/QML binding in trixie. Qt Widgets would save a little memory but cannot give the mockups' look without a lot of custom painting. QML also matches RoninDE (Quickshell is QML). Targets checked by a test in Task 10: under 200 MB RSS with a 3000-app catalogue, about 0% CPU when idle (no timers or polling while idle).

## Global Constraints

- Every user-facing string is English and plain ("Package type", "Flatpak", "RoninOS package (.deb)", "Newest version · can't affect the rest of your system"). The word "Flathub" never appears in the UI; where a source has to be named, the package format is named.
- Flatpak is preselected whenever an app exists in both formats. The system, drivers and RoninDE add-ons only come as .deb and offer no choice.
- No terminal and no password for RoninHub's own fixed actions: the polkit rule says YES to the `org.roninos.hub.*` actions and to Flatpak's install/update/uninstall/appstream actions, for a subject that is local, active and in the `sudo` group. Everyone else gets polkit's defaults (`auth_admin_keep` when active, `no` otherwise).
- The helper only runs `apt-get` (and `dpkg-query`) with fixed argument lists. Package names must match `^[a-z0-9][a-z0-9+.-]{0,99}$`, and a name that is not a RoninOS app or add-on in the RoninOS catalogue is refused.
- Only one helper job at a time. A second call while one runs gets the D-Bus error `org.roninos.Hub1.Error.Busy`.
- The catalogue loads only the RoninOS repo's DEP-11 data and the Flatpak remotes' AppStream data, never Debian's own (30,000+ components that the store does not offer).
- Package: `packages/roninhub`, native, built by `tools/build-package.sh`, `Rules-Requires-Root: no`, `Depends: ${shlibs:Depends}, ${misc:Depends}, qml6-module-qtquick, qml6-module-qtquick-controls, qml6-module-qtquick-layouts, qml6-module-qtquick-window, qml6-module-qtqml-workerscript, polkitd, flatpak`. Nothing else.
- Palette and type from the mockups: side `#0c0c0c`, bg `#111111`, card `#171717`, inner `#1d1d1d`, hover `#242424`, line `#262626`, line2 `#2e2e2e`, text `#f5f5f5`, muted `#a1a1a1`, meta `#8f8f8f`, accent `#e6121a`; Inter if installed, else the system sans.
- Tests and builds run inside the build container (`tools/build/run.sh`), on the shared build PC through its heavy-job lock (`pclock`, waiting up to an hour). Nothing is installed on the host. The app is never launched on the owner's desktop: screenshots come from `QT_QPA_PLATFORM=offscreen` in the container.
- Commits: author and committer `holypanda.dev <239265931+holypandadev@users.noreply.github.com>`, nothing about AI or agents, branch `lab/roninhub` (built on `lab/iso-build`), no push.

## Review Focus

1. **No catalogue yet** (first start offline, or Flatpak AppStream data never downloaded): Discover shows a plain empty state ("Can't load apps right now. Check your internet connection." with **Try again**), not a blank page or a crash. Test in Task 9 (`discover shows an empty state when the catalogue is empty`).
2. **A second action while one runs** (Install on another app, or Update all during an install): the new action waits in the app's queue and its button says "Waiting"; the helper itself refuses overlapping jobs with `Busy`. Tests in Task 7 (helper `Busy`) and Task 8 (`Hub queues a second job`).
3. **Removing an app that drags the desktop with it**: apt's simulation shows that `apt-get remove x` would also remove `roninos-desktop`, `roninde`, `roninhub`, an Essential/required/important package or a kernel, so the helper refuses with "Removing this would also remove parts of RoninOS." Tests in Task 5 (`RemovalCheck`) and Task 7 (bats).
4. **Hostile names** sent straight to the helper over D-Bus (`-o=APT::...`, `foo;rm`, `../x`, 300 characters): refused before apt runs. Tests in Task 5 and Task 7.
5. **An app installed in one format and offered in both**: the app page preselects the installed format (not Flatpak) and shows **Open**/**Remove** for it; Library shows one row per installed format. Test in Task 8 (`app installed as deb preselects deb`).

---

### Task 0: Branch (done)

`lab/roninhub` = `lab/iso-build` (4ce1c17) plus the concept commits, so `tools/build-package.sh` and the other packages are present.

### Task 1: Package skeleton that builds, installs and starts headless

**Files:**
- Create: `packages/roninhub/CMakeLists.txt`, `packages/roninhub/src/main.cpp`, `packages/roninhub/qml/Main.qml`, `packages/roninhub/debian/{changelog,control,rules,source/format}`, `packages/roninhub/data/org.roninos.Hub.desktop`, `packages/roninhub/data/org.roninos.Hub.metainfo.xml`, `packages/roninhub/data/org.roninos.Hub.svg` (RoninOS logo from `branding/logos/roninos-logo.svg`)
- Create: `packages/roninhub/tests/CMakeLists.txt`, `packages/roninhub/tests/tst_smoke.cpp`
- Create: `tests/roninhub.bats`

**Interfaces:**
- Produces: CMake targets `roninhub-core` (static lib, `src/core/`), `roninhub` (executable), `roninhub-helper` (executable, Task 7). `ctest` runs under `dh_auto_test` with `QT_QPA_PLATFORM=offscreen`. Binary flags: `--version` prints `roninhub <version>`; `--cli <cmd>` (Task 4+) runs without a window; `--screenshot <page> <file.png> [--app <id>]` (Task 9).

- [ ] **Step 1: Write the failing bats test** in `tests/roninhub.bats` (needs `DEBS`, like `tests/ours.bats`):

```bash
@test "roninhub installs with its minimal dependencies and starts headless" {
  apt-get install -y -qq "$(readlink -f "$DEBS"/roninhub_*_amd64.deb)" >/dev/null
  run roninhub --version
  [ "$status" -eq 0 ]; [[ "$output" == "roninhub "* ]]
  dpkg-deb -f "$DEBS"/roninhub_*_amd64.deb Depends | grep -qv python
  desktop-file-validate /usr/share/applications/org.roninos.Hub.desktop
  appstreamcli validate --no-net /usr/share/metainfo/org.roninos.Hub.metainfo.xml
}
```

- [ ] **Step 2: Run it and see it fail** — `tools/build/run.sh env DEBS=out/debs bats tests/roninhub.bats` → fails, no `roninhub_*.deb`.
- [ ] **Step 3: Write the package.** `debian/rules`: `dh $@ --buildsystem=cmake`, with `override_dh_auto_test: QT_QPA_PLATFORM=offscreen dh_auto_test`. `Build-Depends`: `debhelper-compat (= 13), cmake, qt6-base-dev, qt6-declarative-dev, libappstreamqt-dev, libflatpak-dev, libpolkit-qt6-1-dev, desktop-file-utils, appstream`. `tst_smoke` loads `qml/Main.qml` in a `QQmlApplicationEngine` and checks that a root window exists. Desktop file: `Name=RoninHub`, `Comment=Apps, updates and drivers`, `Exec=roninhub`, `Icon=org.roninos.Hub`, `Categories=System;PackageManager;`.
- [ ] **Step 4: Build and test** — `pclock roninhub-build tools/build-package.sh packages/roninhub --out out/debs`, then the bats command → PASS.
- [ ] **Step 5: Commit** — `Add the RoninHub package skeleton`.

### Task 2: One merged catalogue

**Files:**
- Create: `packages/roninhub/src/core/appentry.h`, `src/core/catalog.{h,cpp}`, `src/core/categories.{h,cpp}`
- Create: `packages/roninhub/tests/tst_catalog.cpp`, `tests/fixtures/catalog/flatpak/appstream.xml`, `tests/fixtures/catalog/roninos/Components-amd64.yml`

**Interfaces:**
- Produces:
  - `struct AppPackage { enum Kind { Flatpak, Deb }; Kind kind; QString ref; QString version; qint64 downloadSize; bool installed = false; };` (`ref` = Flatpak ref `app/<id>/<arch>/<branch>` plus remote in `remote`, or the deb package name)
  - `struct AppEntry { QString id, name, summary, description, developer, license, iconPath; QStringList storeCategories; bool isAddon; QList<AppPackage> packages; const AppPackage *preferred() const; };` — `preferred()` = the installed package if exactly one is installed, else the Flatpak one, else the deb.
  - `class Catalog { bool load(const QStringList &flatpakDirs, const QStringList &roninosDirs); QList<AppEntry> apps() const; QList<AppEntry> search(const QString &text) const; QList<AppEntry> inCategory(const QString &storeCategory) const; const AppEntry *find(const QString &id) const; QSet<QString> debAppPackages() const; QString error() const; };`
  - `QStringList storeCategoriesFor(const QStringList &freedesktopCategories)` with the table: Games←`Game`; Create & Design←`Graphics`; Develop←`Development`; Office & Study←`Office`, `Education`, `Science`; Chat & Social←`Chat`, `InstantMessaging`, `Email`, `VideoConference`; Music & Video←`AudioVideo`, `Audio`, `Video`; Utilities←`Utility`, `System`, `FileTools`.

Uses AppStreamQt's `AppStream::Pool` with standard locations turned off and each directory added as an extra catalogue location; Flatpak components are those with a Flatpak bundle, deb components those with a package name. Only `desktop-application` and `addon` components are kept (addons only from the RoninOS repo).

- [ ] **Step 1: Write the failing tests** (`tst_catalog.cpp`), fixtures holding: Blender as Flatpak `org.blender.Blender` (5.1) and as deb `blender` with component id `org.blender.Blender.desktop` (5.0); Krita Flatpak only; Helium deb only (id `net.imput.helium`); LocalSend deb addon; Debian-style `gimp` deb in a third directory that is never passed in.

```cpp
void merges_same_app_from_both_formats() {   // ".desktop" suffix stripped; <provides><id> also matches
  QCOMPARE(cat.find("org.blender.Blender")->packages.size(), 2);
  QCOMPARE(cat.apps().size(), 4); }
void flatpak_is_preferred_when_nothing_is_installed() {
  QCOMPARE(cat.find("org.blender.Blender")->preferred()->kind, AppPackage::Flatpak); }
void search_matches_name_summary_and_keywords_case_insensitively() {
  QCOMPARE(ids(cat.search("3d")), QStringList{"org.blender.Blender"});
  QCOMPARE(ids(cat.search("BROWSER")), QStringList{"net.imput.helium"}); }
void categories_follow_the_store_table() {
  QCOMPARE(storeCategoriesFor({"Graphics","3DGraphics"}), QStringList{"Create & Design"});
  QCOMPARE(storeCategoriesFor({"Network","Chat"}), QStringList{"Chat & Social"}); }
void deb_app_packages_lists_only_roninos_apps_and_addons() {
  QCOMPARE(cat.debAppPackages(), (QSet<QString>{"blender","helium","localsend"})); }
void empty_dirs_give_an_empty_catalogue_not_an_error() {
  Catalog c; QVERIFY(c.load({}, {})); QCOMPARE(c.apps().size(), 0); }
```

- [ ] **Step 2: Run** `ctest -R tst_catalog` in the build container → FAIL (no `Catalog`).
- [ ] **Step 3: Implement** `Catalog`, `AppEntry::preferred`, `storeCategoriesFor`.
- [ ] **Step 4: Run** → PASS.
- [ ] **Step 5: Commit** — `Merge RoninOS and Flatpak apps into one RoninHub catalogue`.

### Task 3: Where the catalogue and installed state come from

**Files:**
- Create: `src/core/sources.{h,cpp}`, `src/core/dpkgstatus.{h,cpp}`
- Create: `tests/tst_sources.cpp`, fixtures `tests/fixtures/lists/` (an `InRelease` with `Origin: RoninOS`, one with `Origin: Debian`, their `Components-amd64.yml.gz`), `tests/fixtures/dpkg/status`

**Interfaces:**
- Produces:
  - `QStringList roninosComponentFiles(const QString &aptListsDir)` — the `*Components-<arch>.yml.gz` files whose list prefix has an `InRelease`/`Release` saying `Origin: RoninOS`.
  - `QString prepareCatalogDir(const QStringList &files, const QString &cacheDir)` — a private directory (`~/.cache/roninhub/catalog`) holding symlinks to exactly those files; returns its path.
  - `QStringList flatpakAppstreamDirs(const QString &installationPath, const QString &arch)` — `<path>/appstream/<remote>/<arch>/active` that exist.
  - `QHash<QString, QString> installedDebs(const QString &statusFile)` — package → version for `Status: install ok installed`.
  - Env overrides for tests: `RONINHUB_APT_LISTS` (default `/var/lib/apt/lists`), `RONINHUB_DPKG_STATUS` (default `/var/lib/dpkg/status`), `RONINHUB_FLATPAK_INSTALLATION` (default the system installation).

- [ ] **Step 1: Failing tests**: `roninos_lists_only` (Debian's Components file not returned), `catalog_dir_holds_only_links_to_given_files`, `missing_lists_dir_gives_empty_list`, `dpkg_status_lists_installed_only` (a `deinstall ok config-files` entry is left out), `flatpak_dirs_for_each_remote`.
- [ ] **Step 2: Run** → FAIL. **Step 3: Implement.** **Step 4: Run** → PASS.
- [ ] **Step 5: Commit** — `Find RoninOS and Flatpak app data and installed debs`.

### Task 4: Flatpak backend and the hidden CLI

**Files:**
- Create: `src/core/flatpakbackend.{h,cpp}`, `src/core/job.h`, `src/cli.cpp`
- Create: `tests/fixtures/make-flatpak-repo.sh` (repo-level `tests/`), test cases in `tests/roninhub.bats`

**Interfaces:**
- Produces:
  - `class Job : public QObject { Q_OBJECT; Q_PROPERTY(int percent ...) Q_PROPERTY(QString phase ...); signals: void progress(int percent, QString phase); void finished(bool ok, QString message); public: void cancel(); }`
  - `class FlatpakBackend : public QObject { QList<AppPackage> installedApps() const; QList<AppPackage> updates() const; Job *install(const QString &ref, const QString &remote); Job *remove(const QString &ref); Job *updateAll(); Job *refreshAppstream(); }` — libflatpak (`FlatpakInstallation`, `FlatpakTransaction`) on a worker thread; the system installation, or `RONINHUB_FLATPAK_INSTALLATION=<path>` as a user installation at that path for tests. Messages in plain words ("Couldn't download Krita. Check your internet connection.").
  - CLI (`roninhub --cli ...`, `QCoreApplication`, no window): `list` (`<id>\t<name>\t<formats>`), `search <text>`, `installed` (`<id>\t<flatpak|deb>\t<version>`), `install <id> [flatpak|deb]`, `remove <id> [flatpak|deb]`, `updates`, `update-all`. Exit 0 on success, 1 with the plain message on stderr.

`make-flatpak-repo.sh <dir>` builds a local OSTree repo with a tiny runtime `org.roninos.TestPlatform` (busybox files) and app `org.roninos.TestApp` versions 1.0 and 1.1 (`flatpak build-init`, `build-finish`, `build-export`, `build-update-repo` with AppStream), the way flatpak's own test suite does.

- [ ] **Step 1: Failing bats tests** (as root in the container, `flatpak` installed there only):

```bash
@test "a Flatpak app installs, shows in the catalogue, updates and is removed" {
  tests/fixtures/make-flatpak-repo.sh "$R"                # exports TestApp 1.0
  export RONINHUB_FLATPAK_INSTALLATION=$(mktemp -d)
  flatpak --installation=... remote-add --no-gpg-verify test "$R/repo"   # via --user with FLATPAK_USER_DIR
  run roninhub --cli search "test app"; [[ "$output" == *org.roninos.TestApp* ]]
  roninhub --cli install org.roninos.TestApp
  roninhub --cli installed | grep -qP '^org.roninos.TestApp\tflatpak\t1.0'
  tests/fixtures/make-flatpak-repo.sh "$R" 1.1
  roninhub --cli updates | grep -q org.roninos.TestApp
  roninhub --cli update-all
  roninhub --cli installed | grep -qP '\t1.1$'
  roninhub --cli remove org.roninos.TestApp
  ! roninhub --cli installed | grep -q TestApp
}
@test "installing from an unreachable remote fails with a plain message" { ... [[ "$output" == *"Check your internet connection"* ]] }
```

- [ ] **Step 2: Run** → FAIL. **Step 3: Implement** `Job`, `FlatpakBackend`, CLI. **Step 4: Build (pclock) and run** → PASS.
- [ ] **Step 5: Commit** — `Install, update and remove Flatpak apps from RoninHub`.

### Task 5: Helper rules that keep apt safe

**Files:**
- Create: `src/helper/rules.{h,cpp}`, `tests/tst_helperrules.cpp`, fixtures `tests/fixtures/apt/remove-*.txt` (captured `apt-get -s remove` outputs)

**Interfaces:**
- Produces:
  - `bool validPackageName(const QString &)` — the regex in Global Constraints.
  - `struct RemovalVerdict { bool allowed; QString message; };` `RemovalVerdict checkRemoval(const QString &simulation, const QSet<QString> &protectedNames, const QSet<QString> &importantPackages)` — refuses when any `Remv` line names a protected package, an important package or `linux-image-*`. Protected: `roninos-desktop`, `roninde`, `roninhub`, `roninos-branding`, `roninos-archive-keyring`, `systemd`, `apt`, `dpkg`. Message: "Removing this would also remove parts of RoninOS."
  - `struct AptProgress { int percent; QString phase; };` `std::optional<AptProgress> parseAptStatus(const QString &line)` for `dlstatus:`/`pmstatus:` lines from `APT::Status-Fd` (download maps to 0–50, install to 50–100 for installs; download alone is 0–100 for the update batch).

- [ ] **Step 1: Failing tests**: `rejects_hostile_names` (`-o=APT::x`, `foo;rm`, `../x`, `Foo`, `""`, 300×`a`), `accepts_debian_names` (`g++`, `libqt6core6t64`, `localsend`), `refuses_removal_that_drags_the_desktop` (fixture where removing `libfoo` removes `roninos-desktop`), `refuses_kernel_and_important`, `allows_plain_app_removal`, `parses_download_and_install_status`.
- [ ] **Step 2: Run** → FAIL. **Step 3: Implement.** **Step 4: Run** → PASS.
- [ ] **Step 5: Commit** — `Add the rules RoninHub's helper checks before running apt`.

### Task 6: RoninOS repo publishes its app catalogue

**Files:**
- Modify: `tools/publish-apt.sh` (compose DEP-11 before `apt-ftparchive release`)
- Modify: `tools/build/Dockerfile` (add `appstream-compose`)
- Create: `packages/roninhub/data/apt/50roninhub-appstream` (installed to `/etc/apt/apt.conf.d/`)
- Test: `tests/apt-repo.bats` (new case), fixture deb `tests/fixtures/app-dummy/` (native package shipping `/usr/share/metainfo/org.roninos.DummyApp.metainfo.xml`, a desktop file and an icon)

**Interfaces:**
- Produces: each batch holds `Components-amd64.yml.gz` and `icons-64x64.tar.gz` next to `Packages`, listed in `Release`. Composed with `appstreamcli compose --origin=roninos --format=yaml` over the unpacked debs that ship metainfo. RoninHub's apt snippet declares a flat-repo index target (`flatMetaKey "Components-$(NATIVE_ARCHITECTURE).yml"`) so `apt-get update` downloads it into `/var/lib/apt/lists`, where Task 3 finds it.

- [ ] **Step 1: Failing test** in `tests/apt-repo.bats`: publish `app-dummy` with `APT_PUBLISH=local:$SITE`, add the batch as a `file:` source with the test key, install the roninhub deb, `apt-get update`, then `roninhub --cli search dummy` lists `org.roninos.DummyApp` with format `deb`. A batch with no metainfo still publishes (empty catalogue, no error).
- [ ] **Step 2: Run** → FAIL. **Step 3: Implement.** If apt does not fetch the file through `flatMetaKey`, the fallback (decided here, not later) is that the helper's `Refresh` copies the batch's `Components-*.yml.gz` into `/var/lib/roninhub/catalog/` after checking its SHA-256 against the signed `InRelease` that apt just verified; the test stays the same.
- [ ] **Step 4: Run** → PASS (pclock).
- [ ] **Step 5: Commit** — `Publish the RoninOS app catalogue with each package batch`.

### Task 7: The root helper on the system bus

**Files:**
- Create: `src/helper/main.cpp`, `src/helper/service.{h,cpp}`, `src/helper/aptrunner.{h,cpp}`
- Create: `data/dbus/org.roninos.Hub1.conf` (`/usr/share/dbus-1/system.d/`), `data/dbus/org.roninos.Hub1.service` (`/usr/share/dbus-1/system-services/`, `SystemdService=roninhub-helper.service`), `data/systemd/roninhub-helper.service` (`Type=dbus`, `BusName=org.roninos.Hub1`, `ExecStart=/usr/libexec/roninhub-helper`, `ProtectHome=read-only`, `PrivateTmp=yes`), `data/polkit/org.roninos.hub.policy`, `data/polkit/50-roninhub.rules`
- Test: `tests/roninhub.bats` (helper cases), `tests/fixtures/polkit-rule-test.js`

**Interfaces:**
- Produces: bus name `org.roninos.Hub1`, object `/org/roninos/Hub1`, interface `org.roninos.Hub1`:
  - `InstallDeb(s name) -> s job` — action `org.roninos.hub.install`; name must be valid and in `Catalog::debAppPackages()` (loaded from the RoninOS lists).
  - `RemoveDeb(s name) -> s job` — `org.roninos.hub.remove`; installed, valid, and `checkRemoval` allows it.
  - `Refresh() -> s job` — `org.roninos.hub.refresh`: `apt-get update`.
  - `ListUpgrades() -> a(sssx)` — no action needed (read only): name, from, to, download bytes, from `apt-get -s full-upgrade` plus `apt-cache show`.
  - `DownloadUpgrades() -> s job` — `org.roninos.hub.update`: `apt-get -d -y full-upgrade`, then writes `/var/lib/roninhub/staged` (the batch's package list). Milestone 2 installs it at restart.
  - signals `Progress(s job, i percent, s phase)`, `Finished(s job, b ok, s message)`.
  - Errors: `org.roninos.Hub1.Error.NotAllowed`, `.Busy`, `.InvalidName`, `.NotAnApp`, `.WouldRemoveSystem`.
  - The caller is authorized when its uid is 0, or when polkit (`PolkitQt1::Authority::checkAuthorizationSync` on the caller's bus name, interaction allowed) says yes. apt runs with `DEBIAN_FRONTEND=noninteractive`, `-o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold`, `-o APT::Status-Fd=3`. The helper exits after 60 s without a job.
  - Policy defaults for every action: `allow_any no`, `allow_inactive no`, `allow_active auth_admin_keep`. The rule returns `polkit.Result.YES` for `org.roninos.hub.*` and `org.freedesktop.Flatpak.{app-install,runtime-install,app-update,runtime-update,app-uninstall,runtime-uninstall,appstream-update,metadata-update}` when `subject.local && subject.active && subject.isInGroup("sudo")`, and returns nothing otherwise.

- [ ] **Step 1: Failing bats tests** (container starts `dbus-daemon --system` and `polkitd`; local apt repo from Task 6 with `app-dummy`):
  - `root can install and remove a RoninOS app through the helper` (`busctl call org.roninos.Hub1 /org/roninos/Hub1 org.roninos.Hub1 InstallDeb s app-dummy`, wait for `Finished` true, `dpkg -s app-dummy`, then `RemoveDeb`).
  - `a non-root caller without an active session is refused` (`runuser -u tester -- busctl call ...` → `NotAllowed`, nothing installed).
  - `names that are not RoninOS apps are refused` (`coreutils` → `NotAnApp`; `-o=APT::x` → `InvalidName`).
  - `removing a package the desktop needs is refused` (fixture `roninos-desktop` depending on `app-dummy` → `WouldRemoveSystem`).
  - `a second job while one runs gets Busy`.
  - `download upgrades stages the batch without installing it` (publish `app-dummy` 1.1, `Refresh`, `ListUpgrades` shows 1.0→1.1, `DownloadUpgrades`, `/var/lib/roninhub/staged` lists it, `dpkg -s` still says 1.0).
  - `the polkit rule allows active local admins only` (node runs `50-roninhub.rules` against a stub `polkit` object: YES for an active local sudo member on `org.roninos.hub.install` and `org.freedesktop.Flatpak.app-install`; nothing for inactive, remote, non-sudo, or `org.freedesktop.login1.reboot`). `nodejs` only inside the test container.
  - `policy and bus files validate` (`xmllint` on the policy and bus conf).
- [ ] **Step 2: Run** → FAIL. **Step 3: Implement.** **Step 4: Build (pclock), run** → PASS.
- [ ] **Step 5: Commit** — `Add RoninHub's root helper with fixed apt actions`.

### Task 8: The Hub object the UI talks to

**Files:**
- Create: `src/core/helperclient.{h,cpp}`, `src/core/hub.{h,cpp}`, `src/core/applistmodel.{h,cpp}`, `src/core/backends.h` (interfaces)
- Test: `tests/tst_hub.cpp` with fake backends

**Interfaces:**
- Consumes: `Catalog`, `FlatpakBackend`, `installedDebs`, helper D-Bus API.
- Produces:
  - `class IFlatpak` / `class IDebs` (abstract, so `Hub` is testable with fakes); `HelperClient : IDebs` over QtDBus.
  - `class Hub : public QObject` (`QML_ELEMENT QML_SINGLETON`): properties `AppListModel *discover`, `AppListModel *searchResults`, `AppListModel *library`, `AppListModel *updates`, `int updateCount`, `QString state` (`loading|ready|empty|error`), `QString message`; invokables `void load()`, `void search(QString)`, `void showCategory(QString)`, `QVariantMap app(QString id)` (keys `id name summary description developer license icon categories packages[] preferredKind installedKind featured`), `void install(QString id, QString kind)`, `void remove(QString id, QString kind)`, `void open(QString id)`, `void checkUpdates()`, `void updateAll()`; signal `jobChanged(QString id, int percent, QString phase, QString status)` with status `waiting|running|done|failed`.
  - `AppListModel` roles: `appId name summary icon installed kinds percent status`.
  - Featured list from `/usr/share/roninhub/featured.json` (ids in order; unknown ids skipped): Steam, Blender, Krita, VS Code, LibreOffice, Discord, OBS Studio, Heroic, GIMP, Helium; "For gaming": Lutris, Bottles, ProtonPlus, MangoHud.
  - Open: Flatpak `flatpak run <id>` detached; deb: read `Exec=` from the component's desktop file (`QSettings` IniFormat, group `Desktop Entry`), drop `%f %F %u %U %i %c %k` field codes, split with `QProcess::splitCommand`, `QProcess::startDetached`.
  - Update all: Flatpak `updateAll()` first (live), then helper `Refresh` + `DownloadUpgrades`; the update row for the system shows "Ready — installs at the next restart" once staged.

- [ ] **Step 1: Failing tests**: `app_installed_as_deb_preselects_deb`, `flatpak_preselected_when_nothing_installed`, `library_lists_one_row_per_installed_format`, `hub_queues_a_second_job` (second install shows `waiting` until the first `done`), `update_all_updates_flatpaks_then_stages_the_system`, `failed_job_reports_plain_message_and_others_continue`, `empty_catalogue_sets_state_empty`.
- [ ] **Step 2: Run** → FAIL. **Step 3: Implement.** **Step 4: Run** → PASS.
- [ ] **Step 5: Commit** — `Add the Hub object that drives RoninHub's screens`.

### Task 9: The screens

**Files:**
- Create: `qml/Theme.qml` (singleton palette above), `qml/Sidebar.qml`, `qml/Discover.qml`, `qml/AppPage.qml`, `qml/PackageTypeChoice.qml`, `qml/Library.qml`, `qml/Updates.qml`, `qml/components/{Card,PillButton,AppTile,AppRow,Chip,ProgressPill}.qml`; modify `qml/Main.qml`, `src/main.cpp` (`--screenshot`)
- Test: `tests/tst_ui.cpp` (QtQuickTest-free: loads pages with a fake Hub and checks objects by `objectName`), bats screenshot case

**Interfaces:**
- Consumes: `Hub` (Task 8).
- Produces: pages match the mockups for Discover, App page, Library, Updates: sidebar group Store (Discover, Library, Updates with count badge); the System group (Drivers, Performance, Preferences, About) and Add-ons arrive with their milestones, so M1 shows no dead entries. App page "Package type" card appears only when the app has both formats: options `Flatpak` with "Recommended" chip and "Version X · Newest version · can't affect the rest of your system", `RoninOS package (.deb)` with "Version Y · Part of the system · updates with RoninOS". Keyboard: Ctrl+K focuses search, Esc goes back. Window 1280×800 default, min 960×640.
- `roninhub --screenshot discover|app|library|updates <file.png> [--app <id>]` loads the page, waits for the first frame after the catalogue loads, grabs it, exits.

- [ ] **Step 1: Failing tests**: `discover_shows_an_empty_state_when_the_catalogue_is_empty` (text "Can't load apps right now." and a "Try again" button), `package_type_card_only_for_two_formats`, `flatpak_option_checked_by_default`, `no_flathub_text_anywhere` (walks every `Text` item of every page: none contains "Flathub"), bats `screenshots render at 1280x800` (`file` says `PNG image data, 1280 x 800` for the four pages, using fixture catalogue + fixture Flatpak repo).
- [ ] **Step 2: Run** → FAIL. **Step 3: Implement.** **Step 4: Run** → PASS, then look at each PNG against the mockups (alignment, sizes, cut text) and fix before going on.
- [ ] **Step 5: Commit** — `Add RoninHub's Discover, app page, Library and Updates screens`.

### Task 10: Light on resources, and the whole suite

**Files:**
- Test: `tests/roninhub.bats` (resource case), `tests/fixtures/make-big-catalog.py` (3000 synthetic Flatpak components)
- Modify: `.github/workflows/ci.yml` (build and test roninhub like the other packages: `env DEBS=out/debs bats tests/roninhub.bats`)

- [ ] **Step 1: Failing test** `stays light with a 3000-app catalogue`: start `roninhub` offscreen on Discover, wait 10 s, `VmRSS` < 200 MB; then over 10 s of idle the process uses < 1% CPU (from `/proc/<pid>/stat` utime+stime).
- [ ] **Step 2: Run** → measure; fix what exceeds (lazy icon loading, `ListView` instead of `Repeater`, no timers while idle).
- [ ] **Step 3: Full run** through pclock: `tools/build-package.sh packages/roninhub`, then `tools/build/run.sh env DEBS=out/debs bats tests/roninhub.bats tests/apt-repo.bats tests/build.bats`. All PASS.
- [ ] **Step 4: Commit** — `Check RoninHub stays light and run its tests in CI`.

## Later milestones (not in this plan)

- **M2 — System updates at restart:** install the staged batch in `system-update.target` with the boot screen showing progress, "Restart and install" / "Later", rerun after a power cut, the daily check as a systemd user timer that only notifies; switching an installed app between Flatpak and .deb from its page.
- **M3 — Drivers:** detected hardware, recommended driver, Nvidia with Secure Boot and MOK enrollment (§5.4).
- **M4 — Performance:** the read-only "Already tuned by RoninOS" list and the optional tweaks with risk notes and confirmation (scx_lavd, Nvidia skip-zeroing).
- **M5 — Add-ons, Preferences and About:** the RoninDE extras page, update schedule and notification settings, links to RoninDE Settings, About.
