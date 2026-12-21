"""RoninOS installs only with Secure Boot off, on every PC (owner 21 Dec): its kernel and the drivers it
signs on the PC don't start with it on. With it on, the installer stops at a screen that says how to turn
it off, and there is no going past it; the backend refuses too."""
import json
import re

import pytest

from conftest import APP_FAKES
from helpers import screen_text, wait_for
from roninos_installer_tui import probe as pr
from roninos_installer_tui import state as st
from roninos_installer_tui.app import InstallerApp
from roninos_installer_tui.paths import Paths

SIZE = (120, 36)
DISK = {"path": "/dev/vda", "model": "QEMU disk", "size": 68719476736, "ssd": False, "used": 0,
        "windows": None, "contents": []}


def probe_json(secure_boot, nvidia=False, broadcom_wl=False):
    return json.dumps({"minRoninOS": 40 << 30, "disks": [DISK], "nvidia": nvidia, "broadcomWl": broadcom_wl,
                       "secureBoot": secure_boot})


def model(secure_boot=True, probed=True, **kw):
    m = st.Model(Paths.from_environment())
    if probed:
        m.apply_probe(probe_json(secure_boot, **kw))
    return m


def test_the_probe_answer_says_secure_boot():
    assert pr.parse_probe(probe_json(True)).secure_boot is True
    assert pr.parse_probe(json.dumps({"minRoninOS": 1, "disks": []})).secure_boot is False


@pytest.mark.parametrize("nvidia, broadcom_wl", [(False, False), (True, False), (False, True), (True, True)])
def test_any_pc_with_secure_boot_on_is_stopped_right_after_the_language(fake_env, nvidia, broadcom_wl):
    m = model(nvidia=nvidia, broadcom_wl=broadcom_wl)
    assert m.next_step() == st.SECURE_BOOT


def test_there_is_no_going_past_the_screen(fake_env):
    m = model()
    m.step = st.SECURE_BOOT
    assert m.next_step() is None
    assert m.back_step() == st.LANGUAGE
    m.step = st.LANGUAGE
    assert m.next_step() == st.SECURE_BOOT          # again: it was never "seen" and let through
    for step in (st.SUMMARY, st.DISK, st.HOW, st.SPLIT):
        m.step = step
        assert m.next_step() == st.SECURE_BOOT, step


def test_with_secure_boot_off_it_never_shows(fake_env):
    m = model(secure_boot=False, nvidia=True, broadcom_wl=True)
    assert m.next_step() == st.KEYBOARD
    m.step = st.SUMMARY
    assert m.next_step() == st.DISK


def test_a_probe_still_running_after_the_language_stops_it_before_the_disk(fake_env):
    m = model(probed=False)
    assert m.next_step() == st.KEYBOARD
    m.apply_probe(probe_json(True))
    m.step = st.SUMMARY
    assert m.next_step() == st.SECURE_BOOT
    m.step = st.SECURE_BOOT
    assert m.back_step() == st.SUMMARY
    assert m.next_step() is None


def test_a_probe_that_answers_only_on_the_disk_step_still_stops_it(fake_env):
    # the gap (owner 21 Dec): language and summary went by before any answer; the disk step's own probe
    # said Secure Boot is on, and nothing looked at it again
    m = model(probed=False)
    m.step = st.SUMMARY
    assert m.next_step() == st.DISK
    m.step = st.DISK
    m.apply_probe(probe_json(True))
    m.disk_index = 0
    assert m.next_step() == st.SECURE_BOOT
    m.step = st.SECURE_BOOT
    assert m.back_step() == st.SUMMARY


