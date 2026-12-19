import os
import re
import stat

import pytest
from textual.widgets import Input, Static

from conftest import APP_FIXTURES, FIXTURES, HERE
from helpers import PASSWORD, screen_text, type_text, wait_for
from roninos_installer_tui.app import InstallerApp
from roninos_installer_tui.paths import Paths
from roninos_installer_tui import probe as pr

pytestmark = pytest.mark.asyncio
SIZE = (120, 36)


def note(app, field):
    return str(app.screen.query_one(f"#{field}-note", Static).render()).strip()


def make_app(**kw):
    return InstallerApp(Paths.from_environment(), **kw)


async def walk_to_summary(app, pilot, seen):
    """Language (Spanish, Spain) → keyboard → time zone → account; leaves the app on the summary."""
    m = app.model
    assert m.step == "language"
    seen.append(screen_text(app))
    assert "Welcome to RoninOS" in seen[-1] and "Step" not in seen[-1]   # dots only, no "Step N of 7"
    await type_text(pilot, "españa")
    await pilot.pause()
    assert m.locale == "es_ES.UTF-8"
    await pilot.press("enter")
    await wait_for(pilot, lambda: m.step == "keyboard", what="keyboard step")
    assert (m.layout, m.variant) == ("es", "")
    seen.append(screen_text(app))
    assert "Your keyboard" in seen[-1] and app.model.dot == 2
    await pilot.press("enter")
    await wait_for(pilot, lambda: m.step == "timezone", what="time zone step")
    # chosen from the language, never looked up online: geoip sent the person's address to a
    # third party without saying so (audit 18 Dec)
    assert m.timezone == "Europe/Madrid"
    await pilot.pause()
    seen.append(screen_text(app))
    assert "Madrid" in seen[-1] and "Detected automatically" not in seen[-1]
    calls = open(os.environ["FAKE_CALLS"]).read()   # the disk probe ran: the file is there
    assert "probe" in calls and "--timezone-guess" not in calls
    await pilot.press("enter")
    await wait_for(pilot, lambda: m.step == "account", what="account step")
    await type_text(pilot, "maria")
    assert m.hostname == "maria-pc"
    await pilot.press("tab")                  # the computer name, filled in from the user name
    assert app.focused.id == "hostname"
    await pilot.press("tab")
    await type_text(pilot, PASSWORD)
    await pilot.press("tab")
    await type_text(pilot, PASSWORD[:-1])
    await pilot.pause()
    assert "Not the same yet" in screen_text(app)
    await type_text(pilot, PASSWORD[-1])
    await pilot.pause()
    seen.append(screen_text(app))
    assert "They match" in seen[-1]
    await pilot.press("enter")
    await wait_for(pilot, lambda: m.step == "summary", what="summary step")
    seen.append(screen_text(app))
    text = seen[-1]
    assert "Does everything look right?" in text
    for value in ("Español (España)", "Spanish", "Madrid", "maria", "maria-pc", "••••"):
        assert value in text, value


async def finish_install(app, pilot, seen, env):
    m = app.model
    await wait_for(pilot, lambda: m.step == "done", what="done step")
    await wait_for(pilot, lambda: "RoninOS is installed." in screen_text(app), what="done screen drawn")
    seen.append(screen_text(app))
    assert "RoninOS is installed." in seen[-1] and "take out the USB stick when the screen goes dark" in seen[-1]
    assert "Remove the USB stick." not in seen[-1]   # the live system runs from it until the restart (review 17 Dec)
    assert "Restarting in" not in seen[-1]              # no countdown: the person restarts
    assert "It took " in seen[-1] and app.model.install_seconds is not None   # how long the install took
    await pilot.pause(1.5)
    assert "reboot" not in env["calls"].read_text()
    assert app.focused.id == "restart"
    await pilot.press("enter")
    await wait_for(pilot, lambda: "reboot now" in env["calls"].read_text(), what="restart")
    saved = env["saved"].read_text()
    assert (env["saved"].parent / "saved.conf.mode").read_text().strip() == "600"
    assert os.listdir(env["runtime"]) == []          # config file and its folder are gone
    return dict(line.split("=", 1) for line in saved.splitlines())


