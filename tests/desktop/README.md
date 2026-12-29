# Desktop tests

Tests that use an installed RoninOS as a person would: mouse, keyboard and screenshots, in a VM with two screens. One test per job, several jobs at a time.

`run.sh TEST LIST` installs RoninOS from an ISO, puts the packages of the list on it and runs the test. The last line of `run.sh` is the verdict, which is also how it ends:

| Verdict | Code | Meaning |
| --- | --- | --- |
| `VERDICT GOOD` | 0 | every check passed |
| `VERDICT FAILED` | 1 | the test finished and a check failed |
| `VERDICT NOT MEASURED` | 3 | it stopped before the end, or something could not be read. It says nothing about the packages, not even when a check failed before |

`test.log` has the ISO's sha256, apt's `Install-Recommends`, one `PACKAGE` line per package under test as read inside the VM (version, sha256 and `installed`; at the start, after installing anything else, and at the end) and one line per check: `ok`, `FAIL`, or `UNREAD` for what could not be read. A `NOT MEASURED` has its reason in `STOPPED` or `NOT READ`.

## The tests

Each one was adapted from a test that ran on one PC. What to look at in the screenshots is not in the verdict.

| Test | What it checks | To look at |
| --- | --- | --- |
| `title_bars` | the title bar follows light and dark: colour, corners, title and buttons; its X closes the window | `*-bar.png` |
| `desktop_looks` | RoninOS, KDE and GNOME keep each its own look, also after a power cut and with a service of KDE that hangs | |
| `look_colours` | light and dark reach GTK and KDE apps the same before and after a visit to KDE | `kcalc-0.png` |
| `look_apps` | the same, with "Apply GTK colors" pressed | `before-*` and `after-*`: KCalc and a GTK 3 window in each mode |
| `app_icons` | an icon with a `clipPath` has no black square in the dock nor in the launcher; GTK 3 follows light and dark | `*-icon.png` |
| `wallpaper_mode` | light or dark decided by the wallpaper reaches the shell, the title bar and GTK 3; changes move no window and no screen | `*-without-focus-0.png`, `scale-*-0.png` |
| `identity` | with KDE and GNOME installed, their "About" pages and login screens say RoninOS, and RoninOS's login screen stays | `kde-menu`, `kde-lock`, `gnome-menu`, `gdm3`, `sddm` |

## The control

A test has to fail with the published packages, in the checks of `expected-failures.txt`; if it does not, it does not see the fault, and its `GOOD` with other packages is worth nothing. To run one, put in `/in` the ISO of the published packages and in `/in/debs` the packages of `packages-published.txt`, and then:

    tests/desktop/run.sh title_bars packages-published.txt      # VERDICT FAILED
    tests/desktop/control.sh title_bars $? /out/test.log        # CONTROL AS EXPECTED

It has to be the published ISO too. RoninOS replaces a file of the account only when it is as the installed version left it, so older packages over a newer ISO are not the published system.

| Test | Why it fails with the published packages |
| --- | --- |
| `title_bars` | their title bar is always the dark one |
| `desktop_looks`, `look_colours`, `look_apps` | nothing puts RoninOS's look back after KDE writes its own |
| `app_icons` | Debian's Qt SVG paints the clipping region in black |
| `wallpaper_mode` | their title bar is always the dark one |
| `identity` | RoninOS has no logo for other desktops, and KDE says Debian 13 |

The list changes with each release: `packages-published.txt`, the run of its ISO in the workflow and `expected-failures.txt` go together.

## The workflow

`.github/workflows/desktop-tests.yml` starts one runner per test and variant. In the `published` jobs green means "failed as it has to". They run always. The packages under test run too when `PACKAGES_RUN` says which run built them: one package of each name in `packages-under-test.txt`, put on the published ISO as an update would.

## bar_panels

It is not in the workflow's list.

`bar_panels` runs on two lists. `packages-published.txt` has the published packages, where one click on the bar never changes the open panel. `packages-fixed.txt` has the same ones, with `roninos-popout-grab.patch` in `dms`. `expected.sh` passes only when each gives just what it is known to give, so a green job means "as expected". It looks at which panel opens and at nothing else: it does not say where the keyboard goes when the panel changes.

After a change, the open panel sometimes ignores Esc, a fault that is still open. The test then takes a screenshot (`esc-ignored-<change>`), closes the panel with a click on an empty spot of the bar and goes on. `ESC ignored=<n>` says how many times; `expected.sh` prints it and does not judge it. With no change before, Esc alone has to close each panel.

A panel is read when it is still: at least 8 seconds after the click, the same for every result, two screenshots in a row must show the same panel. What is not clear after 20 seconds is counted as `doubtful`, not as `failed`, and leaves the run `NOT MEASURED`. `test.log` says how long each one took. The second click therefore always comes with the first panel still: this test does not try fast clicks.

This branch is for running tests. It is not merged and publishes nothing.
