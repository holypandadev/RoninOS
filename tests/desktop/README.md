# Desktop tests

Tests that use an installed RoninOS as a person would: mouse, keyboard and screenshots, in a VM with two screens. One test per job, several jobs at a time.

`run.sh` installs RoninOS from an ISO, puts the packages of a list on it and runs the test. `test.log` has one line per check (`ok` or `FAIL`) and a last line `RESULT <n> failed`. The last line of `run.sh` is the verdict, which is also how it ends:

| Verdict | Code | Meaning |
| --- | --- | --- |
| `GOOD` | 0 | every check passed |
| `FAILED` | 1 | the test finished and a check failed |
| `NOT MEASURED` | 3 | it stopped before the end, and says nothing about the packages |

`bar_panels` runs on two lists. `packages-published.txt` has the published packages, where one click on the bar never changes the open panel. `packages-fixed.txt` has the same ones, with `roninos-popout-grab.patch` in `dms`, which the workflow builds. `expected.sh` passes only when each gives just what it is known to give, so a green job means "as expected". It looks at which panel opens and at nothing else: it does not say where the keyboard goes when the panel changes.

After a change, the open panel sometimes ignores Esc, a fault that is still open. The test then takes a screenshot (`esc-ignored-<change>`), closes the panel with a click on an empty spot of the bar and goes on. `ESC ignored=<n>` says how many times; `expected.sh` prints it and does not judge it. With no change before, Esc alone has to close each panel.

This branch is for running tests. It is not merged and publishes nothing.