def assert_password_hidden(env, seen):
    assert PASSWORD not in env["calls"].read_text()
    for text in seen:
        assert PASSWORD not in text
        assert PASSWORD[:8] not in text


async def test_walk_whole_disk(fake_env, monkeypatch):
    seen = []
    app = make_app()
    async with app.run_test(size=SIZE) as pilot:
        await walk_to_summary(app, pilot, seen)
        await pilot.click("#next")                         # "Yes"
        await wait_for(pilot, lambda: app.model.step == "disk" and app.model.disks, what="disks")
        await pilot.pause()
        seen.append(screen_text(app))
        assert "Samsung 980 PRO" in seen[-1] and "Seagate Barracuda" in seen[-1] and "Unnamed disk" in seen[-1]
        await pilot.click("#disk-1")
        assert app.model.disk.path == "/dev/sda"
        await pilot.press("enter")
        await wait_for(pilot, lambda: app.model.step == "confirm", what="confirm step")
        seen.append(screen_text(app))
        assert "Everything on Seagate Barracuda (2 TB, sda) will be erased" in seen[-1]
        assert "Erase and install" in seen[-1] and "Go back" in seen[-1]
        await pilot.click("#next")
        await wait_for(pilot, lambda: app.model.step in ("installing", "done"), what="install start")
        cfg = await finish_install(app, pilot, seen, fake_env)
    assert cfg == {"DISK": "/dev/sda", "MODE": "whole", "USERNAME": "maria", "PASSWORD": PASSWORD,
                   "HOSTNAME": "maria-pc", "LOCALE": "es_ES.UTF-8", "KEYBOARD_LAYOUT": "es",
                   "KEYBOARD_VARIANT": "", "TIMEZONE": "Europe/Madrid"}
    calls = fake_env["calls"].read_text()
    assert "probe --keyboard es" in calls
    assert "backend --config " in calls
    assert_password_hidden(fake_env, seen)


