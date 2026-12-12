"""Small looks the owner asked for."""
import pytest

from conftest import FIXTURES
from helpers import wait_for
from roninos_installer_tui.app import InstallerApp
from roninos_installer_tui.paths import Paths

pytestmark = pytest.mark.asyncio


async def test_a_focused_red_button_has_no_block_behind_it(fake_env):
    app = InstallerApp(Paths.from_environment(), countdown=1)
    async with app.run_test(size=(120, 36)) as pilot:
        await app.go("summary")
        await pilot.pause()
        yes = app.screen.query_one("#next")
        yes.focus()
        await pilot.pause()
        assert yes.has_focus
        assert yes.styles.background.hex == "#000000"     # only the outline lights up


async def test_the_tip_text_is_centred(fake_env, monkeypatch):
    monkeypatch.setenv("RONINOS_INSTALL_BACKEND", str(FIXTURES.parent / "fakes" / "slow-backend"))
    monkeypatch.setenv("SLOW_GATE", "/nonexistent")
    app = InstallerApp(Paths.from_environment(), countdown=1)
    async with app.run_test(size=(120, 36)) as pilot:
        m = app.model
        m.set_username("maria"); m.password = m.confirm = "correct horse battery"
        await app.go("disk"); app.probe_disks()
        await wait_for(pilot, lambda: m.disks, what="disks")
        m.choose_disk(1)
        await app.go("confirm")
        app.install()
        await wait_for(pilot, lambda: m.step == "installing", what="installing")
        await pilot.pause()
        tip = app.screen.query_one("#tip")
        line = next(l for l in tip.render_lines(tip.region.reset_offset)  # noqa
                    if "Tip" in "".join(s.text for s in l))
        text = "".join(s.text for s in line).strip().strip("│")     # inside the box's border
        left = len(text) - len(text.lstrip()); right = len(text) - len(text.rstrip())
        assert abs(left - right) <= 2, repr(text)


async def test_the_summary_box_is_centred(fake_env):
    app = InstallerApp(Paths.from_environment(), countdown=1)
    async with app.run_test(size=(120, 36)) as pilot:
        await app.go("summary")
        await pilot.pause()
        box, page = app.screen.query_one("#summary").region, app.screen.query_one("#footer").region
        assert abs((box.x + box.width / 2) - (page.x + page.width / 2)) <= 1


async def test_the_summary_title_is_centred(fake_env):
    app = InstallerApp(Paths.from_environment(), countdown=1)
    async with app.run_test(size=(120, 36)) as pilot:
        await app.go("summary")
        await pilot.pause()
        title = app.screen.query_one("#title")
        line = "".join(s.text for s in title.render_lines(title.region.reset_offset)[0])
        left, right = len(line) - len(line.lstrip()), len(line) - len(line.rstrip())
        assert "Does everything look right?" in line and abs(left - right) <= 1, repr(line)
