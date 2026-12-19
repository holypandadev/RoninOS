"""The whole install works from the keyboard alone, as the VM test drives it (and as anyone without a mouse would)."""
import pytest

from conftest import FIXTURES
from helpers import PASSWORD, screen_text, type_text, wait_for
from roninos_installer_tui.app import InstallerApp
from roninos_installer_tui.paths import Paths

pytestmark = pytest.mark.asyncio

# The keys tests/vm/install-test.py sends (whole disk). Keep the two in step.
KEYS = ["text:spanish spain", "enter",                 # language
        "enter",                                       # keyboard: the one picked for Spanish
        "text:madrid", "enter",                        # time zone
        "text:tester", "tab", "tab", f"text:{PASSWORD}", "tab", f"text:{PASSWORD}", "enter",   # account (Tab passes the computer name)
        "enter",                                       # summary: yes, it looks right
        "wait:disks", "enter",                         # disk: the first one
        "enter"]                                       # confirm: Enter is Erase and install (owner 19 Dec: it went Back)


async def send(pilot, app, key):
    if key.startswith("text:"):
        await type_text(pilot, key[5:])
    elif key == "wait:disks":
        await wait_for(pilot, lambda: app.model.step == "disk" and app.model.disks, what="disks")
        await pilot.pause()
    else:
        await pilot.press(key)
    await pilot.pause()


async def test_install_with_the_keyboard_only(fake_env, monkeypatch):
    # one blank 64 GB disk, like the VM's
    monkeypatch.setenv("FAKE_PROBE_JSON", str(FIXTURES / "probe-blank-vm.json"))
    app = InstallerApp(Paths.from_environment())
    async with app.run_test(size=(120, 36)) as pilot:
        await wait_for(pilot, lambda: app.model.step == "language", what="welcome")
        steps = []
        for key in KEYS:
            await send(pilot, app, key)
            steps.append(app.model.step)
        await wait_for(pilot, lambda: app.model.step == "done", what="done: " + " > ".join(steps) + " | " + " ".join(screen_text(app).split())[-600:])
        # Let the last screen finish mounting before the test closes the app.
        await wait_for(pilot, lambda: app.focused is not None and app.focused.id == "restart",
                       what="Restart now focused")
    saved = dict(l.split("=", 1) for l in fake_env["saved"].read_text().splitlines())
    assert (saved["LOCALE"], saved["KEYBOARD_LAYOUT"], saved["TIMEZONE"]) == ("es_ES.UTF-8", "es", "Europe/Madrid")
    assert (saved["USERNAME"], saved["HOSTNAME"], saved["MODE"]) == ("tester", "tester-pc", "whole")
    assert saved["DISK"] == "/dev/vda"
