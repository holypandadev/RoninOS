# RoninHub — Concept design

Status: concept for the owner's decision · 2026-12-08 · Sub-project 3 of the RoninOS design

RoninHub is the one RoninOS app for **getting software, keeping the system up to date and changing system settings**. It ships in the default install next to Firefox and is the only place a RoninOS user ever needs to go for those jobs. Nothing in it requires a terminal.

Mockups of the main screens: the "RoninHub concept mockups" canvas (link sent with this document).

## 1. Who it is for

People coming from Windows or macOS, or trying Linux for the first time. They know an app store (Microsoft Store, Mac App Store, Steam) and Windows Update; they do not know what a package, a repository, a kernel module or Secure Boot keys are, and they should not have to. Two everyday profiles:

- **Workers**: install a browser, an office suite, Blender, VS Code, GIMP/Krita; want updates that never interrupt a deadline.
- **Players**: install Steam, Heroic, Discord; want the right GPU driver and the optional extra performance, with honest risk notes.

## 2. Jobs it covers

| Job | Where |
|---|---|
| Find and install an app (one store; Flatpak or RoninOS .deb packages) | Discover → app page |
| See and remove what is installed | Library |
| Update apps and the system with one button | Updates |
| Get the right graphics driver (incl. Nvidia + Secure Boot) | Drivers |
| Add RoninDE extras (desktop effects, companion apps, widgets) | Add-ons |
| Turn on optional performance tweaks, knowing the risk | Performance |
| See what RoninOS already tunes for you | Performance (read-only list) |
| Change update and package-type preferences | Preferences |
| Install a downloaded `.deb` | Double-click → its page in RoninHub |

## 3. Sections and navigation