@pytest.mark.asyncio
async def test_on_the_disk_step_the_late_answer_brings_the_screen_up_by_itself(fake_env, monkeypatch, tmp_path):
    probe = tmp_path / "probe.json"
    probe.write_text(probe_json(True))
    monkeypatch.setenv("FAKE_PROBE_JSON", str(probe))
    monkeypatch.setenv("FAKE_PROBE_DELAY", "1")
    app = InstallerApp(Paths.from_environment(), start_jobs=False)
    async with app.run_test(size=SIZE) as pilot:
        m = app.model
        m.username, m.password, m.confirm, m.hostname = "maria", "secret-pass-1", "secret-pass-1", "maria-pc"
        await app.go(st.SUMMARY)
        app.go_next()
        await pilot.pause()
        assert m.step == st.DISK and m.probing
        await wait_for(pilot, lambda: m.step == st.SECURE_BOOT, what="the Secure Boot screen", timeout=10)


@pytest.mark.asyncio
async def test_the_install_never_starts_with_secure_boot_on(fake_env, monkeypatch, tmp_path):
    app = InstallerApp(Paths.from_environment(), start_jobs=False)
    async with app.run_test(size=SIZE) as pilot:
        m = app.model
        m.apply_probe(probe_json(True))
        m.disk_index, m.mode = 0, "whole"
        await app.go(st.CONFIRM)
        app.install()
        await wait_for(pilot, lambda: m.step == st.SECURE_BOOT, what="the Secure Boot screen")
        await pilot.pause(0.3)
        assert "backend " not in fake_env["calls"].read_text()


async def secure_boot_screen(pilot, app):
    await wait_for(pilot, lambda: app.model.probe_result.ok, what="probe")
    await pilot.press("enter")                      # language: Next
    await wait_for(pilot, lambda: app.model.step == st.SECURE_BOOT, what="Secure Boot step")
    return " ".join(re.sub("[│╭╮╰╯─]", " ", screen_text(app)).split())   # the box wraps its lines


@pytest.mark.asyncio
@pytest.mark.parametrize("nvidia, broadcom_wl", [(False, False), (True, True)])
async def test_one_text_for_every_pc_back_and_restart_only(fake_env, monkeypatch, tmp_path, nvidia, broadcom_wl):
    probe = tmp_path / "probe.json"
    probe.write_text(probe_json(True, nvidia=nvidia, broadcom_wl=broadcom_wl))
    monkeypatch.setenv("FAKE_PROBE_JSON", str(probe))
    monkeypatch.setenv("RONINOS_FIRMWARE_SETUP_COMMAND", f"{APP_FAKES / 'fake-reboot'} --firmware-setup")
    app = InstallerApp(Paths.from_environment())
    async with app.run_test(size=SIZE) as pilot:
        text = await secure_boot_screen(pilot, app)
        for words in ("Turn off Secure Boot to install RoninOS", "RoninOS needs Secure Boot turned off",
                      "Restart PC", "Secure Boot", "Disabled", "start from this USB stick again"):
            assert words in text
        for words in ("Nvidia", "Broadcom", "WiFi", "continue", "Continue", "later"):
            assert words not in text
        assert not app.screen.query("#next")
        assert {b.id for b in app.screen.query("Button")} == {"back", "firmware"}
        await pilot.press("enter")                  # Enter restarts into the settings, never goes on
        await wait_for(pilot, lambda: "reboot --firmware-setup" in fake_env["calls"].read_text(),
                       what="restart into the firmware settings")
        assert app.model.step == st.SECURE_BOOT
        await pilot.click("#back")
        await wait_for(pilot, lambda: app.model.step == st.LANGUAGE, what="back to the language")


@pytest.mark.asyncio
async def test_a_pc_that_cant_open_its_settings_from_here_is_told_how(fake_env, monkeypatch, tmp_path):
    probe = tmp_path / "probe.json"
    probe.write_text(probe_json(True))
    monkeypatch.setenv("FAKE_PROBE_JSON", str(probe))
    monkeypatch.setenv("RONINOS_FIRMWARE_SETUP_COMMAND", "false")
    app = InstallerApp(Paths.from_environment())
    async with app.run_test(size=SIZE) as pilot:
        await secure_boot_screen(pilot, app)
        await pilot.click("#firmware")
        await wait_for(pilot, lambda: any("press the settings key" in n.message for n in app._notifications),
                       what="the notice")
        assert app.model.step == st.SECURE_BOOT
