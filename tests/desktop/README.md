# Desktop tests

Tests that use an installed RoninOS as a person would: mouse, keyboard and screenshots, in a VM with two screens. One test per job, several jobs at a time.

`run.sh` installs RoninOS from an ISO, puts the packages under test on it and runs the test. The result is `test.log`, with one line per check (`ok` or `FAIL`) and a last line `RESULT <n> failed`; without that line the test did not finish, and says nothing.

This branch is for running tests. It is not merged and publishes nothing.
