"""PCs with an Nvidia card and Secure Boot on are asked to turn Secure Boot off (Nvidia's driver needs it off)."""
import json

import pytest

from conftest import APP_FAKES
from helpers import screen_text, wait_for
from roninos_installer_tui import probe as pr
from roninos_installer_tui import state as st
from roninos_installer_tui.app import InstallerApp
from roninos_installer_tui.paths import Paths


def probe_json(nvidia, secure_boot):
    return json.dumps({"minRoninOS": 40 << 30, "disks": [], "nvidia": nvidia, "secureBoot": secure_boot})


def model(nvidia=True, secure_boot=True, probed=True):
    m = st.Model(Paths.from_environment())
    if probed:
        m.apply_probe(probe_json(nvidia, secure_boot))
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
    app = InstallerApp(Paths.from_environment(), countdown=1)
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
