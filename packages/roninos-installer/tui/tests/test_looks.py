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


async def test_the_keyboard_list_has_room_without_a_test_box(fake_env):
    app = InstallerApp(Paths.from_environment(), countdown=1)
    async with app.run_test(size=(128, 36)) as pilot:       # about a 1280x720 screen in foot
        await app.go("keyboard")
        await pilot.pause()
        assert not app.screen.query("#kbtest")
        assert app.screen.query_one("#choices").region.height >= 10


async def test_computer_name_sits_beside_the_user_name(fake_env):
    app = InstallerApp(Paths.from_environment(), countdown=1)
    async with app.run_test(size=(128, 36)) as pilot:
        await app.go("account")
        await pilot.pause()
        user, host = (app.screen.query_one(i).region for i in ("#username", "#hostname"))
        pw, confirm = (app.screen.query_one(i).region for i in ("#password", "#confirm"))
        assert host.y == user.y and host.x > user.x
        assert (user.x, host.x) == (pw.x, confirm.x)            # same columns as the passwords
        assert host.y + host.height <= 36                        # on the screen


async def test_every_button_is_the_same_size(fake_env, monkeypatch):
    monkeypatch.setenv("RONINOS_INSTALLER_FIRST", "1")
    app = InstallerApp(Paths.from_environment(), countdown=1)
    widths = set()
    async with app.run_test(size=(128, 36)) as pilot:
        m = app.model
        m.set_username("maria"); m.password = m.confirm = "correct horse battery"
        await app.go("disk"); app.probe_disks()
        await wait_for(pilot, lambda: m.disks, what="disks")
        m.choose_disk(1)
        for step in ("language", "keyboard", "account", "summary", "disk", "confirm", "failed", "done"):
            await app.go(step)
            await pilot.pause()
            widths |= {(step, b.region.width) for b in app.screen.query("Button") if b.display and b.region.width}
    assert len({w for _, w in widths}) == 1, sorted(widths)
