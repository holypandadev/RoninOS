"""From the USB the installer opens first; "Try RoninOS first" leaves it for the live desktop."""
import pytest

from helpers import screen_text, wait_for
from roninos_installer_tui.app import InstallerApp
from roninos_installer_tui.paths import Paths

pytestmark = pytest.mark.asyncio


async def test_opened_by_the_usb_it_offers_to_try_roninos_first(fake_env, monkeypatch):
    monkeypatch.setenv("RONINOS_INSTALLER_FIRST", "1")
    app = InstallerApp(Paths.from_environment())
    async with app.run_test(size=(120, 36)) as pilot:
        await wait_for(pilot, lambda: app.model.step == "language", what="welcome")
        await pilot.pause()
        assert "Try RoninOS first" in screen_text(app)
        b, footer = app.screen.query_one("#try").region, app.screen.query_one("#footer").region
        assert b.x == footer.x                       # on the left, where Back sits on other screens
        await pilot.click("#try")
        await wait_for(pilot, lambda: app.return_code is not None, what="the installer to close")
        assert app.return_code == 0


async def test_opened_from_the_desktop_it_does_not(fake_env, monkeypatch):
    monkeypatch.delenv("RONINOS_INSTALLER_FIRST", raising=False)
    app = InstallerApp(Paths.from_environment())
    async with app.run_test(size=(120, 36)) as pilot:
        await pilot.pause()
        assert "Try RoninOS first" not in screen_text(app)


async def test_in_text_mode_there_is_no_desktop_to_try(fake_env, monkeypatch):
    # safe graphics, or no graphics driver: the installer runs on the text console, with no
    # desktop behind it (audit 18 Dec: the safe graphics entry left a black screen)
    monkeypatch.setenv("RONINOS_INSTALLER_FIRST", "1")
    monkeypatch.setenv("RONINOS_INSTALLER_TEXT", "1")
    app = InstallerApp(Paths.from_environment())
    async with app.run_test(size=(120, 36)) as pilot:
        await wait_for(pilot, lambda: app.model.step == "language", what="welcome")
        await pilot.pause()
        assert "Try RoninOS first" not in screen_text(app)
