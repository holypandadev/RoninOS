"""From the USB the installer opens first; "Try RoninOS first" leaves it for the live desktop."""
import pytest

from helpers import screen_text, wait_for
from roninos_installer_tui.app import InstallerApp
from roninos_installer_tui.paths import Paths

pytestmark = pytest.mark.asyncio


async def test_opened_by_the_usb_it_offers_to_try_roninos_first(fake_env, monkeypatch):
    monkeypatch.setenv("RONINOS_INSTALLER_FIRST", "1")
    app = InstallerApp(Paths.from_environment(), countdown=1)
    async with app.run_test(size=(120, 36)) as pilot:
        await wait_for(pilot, lambda: app.model.step == "language", what="welcome")
        await pilot.pause()
        assert "Try RoninOS first" in screen_text(app)
        b, footer = app.screen.query_one("#try").region, app.screen.query_one("#footer").region
        assert abs((b.x + b.width / 2) - (footer.x + footer.width / 2)) <= 1   # centred, like Restart PC
        await pilot.click("#try")
        await wait_for(pilot, lambda: app.return_code is not None, what="the installer to close")
        assert app.return_code == 0


async def test_opened_from_the_desktop_it_does_not(fake_env, monkeypatch):
    monkeypatch.delenv("RONINOS_INSTALLER_FIRST", raising=False)
    app = InstallerApp(Paths.from_environment(), countdown=1)
    async with app.run_test(size=(120, 36)) as pilot:
        await pilot.pause()
        assert "Try RoninOS first" not in screen_text(app)