async def test_walk_alongside_with_split(fake_env, monkeypatch):
    seen = []
    app = make_app()
    m = app.model
    async with app.run_test(size=SIZE) as pilot:
        await walk_to_summary(app, pilot, seen)
        await pilot.press("enter")                        # "Yes" is the default
        await wait_for(pilot, lambda: m.step == "disk" and m.disks, what="disks")
        await pilot.press("enter")                        # first disk, the one with Windows
        await wait_for(pilot, lambda: m.step == "how", what="how step")
        seen.append(screen_text(app))
        assert "Install alongside Windows" in seen[-1] and "Use a whole disk" in seen[-1]
        assert m.mode == "alongside"
        await pilot.press("enter")
        await wait_for(pilot, lambda: m.step == "split", what="split step")
        b = m.bounds
        start = m.windows_size
        assert start == b.suggested
        await pilot.press("right", "right", "right")
        assert m.windows_size == start + 3 * 10**9
        await pilot.press("shift+left")
        assert m.windows_size == start - 7 * 10**9
        await pilot.press("end")
        assert m.windows_size == b.max_windows
        await pilot.press("home")
        assert m.windows_size == b.min_windows
        split = app.screen.query_one("#split")
        width = split.content_region.width
        await pilot.click("#split", offset=(1 + width * 3 // 4, 2))
        assert abs(m.windows_size - b.clamp(b.total * 0.75)) <= 12 * 10**9
        await pilot.click("#split", offset=(1, 2))         # far left: clamped to Windows' minimum
        assert m.windows_size == b.min_windows
        await pilot.press("right")
        chosen = m.windows_size
        seen.append(screen_text(app))
        assert f"{chosen // 10**9} GB" in seen[-1] and "RoninOS needs at least" in seen[-1]
        await pilot.press("enter")
        await wait_for(pilot, lambda: m.step == "confirm", what="confirm step")
        seen.append(screen_text(app))
        ronin = (b.total - chosen) // 10**9
        assert f"Windows 11 will shrink to {chosen // 10**9} GB and RoninOS will use {ronin} GB" in seen[-1]
        assert "on Samsung 980 PRO (1 TB, nvme0n1)." in seen[-1]
        await pilot.click("#next")                          # "Install"
        cfg = await finish_install(app, pilot, seen, fake_env)
    assert cfg["MODE"] == "alongside" and cfg["WINDOWS_SIZE"] == str(chosen) and cfg["DISK"] == "/dev/nvme0n1"
    assert_password_hidden(fake_env, seen)


async def test_walk_free_space_next_to_another_linux(fake_env, monkeypatch):
    monkeypatch.setenv("FAKE_PROBE_JSON", str(FIXTURES / "probe-free.json"))
    seen = []
    app = make_app()
    m = app.model
    async with app.run_test(size=SIZE) as pilot:
        await walk_to_summary(app, pilot, seen)
        await pilot.press("enter")
        await wait_for(pilot, lambda: m.step == "disk" and m.disks, what="disks")
        await pilot.press("enter")                        # first disk: Linux and 120 GB free
        await wait_for(pilot, lambda: m.step == "how", what="how step")
        await pilot.pause()
        seen.append(screen_text(app))
        assert "Kingston KC3000 (1 TB, nvme1n1) has 120 GB of free space." in seen[-1]
        assert "Use the free space" in seen[-1] and "Use a whole disk" in seen[-1]
        assert "alongside Windows" not in seen[-1]
        assert m.mode == "free"
        await pilot.press("enter")
        await wait_for(pilot, lambda: m.step == "confirm", what="confirm step")
        await pilot.pause()
        seen.append(screen_text(app))
        assert "RoninOS will use the 120 GB of free space on Kingston KC3000 (1 TB, nvme1n1)." in seen[-1]
        assert "Nothing else on the disk is changed." in seen[-1]
        assert "Erase" not in seen[-1]
        await pilot.click("#next")                          # "Install"
        cfg = await finish_install(app, pilot, seen, fake_env)
    assert cfg["MODE"] == "free" and cfg["DISK"] == "/dev/nvme1n1" and "WINDOWS_SIZE" not in cfg
    assert_password_hidden(fake_env, seen)


async def test_windows_with_free_space_offers_all_three(fake_env, monkeypatch):
    monkeypatch.setenv("FAKE_PROBE_JSON", str(FIXTURES / "probe-free.json"))
    app = make_app()
    m = app.model
    async with app.run_test(size=SIZE) as pilot:
        await app.go("disk")
        await wait_for(pilot, lambda: m.disks, what="disks")
        m.choose_disk(2)
        await app.go("how")
        await pilot.pause()
        text = screen_text(app)
        assert "We found Windows 11 on Samsung 980 PRO" in text
        assert "Install alongside Windows" in text and "Use the free space" in text and "Use a whole disk" in text
        assert m.mode == "free"


async def jump_to_confirm(app, pilot, disk_index=1):
    """Fills the answers directly and goes to the confirm screen of the given disk."""
    m = app.model
    m.set_username("maria")
    m.password = m.confirm = PASSWORD
    await app.go("disk")
    await wait_for(pilot, lambda: m.disks, what="disks")
    m.choose_disk(disk_index)
    await app.go("confirm")
    await pilot.pause()


async def test_done_screen_says_what_did_not_go_in(fake_env, monkeypatch):
    """A part that could not go in (Nvidia's driver) is said on the last screen, not only in the log (audit 19 Dec)."""
    monkeypatch.setenv("FAKE_MODE", "note")
    app = make_app()
    async with app.run_test(size=SIZE) as pilot:
        await jump_to_confirm(app, pilot)
        await pilot.click("#next")
        await wait_for(pilot, lambda: app.model.step == "done", what="done step")
        await wait_for(pilot, lambda: "RoninOS is installed." in screen_text(app), what="done screen drawn")
        text = screen_text(app)
        assert "NVIDIA's driver could not be installed" in text and "RoninHub" in text
        # the button gets its focus once the screen is mounted, which can come after the text is drawn
        await wait_for(pilot, lambda: app.focused is not None and app.focused.id == "restart",
                       what="Restart focused")


async def test_failure_shows_message_and_log_then_try_again(fake_env, monkeypatch):
    monkeypatch.setenv("FAKE_MODE", "fail")
    app = make_app()
    async with app.run_test(size=SIZE) as pilot:
        await jump_to_confirm(app, pilot)
        await pilot.click("#next")
        await wait_for(pilot, lambda: app.model.step == "failed", what="failed step")
        await pilot.pause()
        text = screen_text(app)
        assert "The installation didn't finish" in text
        assert "The disk could not be written to." in text
        assert "mkfs: cannot write to /dev/sdz" in text
        assert os.listdir(fake_env["runtime"]) == []
        probes = fake_env["calls"].read_text().count("probe \n")
        await pilot.click("#next")                          # "Try again"
        await wait_for(pilot, lambda: app.model.step == "disk", what="disk step")
        await wait_for(pilot, lambda: fake_env["calls"].read_text().count("probe \n") == probes + 1,
                       what="probe again")


async def test_closing_after_a_failure_is_not_an_installer_that_could_not_start(fake_env, monkeypatch):
    # the text console's session counts exits other than 0 and CLOSED_AFTER_FAILURE as an installer
    # that could not start: "Close" three times said so, and waited 30 s (Fable 18 Dec)
    from roninos_installer_tui.app import CLOSED_AFTER_FAILURE
    assert CLOSED_AFTER_FAILURE not in (0, 1)
    monkeypatch.setenv("FAKE_MODE", "fail")
    app = make_app()
    async with app.run_test(size=SIZE) as pilot:
        await jump_to_confirm(app, pilot)
        await pilot.click("#next")
        await wait_for(pilot, lambda: app.model.step == "failed", what="failed step")
        await pilot.pause()
        await pilot.click("#back")                          # "Close"
        await wait_for(pilot, lambda: app.return_code is not None, what="the installer to close")
    assert app.return_value == CLOSED_AFTER_FAILURE      # what main() returns as the exit status


@pytest.mark.parametrize("mode,message", [
    ("cancel", "The installer didn't get permission to make changes, so nothing was changed."),
    ("crash", "The installation stopped unexpectedly."),
])
async def test_backend_refused_or_crashed_removes_config(fake_env, monkeypatch, mode, message):
    monkeypatch.setenv("FAKE_MODE", mode)
    app = make_app()
    async with app.run_test(size=SIZE) as pilot:
        await jump_to_confirm(app, pilot)
        await pilot.click("#next")
        await wait_for(pilot, lambda: app.model.step == "failed", what="failed step")
        await pilot.pause()
        assert message in screen_text(app)
        assert os.listdir(fake_env["runtime"]) == []


async def test_backend_missing_removes_config(fake_env, monkeypatch, tmp_path):
    monkeypatch.setenv("RONINOS_INSTALL_BACKEND", str(tmp_path / "nothing-here"))
    app = make_app()
    async with app.run_test(size=SIZE) as pilot:
        await jump_to_confirm(app, pilot)
        await pilot.click("#next")
        await wait_for(pilot, lambda: app.model.step == "failed", what="failed step")
        assert os.listdir(fake_env["runtime"]) == []


async def test_no_disk_then_look_again(fake_env, monkeypatch):
    monkeypatch.setenv("FAKE_PROBE_JSON", str(APP_FIXTURES / "probe-empty.json"))
    app = make_app()
    async with app.run_test(size=SIZE) as pilot:
        await app.go("disk")
        await wait_for(pilot, lambda: not app.model.probing, what="probe")
        await pilot.pause()
        text = screen_text(app)
        assert "No disk found" in text and "Look again" in text
        await pilot.press("enter")
        assert app.model.step == "disk"                     # nothing to go on with
        monkeypatch.setenv("FAKE_PROBE_JSON", str(FIXTURES / "probe.json"))
        await pilot.click("#look-again")
        await wait_for(pilot, lambda: app.model.disks, what="disks after looking again")
        await pilot.pause()
        assert "Samsung 980 PRO" in screen_text(app)


async def test_probe_ending_while_the_disk_screen_redraws(fake_env, monkeypatch):
    # The probe can end while "Looking for disks" is still being drawn: the
    # screen must not then look for a "Look again" button it never drew.
    monkeypatch.setenv("FAKE_PROBE_JSON", str(APP_FIXTURES / "probe-empty.json"))
    app = make_app()
    async with app.run_test(size=SIZE) as pilot:
        await app.go("disk")
        await wait_for(pilot, lambda: not app.model.probing, what="probe")
        await pilot.pause()
        screen = app.screen
        area = screen.query_one("#disk-area")
        mount = area.mount

        def mount_while_probe_ends(*widgets, **kw):
            app.model.probing = False
            return mount(*widgets, **kw)

        app.model.probing = True
        monkeypatch.setattr(area, "mount", mount_while_probe_ends)
        worker = screen.run_worker(screen._rebuild(), group="rebuild")
        await worker.wait()
        assert worker.error is None


async def test_hibernated_windows_disables_alongside(fake_env, monkeypatch):
    monkeypatch.setenv("FAKE_PROBE_JSON", str(FIXTURES / "probe-hibernated.json"))
    app = make_app()
    m = app.model
    async with app.run_test(size=SIZE) as pilot:
        await app.go("disk")
        await wait_for(pilot, lambda: m.disks, what="disks")
        await pilot.press("enter")
        await wait_for(pilot, lambda: m.step == "how", what="how step")
        await pilot.pause()
        text = screen_text(app)
        assert "Windows is not fully shut down. Start Windows, turn off Fast Startup" in text
        assert m.mode == "whole"
        await pilot.click("#mode-alongside")
        await pilot.press("up")
        assert m.mode == "whole"
        await pilot.press("enter")
        await wait_for(pilot, lambda: m.step == "confirm", what="confirm step")
        await pilot.pause()
        # the longer disk title (with its device) wraps the line elsewhere: compare the words
        assert "including Windows 11 and your files" in " ".join(re.sub(r"[│╭╮╰╯─]", " ", screen_text(app)).split())


async def test_not_enough_room_offers_only_whole_disk(fake_env, monkeypatch):
    monkeypatch.setenv("FAKE_PROBE_JSON", str(FIXTURES / "probe-nospace.json"))
    app = make_app()
    async with app.run_test(size=SIZE) as pilot:
        await app.go("disk")
        await wait_for(pilot, lambda: app.model.disks, what="disks")
        await app.go("how")
        await pilot.pause()
        assert "There isn't enough free space in Windows to put RoninOS next to it." in screen_text(app)
        assert app.model.mode == "whole"


async def test_quit_refused_while_installing_and_bar_only_goes_up(fake_env, monkeypatch):
    gate = fake_env["tmp"] / "gate"
    monkeypatch.setenv("RONINOS_INSTALL_BACKEND", str(HERE / "fakes" / "slow-backend"))
    monkeypatch.setenv("SLOW_GATE", str(gate))
    app = make_app()
    async with app.run_test(size=SIZE) as pilot:
        await jump_to_confirm(app, pilot)
        await pilot.click("#next")
        await wait_for(pilot, lambda: app.model.percent == 40, what="progress 40")
        await pilot.pause(0.2)
        assert app.model.percent == 40                       # the later "30" didn't move it back
        bar = app.screen.query_one("#progress")
        assert bar.percent == 40
        text = screen_text(app)
        assert "40%" in text and "Copying the system" in text
        await pilot.press("ctrl+q")
        await pilot.press("ctrl+c")
        await pilot.press("escape")
        await pilot.pause()
        assert app.is_running and app.model.step == "installing"
        assert "Please wait" in screen_text(app)
        gate.touch()
        await wait_for(pilot, lambda: app.model.step == "done", what="done")
        # Let the last screen finish mounting before the test closes the app.
        await wait_for(pilot, lambda: app.focused is not None and app.focused.id == "restart",
                       what="Restart now focused")


async def test_account_problems_shown(fake_env):
    app = make_app()
    async with app.run_test(size=SIZE) as pilot:
        await app.go("account")
        await type_text(pilot, "Root")
        await pilot.pause()
        assert note(app, "username") == "Use lowercase letters, numbers, - and _, and start with a letter."
        assert app.screen.query_one("#username-note").region.height == 2     # wraps, not cut
        await pilot.press("enter")
        await pilot.pause()
        assert app.model.step == "account"
        text = screen_text(app)
        assert "Choose a password." in text
        await pilot.press("backspace", "backspace", "backspace", "backspace")
        await type_text(pilot, "root")
        await pilot.pause()
        assert note(app, "username") == "This name is already used by the system. Pick another one."
        await pilot.press("backspace", "backspace", "backspace", "backspace")
        await type_text(pilot, "audio")                   # a group of the system's own
        await pilot.pause()
        assert note(app, "username") == "This name is already used by the system. Pick another one."
        await app.go("account")
        await pilot.pause()
        await pilot.click("#hostname")
        await pilot.press("end")
        await type_text(pilot, "-")
        await pilot.pause()
        assert app.model.hostname_edited


async def test_lists_filter_as_you_type(fake_env):
    app = make_app()
    async with app.run_test(size=SIZE) as pilot:
        await app.go("keyboard")
        await pilot.click("#search")
        await type_text(pilot, "dvorak")
        await pilot.pause()
        options = app.screen.query_one("#choices")
        assert options.option_count > 1
        names = [str(options.get_option_at_index(i).prompt).lower() for i in range(options.option_count)]
        assert all("dvorak" in n for n in names), names
        assert "dvorak" in app.model.keyboard_name.lower()
        await type_text(pilot, "zzzzqq")
        await pilot.pause()
        assert "Nothing matches your search." in screen_text(app)
        await app.go("timezone")
        await pilot.click("#search")
        await type_text(pilot, "tokyo")
        await pilot.pause()
        assert app.model.timezone == "Asia/Tokyo"
        assert "UTC+9" in screen_text(app)


async def test_click_list_item_selects_without_leaving(fake_env):
    app = make_app()
    async with app.run_test(size=SIZE) as pilot:
        await app.go("language")
        options = app.screen.query_one("#choices")
        before = app.model.locale
        await pilot.click("#choices", offset=(5, 2))
        await pilot.pause()
        assert app.model.step == "language"
        assert app.model.locale != before or options.highlighted is not None


async def test_back_buttons_and_escape(fake_env):
    app = make_app()
    async with app.run_test(size=SIZE) as pilot:
        await app.go("timezone")
        await pilot.press("escape")
        assert app.model.step == "keyboard"
        await pilot.click("#back")
        assert app.model.step == "language"
        await app.go("summary")
        await pilot.click("#back")                           # "No, change it"
        assert app.model.step == "language"


async def test_progress_news_while_the_next_screen_is_still_opening(fake_env):
    """The install's last line can arrive between switching to a screen and that screen being built."""
    app = make_app()
    async with app.run_test(size=SIZE) as pilot:
        await app.go("account")
        for step in ("done", "summary", "installing"):
            app.go(step)              # not awaited: the screen is not built yet
            app.sync_screen()         # must not fail
            await pilot.pause()
        assert app.is_running


async def test_the_first_key_or_click_tells_the_screen_helper_someone_is_here(fake_env, monkeypatch, tmp_path):
    # until then roninos-installer-one-screen tries each screen in turn (Fable 18 Dec)
    flag = tmp_path / "input"
    monkeypatch.setenv("RONINOS_INSTALLER_INPUT", str(flag))
    app = make_app()
    async with app.run_test(size=SIZE) as pilot:
        await pilot.pause()
        assert not flag.exists()
        await pilot.press("down")
        await wait_for(pilot, lambda: flag.exists(), what="the file the first key makes")
    flag.unlink()
    app = make_app()
    async with app.run_test(size=SIZE) as pilot:
        await pilot.pause()
        await pilot.click("#next")
        await wait_for(pilot, lambda: flag.exists(), what="the file the first click makes")


async def test_a_short_password_is_allowed_with_a_hint(fake_env):
    # owner 18 Dec: "recomienda uno largo, pero no obligues a poner uno largo"
    app = make_app()
    async with app.run_test(size=SIZE) as pilot:
        await app.go("account")
        await type_text(pilot, "tester")
        app.screen.query_one("#password", Input).focus()
        await type_text(pilot, "abc")
        await pilot.pause()
        assert note(app, "password") == "A longer password is safer: 12 characters or more."
        app.screen.query_one("#confirm", Input).focus()
        await type_text(pilot, "abc")
        await pilot.pause()
        assert app.model.password_problem == "" and app.model.passwords_match, app.model.password
        await pilot.press("enter")
        await wait_for(pilot, lambda: app.model.step != "account",
                       what=f"the step after the account ({app.model.username_problem!r} {app.model.hostname_problem!r})")


async def test_enter_on_the_disk_step_never_goes_back(fake_env, monkeypatch):
    # owner 18 Dec: on his PC the disks took a while to show; Enter then went Back (the only button
    # with focus while "Looking for disks" showed), so he had to click Next with the mouse
    monkeypatch.setenv("FAKE_PROBE_JSON", str(FIXTURES / "probe.json"))
    monkeypatch.setenv("FAKE_PROBE_DELAY", "3")
    app = make_app()
    async with app.run_test(size=SIZE) as pilot:
        await app.go("account")
        await app.go("disk")
        await pilot.pause()
        assert app.model.probing
        await pilot.press("enter")
        await pilot.pause()
        assert app.model.step == "disk"
        await wait_for(pilot, lambda: app.model.disks, what="the disks", timeout=15)
        await wait_for(pilot, lambda: app.focused is not None and app.focused.id == "disks", what="the disk list focused")
        await pilot.press("enter")
        await wait_for(pilot, lambda: app.model.step == "how", what="the next step")


async def test_the_summary_says_where_the_nvidia_driver_comes_from(fake_env, monkeypatch):
    # owner 18 Dec: he expected Nvidia's driver installed by the installer; it says so, and what it needs:
    # 620 is on the USB stick (owner 19 Dec), 580 comes from the internet
    app = make_app()
    async with app.run_test(size=SIZE) as pilot:
        app.model.probe_result = pr.parse_probe('{"minRoninOS": 1, "disks": [], "nvidia": true, "nvidiaDriver": "nvidia"}')
        await app.go("summary")
        await pilot.pause()
        assert "NVIDIA, installed with RoninOS" in screen_text(app) and "internet" not in screen_text(app)
        app.model.probe_result = pr.parse_probe('{"minRoninOS": 1, "disks": [], "nvidia": true, "nvidiaDriver": "nvidia-legacy"}')
        await app.go("summary")
        await pilot.pause()
        assert "NVIDIA, downloaded while it installs (needs internet)" in screen_text(app)
        app.model.probe_result = pr.parse_probe('{"minRoninOS": 1, "disks": [], "nvidia": false, "nvidiaDriver": ""}')
        await app.go("summary")
        await pilot.pause()
        assert "NVIDIA" not in screen_text(app)