Modern dark look that fits RoninDE: near-black neutral greys (no red tint; mockups use #0c0c0c sidebar, #111111 background, #171717 cards with 1 px #262626 borders, 16 px corners), RoninOS red only as the accent (the logo, the one main action per screen, badges, progress, switches), small pill chips for status, light-weight large numbers for key figures, Inter-style type, no shadows or glows, no wavy "cookie" shapes. One window with a labelled sidebar: logo, search (Ctrl K), two groups of pages, and a small "This PC" card with the RoninOS version and update state.

```
┌ sidebar ─────────┐┌──────────────────────────────────────┐
│ RoninHub         ││ Page title                [actions]  │
│ [Search…  Ctrl K]││ one-line subtitle                     │
│ Store            ││                                       │
│  Discover        ││   page content                        │
│  Library         ││                                       │
│  Updates      ●5 ││                                       │
│  Add-ons         ││                                       │
│ System           ││                                       │
│  Drivers         ││                                       │
│  Performance     ││                                       │
│  Preferences     ││                                       │
│  About           ││                                       │
│ [This PC card]   ││                                       │
│  Help · Settings ││                                       │
└──────────────────┘└──────────────────────────────────────┘
```

- **Discover** — home of the store: a featured row, categories (Games, Create & Design, Develop, Office & Study, Chat & Social, Music & Video, Utilities), "Popular on RoninOS". Search covers every app, whatever its package type.
- **Library** — everything installed that a user would recognise as an app (no libraries, no system packages), with size and package type (Flatpak or .deb), **Open** and **Remove**.
- **Updates** — the single **Update all** button, what it will do in plain words, progress, and the restart prompt. Badge in the sidebar when something is waiting.
- **Add-ons** — RoninDE extras: desktop effects, companion apps, integrations, widgets (see §6).
- **System** group — **Drivers**, **Performance**, **Preferences** (update schedule, notifications), **About** (RoninOS version, batch, hardware summary, disk space). Appearance, displays, network, sound, keyboard and the rest stay in the RoninDE settings app; RoninHub links there and never duplicates them.

## 4. Main screens

1. **Discover** — featured banner, category pills, app cards (icon, name, one-line summary, Install button).
2. **App page** — a "Package type" choice (Flatpak / RoninOS package (.deb)) when the app exists as both, screenshots, description, size, what it can access (Flatpak permissions in plain words: "Files in your home folder", "Microphone"), **Install** that turns into a progress pill, then **Open**.
3. **Library** — counts and disk use on top, then installed apps and add-ons with package type, size, **Open** and **Remove**; filter All / Apps / Add-ons.
4. **Updates** — three states: ready (download size, time and restart figures, one **Update all** button, a row per item with plain-language notes), downloading (one progress bar, apps already updated), ready (card with **Restart and install** / **Later**).
5. **Drivers** — detected GPU(s), the recommended driver with **Install**, the Secure Boot step when needed, current state for AMD/Intel ("Works out of the box — nothing to install").
6. **Performance** — optional tweaks as toggles with risk notes, the confirm sheet, then "Already tuned by RoninOS" (read-only).
7. **Add-ons** — grouped extras with Install/Remove, each a normal signed package.
8. **Preferences** — update check schedule, notifications, links to RoninDE settings.
9. **Installing during restart** — full-screen progress shown before the desktop starts while system updates install.

## 5. Key flows

### 5.1 Install an app
Discover or search → app card → app page → **Install**. RoninHub is **one store**: each app appears once, and the user never sees separate shops. When an app exists both as a Flatpak and as a RoninOS package, the app page has a **Package type** choice, as Fedora's software app lets you pick Flatpak or RPM: **Flatpak** (Recommended, preselected; shown as "Newest version · can't affect the rest of your system") or **RoninOS package (.deb)** (installed into the system, updates with RoninOS), each with its version. The user can switch later from the same page (RoninHub removes one copy and installs the other; it says plainly if settings will not carry over). The UI names package formats, never stores: no "Flathub" label anywhere a user can see it. The button becomes a progress pill (Downloading 42 % → Installing) and then **Open**. A toast confirms it; the app appears in the launcher at once. Failure states say what happened and what to do ("No internet connection — try again when you're online"), never a raw error; "Details" can copy the log for a bug report.

### 5.2 Update the system
Owner decision (2026-12-08): the most stable way with the fewest scares. System updates install **during a restart**, when nothing else is running (systemd offline updates, as Fedora does); nothing downloads until the user asks.

1. A small checker (a systemd user timer, not a resident daemon) looks for updates once a day and only **notifies** through the shell: "Updates are available — RoninOS 2026.12 and 3 apps". It downloads nothing.
2. Updates page: download size, install time, restart needed, and **Update all**. System batches are one item with a short human changelog ("Newer graphics stack for recent games · Security fixes · Hyprland 0.55"), not hundreds of package names (those sit behind "Show packages"). Each row says whether it "Updates right away" (Flatpak apps) or "Installs at restart" (system, kernel, drivers).
3. **Update all** downloads everything with one progress bar (Cancel available; "Nothing on your PC changes yet"). Flatpak apps update right away; they are self-contained and safe to update live.
4. When the system part is downloaded: a card **Restart and install** / **Later**. "Later" leaves a badge in the sidebar and a reminder at the next login; RoninOS never restarts on its own. RoninHub asks to plug in a laptop below 30 % battery.
5. During the restart a full-screen RoninOS screen shows "Installing updates — Don't turn off your PC", progress and time left; the PC then restarts once more into the updated desktop. If power is lost, the update runs again from the start at the next boot.
6. Kernel and Nvidia driver always arrive and install together (maturity rules §7.2 of the RoninOS design). Distribution upgrades (Debian 14) appear later in this same place as a special card; not designed here.

### 5.3 Change a setting
Preferences: plain switches and choices ("Check for updates · Daily", "Notify me"). Flatpak apps cannot be switched off: without them the store would be nearly empty. Each change applies immediately, no Save button. Anything outside RoninHub's scope is a link row ("Display, sound and appearance → open Settings").

### 5.4 Get the graphics driver (Nvidia + Secure Boot)
Drivers shows "NVIDIA GeForce RTX 3080 · Recommended: NVIDIA driver 580 (production) · **Install**". After install:
- **Secure Boot off, or AMD/Intel**: "Restart to finish" and nothing else.
- **Secure Boot on**: RoninHub creates the local signing key (DKMS + MOK, as the installer does) and shows a guide card before restart: a short code in large type, three illustrated steps ("On the next restart a blue screen appears → press any key → choose **Enroll MOK** → **Continue** → type this code → **Reboot**"), **Restart now**. If the user skips or enrolment fails, the Drivers page keeps a clear card ("Your NVIDIA driver is installed but not active yet") with **Show the steps again**. The installer already does this at install time; RoninHub covers a GPU added later or a driver change.

### 5.5 Turn on an optional tweak
Performance → toggle → a short confirm sheet: what it does, what can go wrong, how to undo ("Turn it off here at any time; nothing else changes"), **Turn on**. It applies at once when it can (scx_lavd starts as a service) or says "Takes effect after a restart" (Nvidia memory option). Tweaks that do not apply to the hardware are hidden (Nvidia-only options on AMD/Intel PCs). After a system update, a tweak that no longer applies is switched off and RoninHub says why.

Tweaks offered (all **off** by default):

| Tweak | Plain-language note shown |
|---|---|
| **Gaming CPU scheduler** (sched-ext `scx_lavd`) | "Keeps games smoother while other apps work in the background. Experimental: on some PCs it can make things slower or cause stutter. If anything feels off, turn it off." Risk: Low. |
| **Faster video memory** (Nvidia: skip zeroing of video memory) | "Games and apps get graphics memory a little faster. Leftover images from other apps may stay in video memory where another app could read them. Not for shared or work PCs with private data." Risk: Medium (privacy). Restart needed. |

Read-only **"Already tuned by RoninOS"** list, each with one line: compressed RAM swap (zram), faster Windows game sync (NTSync), smarter network congestion control (BBR), the right disk scheduler per drive (I/O schedulers), game mode while playing (gamemode).

### 5.6 Install a downloaded file (owner decision 2026-12-09)
Double-clicking a downloaded `.deb`, `.flatpak`, `.flatpakref` or AppImage opens RoninHub on a page for that file. The page shows the name, version, size and publisher. Every such page warns: "This app doesn't come from RoninOS. Only install apps from sites you trust."
- **.deb** (for example Steam's `steam.deb`):
  - The page also lists what else it will pull in, and warns when the package adds its own apt source.
  - **Install** asks for the admin password. This is the one RoninHub action that does: polkit `org.roninos.hub.install-file`, `auth_admin_keep`.
  - The helper installs only its own root-owned copy of the file, through apt (dependencies resolved, nothing removed, RoninOS packages can't be replaced).
- **.flatpak / .flatpakref:**
  - The page shows the permissions in plain words, and warns when a `.flatpakref` adds a new app source.
  - No password: the app is sandboxed, and it goes into the user's own Flatpak installation. A new source is added for that user only.
- **AppImage:**
  - **Add to my apps** moves the file to `~/Applications`, makes it executable and adds a launcher with its icon. No password: it is user-level.
  - A warning says AppImages aren't sandboxed.
  - RoninHub reads the icon and launcher from the file without running it (`unsquashfs`).
  - Older type-1 AppImages are refused.
- All three kinds then show **Open**, appear in Library with their type, and **Remove** there removes them. For an AppImage, Remove deletes the file, its launcher and its icon.
- **Updates** for apps installed this way (owner decision 2026-12-09):
  - A `.deb` that adds its own apt source (Steam, Chrome, VS Code) updates from it. Its updates appear in Updates in the system batch and install at restart. A `.deb` without one (Discord) is marked in Library "Updates from the developer's website".
  - The source a `.flatpakref` adds updates its app like store Flatpaks. So does a bundle that says where it comes from. Other bundles get the same "developer's website" mark.
  - An AppImage with update information updates through Updates. RoninHub reads that information from the file without running it, downloads only the parts that changed (zsync), checks the result against the published SHA-1, and swaps the file in one step. AppImages without update information get the mark.
  - **App sources** in Library lists the apt sources that came with such apps (name, address, **Remove**). Removing one asks for the password, like installing the `.deb` did.
  - A broken outside source never blocks the system update. It is left out of that batch (unreachable, bad signature, or updates that can't install with the rest), the RoninOS part still goes through, and Updates says which source was skipped and why.

## 6. Add-ons (RoninDE extras)

Upstream ii-p3drovfx downloads these from the internet with a button. On RoninOS each is a **signed package in the RoninOS repo**, built per batch and tested with the Hyprland version it ships with, so nothing is compiled on the user's PC and nothing breaks on a Hyprland update. RoninDE's own buttons for them open the matching RoninHub page instead of downloading.

| Group | Items |
|---|---|
| Desktop effects | Glass windows (hyprglass), Scroll overview, Depth wallpaper effect |
| Companion apps | LocalSend, DroidCam, Anki |
| Integrations | Vencord companion (Discord theming) |
| Widgets | Widget extensions for the shell |

Each card shows what it changes on the desktop and a small preview; Install/Remove work like apps. Desktop effects apply after the shell reloads itself (no logout).

## 7. Where software comes from

- **RoninOS apt repository** (signed, GitHub Releases): the system, drivers, RoninDE and its add-ons, Firefox, RoninHub itself. Updated in batches every 2–4 weeks.
- **Flathub** (already configured on RoninOS): where the Flatpak apps come from, behind the scenes. Updated as Flathub publishes them. The UI never shows the name Flathub as a store; it says "Flatpak".
- **Debian trixie and trixie-backports**: the base the repo builds on; not shown as a separate store. Debian apps are not offered in Discover (old versions, no sandbox), so the store stays one clean catalogue. A user who double-clicks a downloaded `.deb` still gets its page with **Install**, plus a warning that software from outside RoninOS can break updates.
- One catalogue: AppStream metadata from both sources is merged by app ID; one card per app. When an app exists in both, the Flatpak is preselected and the user can pick the RoninOS .deb on the app page. The system, drivers and RoninDE add-ons come only from the RoninOS repo and offer no choice.

## 8. How it talks to the system

- **App**: native Qt 6 / QML (same toolkit as the shell), reusing the shell's colour scheme and fonts. Runs only while open. Target: under ~120 MB RAM open, 0 MB when closed (only the daily timer).
- **Catalogue**: AppStream (`libappstream`) for both sources; libflatpak for Flatpak operations.
- **Privileges**: a small root helper (`roninhub-helper`) on the system D-Bus, started on demand, exposing only fixed actions (install/remove a package by name, apply the batch, install a driver, set a tweak). Each action is a **polkit** action (`org.roninos.hub.*`). Owner decision: **no password** — a polkit rule allows these actions for an administrator user in an active local session, so RoninHub never shows a password prompt. Only RoninHub's fixed actions are covered; other admin tasks still ask. The helper never runs arbitrary commands or arbitrary package names from other sources.
- **apt**: the helper downloads the batch while the user works, then installs it in the systemd offline-update step (`system-update.target`) on the next boot, with progress drawn by the boot splash; a stopped run is retried at the next boot. Flatpak apps update live through libflatpak.
- **Updates checker**: systemd user timer → `roninhub --check` → one shell notification.
- **No terminal** anywhere: every error has a human message and a copyable log.

## 9. Deliberately left out

- Ratings, reviews, user accounts, paid apps, donations.
- Snap; browsing third-party apt repositories, PPAs or AppImage sites from the UI (single downloaded files are handled, §5.6).
- Debian's own app catalogue in Discover (see §7).
- Snapshots / rollback, beta channel (non-goals of RoninOS).
- Appearance, display, network, sound, keyboard, users — they live in the RoninDE settings app.
- Kernel choice, driver branches other than the recommended production one, manual package management.
- Distribution upgrade flow (Debian 14) — a later design in the Updates section.

## 10. Owner decisions

Answered 2026-12-08:

1. **Scope** — RoninHub handles drivers, system updates, and seeing and removing installed apps (plus the store, add-ons and the optional tweaks already decided). Everything else stays in the RoninDE settings app.
2. **Same app in two formats** — one store with no separate shops; the app page offers the package type, Flatpak (preselected) or RoninOS package (.deb), as Fedora lets you pick Flatpak or RPM (§5.1, §7). System, drivers and add-ons are .deb only.
3. **When system updates install** — the most stable option with the fewest scares: during a restart (§5.2).
4. **Password prompts** — none (§8).
5. **Downloads** — only check and notify; the user starts the update when they want (§5.2).
