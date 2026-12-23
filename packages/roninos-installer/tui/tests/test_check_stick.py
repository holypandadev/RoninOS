"""The stick is read and checked in the background as soon as the installer opens (owner 23 Dec: faster installs)."""
import pytest

from helpers import wait_for
from roninos_installer_tui.app import InstallerApp
from roninos_installer_tui.paths import Paths


@pytest.mark.asyncio
async def test_the_check_starts_with_the_installer(fake_env):
    app = InstallerApp(Paths.from_environment())
    async with app.run_test(size=(120, 36)) as pilot:
        await wait_for(pilot, lambda: "check stick" in fake_env["calls"].read_text(), what="the check")
        assert app.model.step == "language"


@pytest.mark.asyncio
async def test_a_check_that_cannot_start_does_not_stop_the_installer(fake_env, monkeypatch):
    monkeypatch.setenv("RONINOS_INSTALL_CHECK_COMMAND", "/nonexistent/check")
    app = InstallerApp(Paths.from_environment())
    async with app.run_test(size=(120, 36)) as pilot:
        await wait_for(pilot, lambda: "probe" in fake_env["calls"].read_text(), what="the disk probe")
        await pilot.pause()
        assert app.model.step == "language"


def test_it_asks_for_the_service_as_the_live_user():
    assert Paths().check == ["sudo", "-n", "systemctl", "start", "--no-block", "roninos-install-check.service"]
