"""PCs with an Nvidia card and Secure Boot on are asked to turn Secure Boot off (Nvidia's driver needs it off)."""
import json
import re

import pytest

from conftest import APP_FAKES
from helpers import screen_text, wait_for
from roninos_installer_tui import probe as pr
from roninos_installer_tui import state as st
from roninos_installer_tui.app import InstallerApp
from roninos_installer_tui.paths import Paths


def probe_json(nvidia, secure_boot, broadcom_wl=False):
    return json.dumps({"minRoninOS": 40 << 30, "disks": [], "nvidia": nvidia, "broadcomWl": broadcom_wl,
                       "secureBoot": secure_boot})


def model(nvidia=True, secure_boot=True, probed=True, broadcom_wl=False):
    m = st.Model(Paths.from_environment())
    if probed:
        m.apply_probe(probe_json(nvidia, secure_boot, broadcom_wl))
    return m


def test_the_probe_answer_says_nvidia_and_secure_boot():
    r = pr.parse_probe(probe_json(True, True))
    assert (r.nvidia, r.secure_boot) == (True, True)
    r = pr.parse_probe(json.dumps({"minRoninOS": 1, "disks": []}))   # an older probe: nothing to ask
    assert (r.nvidia, r.secure_boot) == (False, False)


def test_asked_right_after_the_language_then_never_again(fake_env):
    m = model()
    assert m.next_step() == st.SECURE_BOOT
    m.step = st.SECURE_BOOT
    assert m.back_step() == st.LANGUAGE
    assert m.next_step() == st.KEYBOARD
    m.step = st.SUMMARY
    assert m.next_step() == st.DISK


def test_asked_before_the_disk_when_the_probe_was_still_running_after_the_language(fake_env):
    m = model(probed=False)
    assert m.next_step() == st.KEYBOARD
    m.apply_probe(probe_json(True, True))
    m.step = st.SUMMARY
    assert m.next_step() == st.SECURE_BOOT
    m.step = st.SECURE_BOOT
    assert m.back_step() == st.SUMMARY
    assert m.next_step() == st.DISK


@pytest.mark.parametrize("nvidia, secure_boot", [(True, False), (False, True), (False, False)])
def test_not_asked_without_both_nvidia_and_secure_boot_on(fake_env, nvidia, secure_boot):
    m = model(nvidia, secure_boot)
    assert m.next_step() == st.KEYBOARD
    m.step = st.SUMMARY
    assert m.next_step() == st.DISK


@pytest.mark.asyncio
async def test_the_screen_explains_it_and_can_restart_into_the_pc_settings(fake_env, monkeypatch, tmp_path):
    probe = tmp_path / "probe.json"
    probe.write_text(probe_json(True, True))
    monkeypatch.setenv("FAKE_PROBE_JSON", str(probe))
    monkeypatch.setenv("RONINOS_FIRMWARE_SETUP_COMMAND", f"{APP_FAKES / 'fake-reboot'} --firmware-setup")
    app = InstallerApp(Paths.from_environment())
    async with app.run_test(size=(120, 36)) as pilot:
        await wait_for(pilot, lambda: app.model.probe_result.ok, what="probe")
        await pilot.press("enter")                      # language: Next
        await wait_for(pilot, lambda: app.model.step == st.SECURE_BOOT, what="Secure Boot step")
        text = screen_text(app)
        for words in ("Nvidia", "Secure Boot", "Disabled", "kept off"):
            assert words in text
        firmware, back, cont = (app.screen.query_one(f"#{i}") for i in ("firmware", "back", "next"))
        assert str(firmware.label) == "Restart PC" and "Restart PC" in text
        middle = firmware.region.x + firmware.region.width / 2
        page = app.screen.query_one("#footer").region
        assert abs(middle - (page.x + page.width / 2)) <= 1          # centred between Back and Continue
        await pilot.click("#firmware")
        await wait_for(pilot, lambda: "reboot --firmware-setup" in fake_env["calls"].read_text(),
                       what="restart into the firmware settings")


def test_the_probe_answer_says_broadcom_wl():
    assert pr.parse_probe(probe_json(False, True, broadcom_wl=True)).broadcom_wl is True
    assert pr.parse_probe(json.dumps({"minRoninOS": 1, "disks": []})).broadcom_wl is False


def test_a_broadcom_wifi_card_with_secure_boot_on_is_asked_too(fake_env):
    m = model(nvidia=False, broadcom_wl=True)
    assert m.next_step() == st.SECURE_BOOT
    m = model(nvidia=False, secure_boot=False, broadcom_wl=True)
    assert m.next_step() == st.KEYBOARD


async def secure_boot_screen_text(fake_env, monkeypatch, tmp_path, nvidia, broadcom_wl):
    probe = tmp_path / "probe.json"
    probe.write_text(probe_json(nvidia, True, broadcom_wl))
    monkeypatch.setenv("FAKE_PROBE_JSON", str(probe))
    app = InstallerApp(Paths.from_environment())
    async with app.run_test(size=(120, 36)) as pilot:
        await wait_for(pilot, lambda: app.model.probe_result.ok, what="probe")
        await pilot.press("enter")                      # language: Next
        await wait_for(pilot, lambda: app.model.step == st.SECURE_BOOT, what="Secure Boot step")
        return " ".join(re.sub("[│╭╮╰╯─]", " ", screen_text(app)).split())   # the box wraps its lines


@pytest.mark.asyncio
async def test_the_screen_speaks_of_the_wifi_for_a_broadcom_card(fake_env, monkeypatch, tmp_path):
    text = await secure_boot_screen_text(fake_env, monkeypatch, tmp_path, nvidia=False, broadcom_wl=True)
    for words in ("Turn off Secure Boot for your WiFi", "Broadcom", "WiFi does not work", "Restart PC"):
        assert words in text
    assert "Nvidia" not in text


@pytest.mark.asyncio
async def test_the_screen_names_both_when_both_need_it(fake_env, monkeypatch, tmp_path):
    text = await secure_boot_screen_text(fake_env, monkeypatch, tmp_path, nvidia=True, broadcom_wl=True)
    for words in ("Turn off Secure Boot for your drivers", "Nvidia", "Broadcom", "WiFi does not work", "games run slowly"):
        assert words in text
