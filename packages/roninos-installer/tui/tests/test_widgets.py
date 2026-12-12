from pathlib import Path

import pytest
from rich.text import Text
from textual.widgets import Static
from textual_image.widget import SixelImage, TGPImage

from roninos_installer_tui.paths import Paths
from roninos_installer_tui.widgets import RED, logo_widget

LOGO = Path(__file__).resolve().parents[2] / "data" / "roninos-logo.png"


@pytest.mark.parametrize("method, kind", [("sixel", SixelImage), ("tgp", TGPImage)])
def test_terminals_that_draw_pictures_show_the_real_logo(method, kind):
    w = logo_widget(str(LOGO), method)
    assert isinstance(w, kind) and w.id == "logo"


@pytest.mark.parametrize("method, path", [("", str(LOGO)), ("sixel", "/nonexistent/logo.png")])
def test_other_terminals_show_the_name_in_red_never_squares(method, path):
    w = logo_widget(path, method)
    assert isinstance(w, Static) and w.id == "logo"
    t = w.renderable
    assert t.plain == "RoninOS" and RED.lower() in str(t.style).lower()


def test_the_package_ships_the_logo_picture_and_installer_finds_it():
    assert LOGO.read_bytes()[:8] == b"\x89PNG\r\n\x1a\n"
    assert Paths().logo == "/usr/share/roninos-installer/roninos-logo.png"
    assert Paths.from_environment({"RONINOS_INSTALLER_LOGO": "/x.png"}).logo == "/x.png"


@pytest.mark.asyncio
@pytest.mark.parametrize("method, kind", [("sixel", SixelImage), ("", Static)])
async def test_every_screen_starts_with_the_logo(fake_env, monkeypatch, method, kind):
    from roninos_installer_tui.app import InstallerApp
    monkeypatch.setenv("RONINOS_INSTALLER_LOGO", str(LOGO))
    app = InstallerApp(Paths.from_environment(), countdown=1, logo_method=method)
    async with app.run_test(size=(120, 36)) as pilot:
        await pilot.pause()
        assert isinstance(app.screen.query_one("#logo"), kind)


def test_the_steps_are_dots_only_the_current_one_red():
    from roninos_installer_tui.widgets import step_dots
    t = step_dots(2, 7)
    assert t.plain == "● ● ● ● ● ● ●"
    assert [str(s.style) for s in t.spans][1] == RED
