"""A Windows locked with BitLocker cannot be shrunk: the installer says why "alongside Windows" is
missing and how to get it, instead of offering only to erase the disk with no word (review 17 Dec)."""
import json

import pytest

from conftest import FIXTURES
from helpers import screen_text, wait_for
from roninos_installer_tui import state as st
from roninos_installer_tui.app import InstallerApp
from roninos_installer_tui.paths import Paths

pytestmark = pytest.mark.asyncio


def bitlocker_probe(tmp_path):
    probe = json.loads((FIXTURES / "probe.json").read_text())
    d = probe["disks"][0]
    d["windows"] = None
    d["contents"] = ["BitLocker"]
    d["freeSpace"], d["freeUsable"] = 0, False
    path = tmp_path / "probe-bitlocker.json"
    path.write_text(json.dumps(probe))
    return path


async def test_a_bitlocker_disk_says_why_windows_cannot_stay_and_what_to_do(fake_env, monkeypatch):
    monkeypatch.setenv("FAKE_PROBE_JSON", str(bitlocker_probe(fake_env["tmp"])))
    m = st.Model(Paths.from_environment())
    m.apply_probe(bitlocker_probe(fake_env["tmp"]).read_text())
    m.choose_disk(0)
    assert "BitLocker" in m.bitlocker_note and "turn off" in m.bitlocker_note
    m.mode = "free"                     # RoninOS goes in free space: nothing is said about making room
    assert m.bitlocker_note == ""
    m.mode = "whole"
    m.choose_disk(1)
    assert m.bitlocker_note == ""

    app = InstallerApp(Paths.from_environment(), start_jobs=False)
    async with app.run_test(size=(120, 40)) as pilot:
        app.model.apply_probe(bitlocker_probe(fake_env["tmp"]).read_text())
        app.model.choose_disk(0)
        await app.go(st.CONFIRM)
        await pilot.pause()
        text = screen_text(app)
        assert "BitLocker" in text and "Erase and install" in text
