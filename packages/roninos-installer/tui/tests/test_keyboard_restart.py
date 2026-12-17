"""From the USB the installer runs in cage, which cannot change the keyboard while it runs: a new
keyboard reopens the installer with it (owner 17 Dec: the password was typed on a US layout while
the installed login screen used the one chosen)."""
import json

import pytest

from helpers import type_text, wait_for
from roninos_installer_tui.app import InstallerApp
from roninos_installer_tui.paths import Paths

pytestmark = pytest.mark.asyncio
SIZE = (120, 36)


@pytest.fixture
def restart_dir(fake_env, monkeypatch):
    d = fake_env["tmp"] / "restart"
    d.mkdir()
    monkeypatch.setenv("RONINOS_INSTALLER_FIRST", "1")
    monkeypatch.setenv("RONINOS_INSTALLER_RESTART_DIR", str(d))
    monkeypatch.delenv("XKB_DEFAULT_LAYOUT", raising=False)
    monkeypatch.delenv("XKB_DEFAULT_VARIANT", raising=False)
    return d


async def test_a_keyboard_other_than_the_running_one_reopens_the_installer_with_it(restart_dir, fake_env):
    app = InstallerApp(Paths.from_environment(), start_jobs=False)
    async with app.run_test(size=SIZE) as pilot:
        await type_text(pilot, "españa")
        await pilot.pause()
        await pilot.press("enter")
        await wait_for(pilot, lambda: app.return_code is not None, what="the installer to close for the new keyboard")
    assert app.return_code == 0
    assert (restart_dir / "keyboard").read_text() == "es\n\n"
    saved = json.loads((restart_dir / "state.json").read_text())
    assert saved["locale"] == "es_ES.UTF-8" and (saved["layout"], saved["variant"]) == ("es", "")
    assert "--keyboard" not in fake_env["calls"].read_text()       # no hyprctl: there is no Hyprland here


async def test_reopened_it_comes_back_on_the_keyboard_step_with_the_answers_kept(restart_dir, monkeypatch):
    (restart_dir / "state.json").write_text(json.dumps(
        {"locale": "es_ES.UTF-8", "layout": "es", "variant": "", "keyboard_chosen": False, "secure_boot_seen": True}))
    monkeypatch.setenv("XKB_DEFAULT_LAYOUT", "es")
    app = InstallerApp(Paths.from_environment(), start_jobs=False)
    async with app.run_test(size=SIZE) as pilot:
        await wait_for(pilot, lambda: app.model.step == "keyboard", what="the keyboard step")
        await pilot.pause(0.3)
        assert app.return_code is None                               # the keyboard is the running one: it stays
        m = app.model
        assert (m.locale, m.layout, m.variant, m.secure_boot_seen) == ("es_ES.UTF-8", "es", "", True)
        assert not (restart_dir / "state.json").exists()
        await pilot.press("enter")
        await wait_for(pilot, lambda: m.step == "timezone", what="the time zone step")


async def test_the_same_keyboard_as_the_running_one_does_not_reopen_it(restart_dir):
    app = InstallerApp(Paths.from_environment(), start_jobs=False)
    async with app.run_test(size=SIZE) as pilot:
        await type_text(pilot, "english (united states)")
        await pilot.pause()
        await pilot.press("enter")
        await wait_for(pilot, lambda: app.model.step == "keyboard", what="the keyboard step")
        await pilot.pause(0.3)
        assert app.return_code is None
    assert not (restart_dir / "keyboard").exists()
