"""A PC whose only disk is too small: the installer says so and how much RoninOS needs, instead of
"No disk found... connect the disk you want to use" (audit 18 Dec: 32 GB eMMC laptops)."""
import json

import pytest

from conftest import FIXTURES
from helpers import screen_text
from roninos_installer_tui import probe as pr
from roninos_installer_tui import state as st
from roninos_installer_tui.app import InstallerApp
from roninos_installer_tui.paths import Paths

pytestmark = pytest.mark.asyncio


def small_probe():
    probe = json.loads((FIXTURES / "probe.json").read_text())
    probe["disks"] = []
    probe["tooSmall"] = [{"path": "/dev/mmcblk0", "model": "BJTD4R", "size": 31_268_536_320}]
    return json.dumps(probe)


async def test_a_disk_too_small_is_named_with_what_roninos_needs(fake_env):
    r = pr.parse_probe(small_probe())
    assert [(d.model, d.size) for d in r.too_small] == [("BJTD4R", 31_268_536_320)]
    app = InstallerApp(Paths.from_environment(), start_jobs=False)
    async with app.run_test(size=(120, 40)) as pilot:
        app.model.apply_probe(small_probe())
        await app.go(st.DISK)
        await pilot.pause()
        text = screen_text(app)
        assert "too small" in text and "BJTD4R" in text and "31 GB" in text and "43 GB" in text
        assert "No disk found" not in text
