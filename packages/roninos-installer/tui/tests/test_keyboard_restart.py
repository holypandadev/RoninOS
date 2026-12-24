"""From the USB the installer runs in cage, which cannot change the keyboard while it runs: going on
from the keyboard step with another keyboard reopens the installer with it, on the next step, with
the answers kept (owner 17 Dec: the password was typed on a US layout while the installed login
screen used the one chosen). Moving through the list never reopens it (review 17 Dec)."""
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


async def to_keyboard_step(app, pilot, language):
    await type_text(pilot, language)
    await pilot.pause()
    await pilot.press("enter")
    await wait_for(pilot, lambda: app.model.step == "keyboard", what="the keyboard step")
    await pilot.pause()


async def test_moving_through_the_keyboards_never_closes_the_installer(restart_dir):
    app = InstallerApp(Paths.from_environment(), start_jobs=False)
    async with app.run_test(size=SIZE) as pilot:
        await to_keyboard_step(app, pilot, "españa")
        assert app.return_code is None                  # reaching the step with Spanish picked: still open
        await pilot.press("down", "down", "up")
        await type_text(pilot, "fr")                      # searching picks the first match
        await pilot.pause(0.3)
        assert app.return_code is None
        assert app.model.step == "keyboard"
    assert not (restart_dir / "keyboard").exists()


async def test_going_on_with_another_keyboard_reopens_the_installer_with_it(restart_dir, fake_env):
    app = InstallerApp(Paths.from_environment(), start_jobs=False)
    async with app.run_test(size=SIZE) as pilot:
        await to_keyboard_step(app, pilot, "españa")
        await pilot.press("enter")
        await wait_for(pilot, lambda: app.return_code is not None, what="the installer to close for the new keyboard")
    assert app.return_code == 0
    assert (restart_dir / "keyboard").read_text() == "es\n\n"
    saved = json.loads((restart_dir / "state.json").read_text())
    assert saved["step"] == "timezone"
    assert saved["locale"] == "es_ES.UTF-8" and (saved["layout"], saved["variant"]) == ("es", "")
    assert "password" not in saved
    assert "--keyboard" not in fake_env["calls"].read_text()       # no hyprctl: there is no Hyprland here
    assert (restart_dir / "quiet").exists()             # the check of the stick stops reading while it opens again


async def test_reopened_it_goes_on_from_the_next_step_with_every_answer_but_the_password(restart_dir, monkeypatch):
    (restart_dir / "state.json").write_text(json.dumps(
        {"step": "timezone", "locale": "es_ES.UTF-8", "layout": "es", "variant": "", "keyboard_chosen": True,
         "username": "maria", "hostname": "maria-pc", "hostname_edited": False}))
    (restart_dir / "quiet").touch()
    monkeypatch.setenv("XKB_DEFAULT_LAYOUT", "es")
    app = InstallerApp(Paths.from_environment(), start_jobs=False)
    async with app.run_test(size=SIZE) as pilot:
        await wait_for(pilot, lambda: app.model.step == "timezone", what="the time zone step")
        await pilot.pause(0.3)
        assert app.return_code is None
        m = app.model
        assert (m.locale, m.layout, m.variant) == ("es_ES.UTF-8", "es", "")
        assert (m.username, m.hostname) == ("maria", "maria-pc")
        assert m.timezone == "Europe/Madrid"            # the language's own guess, not the US default
        assert not (restart_dir / "state.json").exists()
        assert not (restart_dir / "quiet").exists()     # open: the check of the stick reads on
        app.go_back()
        await wait_for(pilot, lambda: m.step == "keyboard", what="back to the keyboard step")
        await pilot.press("enter")                       # the same keyboard: no reopening
        await wait_for(pilot, lambda: m.step == "timezone", what="the time zone step again")
        assert app.return_code is None


async def test_a_saved_state_with_odd_values_is_ignored(restart_dir):
    (restart_dir / "state.json").write_text(json.dumps(
        {"step": "install", "locale": "es_ES.UTF-8", "username": ["x"], "keyboard_chosen": "yes"}))
    app = InstallerApp(Paths.from_environment(), start_jobs=False)
    async with app.run_test(size=SIZE) as pilot:
        await pilot.pause()
        assert app.model.step == "language"
        assert app.model.username == "" and app.model.keyboard_chosen is False


async def test_the_same_keyboard_as_the_running_one_does_not_reopen_it(restart_dir):
    app = InstallerApp(Paths.from_environment(), start_jobs=False)
    async with app.run_test(size=SIZE) as pilot:
        await to_keyboard_step(app, pilot, "english (united states)")
        await pilot.press("enter")
        await wait_for(pilot, lambda: app.model.step == "timezone", what="the time zone step")
        assert app.return_code is None
    assert not (restart_dir / "keyboard").exists()


async def test_a_keyboard_with_us_beside_it_is_read_as_the_one_chosen(monkeypatch):
    # a keyboard that cannot type Latin letters runs as "us,ru" (audit 18 Dec): the installer must
    # see Russian, not reopen again and again because "us,ru" is not "ru"
    monkeypatch.setenv("XKB_DEFAULT_LAYOUT", "us,ru")
    monkeypatch.setenv("XKB_DEFAULT_VARIANT", ",phonetic")
    assert Paths.from_environment().keyboard_now == ("ru", "phonetic")
    monkeypatch.setenv("XKB_DEFAULT_LAYOUT", "rs,rs")
    monkeypatch.setenv("XKB_DEFAULT_VARIANT", "latin,")
    assert Paths.from_environment().keyboard_now == ("rs", "")
    monkeypatch.setenv("XKB_DEFAULT_LAYOUT", "es")
    monkeypatch.setenv("XKB_DEFAULT_VARIANT", "nodeadkeys")
    assert Paths.from_environment().keyboard_now == ("es", "nodeadkeys")


async def test_reopened_with_secure_boot_on_it_still_stops_before_the_disk(restart_dir, monkeypatch, tmp_path):
    # nothing about Secure Boot is carried over the reopening: an older installer's "secure_boot_seen"
    # never lets it through (owner 21 Dec)
    (restart_dir / "state.json").write_text(json.dumps(
        {"step": "summary", "locale": "es_ES.UTF-8", "layout": "es", "variant": "", "keyboard_chosen": True,
         "secure_boot_seen": True, "username": "maria", "hostname": "maria-pc", "hostname_edited": False}))
    probe = tmp_path / "probe.json"
    probe.write_text(json.dumps({"minRoninOS": 1, "disks": [], "secureBoot": True}))
    monkeypatch.setenv("FAKE_PROBE_JSON", str(probe))
    monkeypatch.setenv("XKB_DEFAULT_LAYOUT", "es")
    app = InstallerApp(Paths.from_environment(), start_jobs=False)
    async with app.run_test(size=SIZE) as pilot:
        m = app.model
        await wait_for(pilot, lambda: m.step == "summary", what="the summary")
        assert not hasattr(m, "secure_boot_seen")
        m.apply_probe(probe.read_text())
        m.password = m.confirm = "secret-pass-1"
        app.go_next()
        await wait_for(pilot, lambda: m.step == "secure-boot", what="the Secure Boot screen")
