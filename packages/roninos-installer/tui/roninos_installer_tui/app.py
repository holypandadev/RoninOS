"""RoninOS installer: one question per screen, full screen, in the terminal."""
import asyncio
import json
import os
import subprocess
import sys
import time
from typing import Optional

from rich.table import Table
from rich.text import Text
from textual import events, on, work
from textual.app import App, ComposeResult
from textual.binding import Binding
from textual.containers import Center, Horizontal, Vertical
from textual.screen import Screen
from textual.widgets import Button, Input, Static
from textual.widgets.option_list import Option

from . import probe as pr
from . import regional
from . import state as st
from . import validation as v
from .config import ConfigError, remove_config, write_config
from .paths import Paths
from .progress import Eta, ProgressParser, took_text
from .widgets import (AMBER, GREEN, GREY, GREY_DIM, RED, RED_SOFT, WHITE, Card, CardList, ChoiceList,
                      ProgressLine, SplitBar, image_method, logo_widget, step_dots)

NO_PERMISSION = "The installer didn't get permission to make changes, so nothing was changed."
STOPPED = "The installation stopped unexpectedly."
NOT_STARTED = "The installer couldn't start."
PLEASE_WAIT = "RoninOS is being installed. Please wait until it finishes."

TIPS = (
    Text.assemble("To open apps, press the ", ("Super", f"bold {WHITE}"),
                  " key (the Windows key) and type the name."),
    Text.assemble("Find and install new apps in ", ("RoninHub", f"bold {WHITE}"), "."),
    Text.assemble(("RoninHub", f"bold {WHITE}"), " also keeps your apps and RoninOS up to date."),
)


class StepScreen(Screen):
    """Logo and step dots on top, the question in the middle, Back / Next at the bottom."""

    title_text = ""
    subtitle_text = ""
    eyebrow_text = ""
    back_label = "Back"
    next_label = "Next"
    show_back = True
    show_footer = True
    centered = False
    extra_buttons = ()            # (id, label) pairs shown left of Next
    show_next = True              # False: no Next; the extra buttons take its place, on the right

    BINDINGS = [Binding("escape", "back", show=False)]
    # With nothing else to focus (the disks still being looked for), Enter is Next, never Back (owner
    # 18 Dec: Enter on the disk step went back). Screens that focus something themselves still do.
    AUTO_FOCUS = "#next"

    @property
    def model(self) -> st.Model:
        return self.app.model

    def compose(self) -> ComposeResult:
        with Vertical(id="page", classes="centered" if self.centered else ""):
            with Vertical(id="header"):
                with Center(id="logo-row"):
                    yield logo_widget(self.app.paths.logo, self.app.logo_method)
                yield Static(step_dots(self.model.dot, st.STEP_COUNT), id="steps")
            with Vertical(id="body"):
                if self.eyebrow_text:
                    yield Static(self.eyebrow_text, classes="eyebrow")
                yield Static(self.title_text, id="title", classes="title")
                if self.subtitle_text:
                    yield Static(self.subtitle_text, id="subtitle", classes="subtitle")
                yield from self.content()
            if self.show_footer:
                with Horizontal(id="footer"):
                    if not self.show_back and self.extra_buttons:    # the extra button takes Back's place
                        for button_id, label in self.extra_buttons:
                            yield Button(label, id=button_id, classes="ghost extra")
                        yield Static(classes="spacer")
                    else:
                        back = Button(self.back_label, id="back", classes="ghost")
                        if not self.show_back:
                            back.visible = False    # keeps its room
                        yield back
                        yield Static(classes="spacer")
                        if self.extra_buttons and self.show_next:    # centred between Back and Next
                            for button_id, label in self.extra_buttons:
                                yield Button(label, id=button_id, classes="ghost extra")
                            yield Static(classes="spacer")
                    if self.show_next:
                        yield Button(self.next_label, id="next", classes="primary")
                    else:
                        for button_id, label in self.extra_buttons:
                            yield Button(label, id=button_id, classes="primary")

    def content(self) -> ComposeResult:
        return iter(())

    def sync(self):
        """Called when the model changed behind the screen's back (probe, guess, progress)."""

    def action_back(self):
        self.app.go_back()

    def action_next(self):
        self.app.go_next()

    @on(Button.Pressed, "#back")
    def _back_pressed(self):
        self.action_back()

    @on(Button.Pressed, "#next")
    def _next_pressed(self):
        self.action_next()


class ListStepScreen(StepScreen):
    """A long list that filters as you type into the search box above it."""

    placeholder = "Search…"
    BINDINGS = [
        Binding("up", "list('cursor_up')", show=False),
        Binding("down", "list('cursor_down')", show=False),
        Binding("pageup", "list('page_up')", show=False),
        Binding("pagedown", "list('page_down')", show=False),
    ]

    def items(self):
        """[(key, prompt Text, search text)]"""
        raise NotImplementedError

    def current_key(self) -> str:
        raise NotImplementedError

    def choose(self, key: str):
        raise NotImplementedError

    def below_list(self) -> ComposeResult:
        return iter(())

    def content(self) -> ComposeResult:
        yield Input(placeholder=self.placeholder, id="search", classes="search")
        yield ChoiceList(id="choices")
        yield Static("Nothing matches your search.", id="empty")
        yield from self.below_list()

    def on_mount(self):
        self._all = self.items()
        self._fill("")
        self.query_one("#search", Input).focus()

    def _fill(self, query: str):
        choices = self.query_one("#choices", ChoiceList)
        shown = [(k, p) for k, p, s in self._all if regional.matches(s, query)]
        self._shown = [k for k, _ in shown]
        choices.clear_options()
        choices.add_options([Option(p, id=k) for k, p in shown])
        empty = self.query_one("#empty", Static)
        empty.display = not shown
        choices.display = bool(shown)
        if not shown:
            return
        current = self.current_key()
        index = self._shown.index(current) if current in self._shown else 0
        choices.highlighted = index
        self.call_after_refresh(self._show_highlight)
        if self._shown[index] != current:
            self.choose(self._shown[index])
            self.sync()

    def _show_highlight(self):
        """Puts the chosen line in the middle of the list, not at its edge."""
        choices = self.query_one("#choices", ChoiceList)
        if choices.highlighted is None:
            return
        target = max(0, choices.highlighted - choices.scrollable_content_region.height // 2)
        choices.scroll_to(y=target, animate=False)

    @on(Input.Changed, "#search")
    def _search(self, event: Input.Changed):
        self._fill(event.value)

    @on(ChoiceList.OptionHighlighted, "#choices")
    def _highlighted(self, event: ChoiceList.OptionHighlighted):
        if event.option.id and event.option.id != self.current_key():
            self.choose(event.option.id)
            self.sync()

    @on(ChoiceList.Submitted)
    @on(Input.Submitted)
    def _submit(self, event):
        event.stop()
        self.action_next()

    def action_list(self, what: str):
        choices = self.query_one("#choices", ChoiceList)
        if choices.display:
            getattr(choices, f"action_{what}")()


class LanguageScreen(ListStepScreen):
    eyebrow_text = "Hello · Hola · Olá · Bonjour · Hallo · Ciao"
    title_text = "Welcome to RoninOS"
    subtitle_text = "Choose your language"
    placeholder = "Search languages…"
    show_back = False

    @property
    def extra_buttons(self):
        # opened by the USB stick before the desktop: the person may only want to look around
        # not on the text console (no graphics): there is no desktop to try
        return (("try", "Try RoninOS first"),) if self.app.paths.first and not self.app.paths.text else ()

    @on(Button.Pressed, "#try")
    def _try_pressed(self):
        self.app.exit(0)   # the live desktop starts next (roninos-installer-session)

    def items(self):
        return [(l.locale, Text(l.name), l.search) for l in self.model.languages]

    def current_key(self):
        return self.model.locale

    def choose(self, key):
        self.model.choose_language(key)


class KeyboardScreen(ListStepScreen):
    title_text = "Your keyboard"
    subtitle_text = "We picked one to match your language. Change it if yours is different."
    placeholder = "Search keyboards…"

    def items(self):
        return [(k.key, Text(k.name), f"{k.name} {k.layout} {k.variant}") for k in self.model.keyboards]

    def current_key(self):
        return self.model.keyboard_key

    def choose(self, key):
        # in Hyprland the keyboard changes at once; in cage (from the USB) only on going on: go_next
        if self.model.choose_keyboard(key) and not self.app.paths.restart_dir:
            self.app.apply_keyboard()


class TimezoneScreen(ListStepScreen):
    title_text = "Where are you?"
    subtitle_text = "We use it to set the clock. Search for your city."
    placeholder = "Search cities or countries…"

    def items(self):
        out = []
        for z in self.model.zones:
            prompt = Text.assemble(z.city, ("  " + z.country, GREY) if z.country else "")
            out.append((z.id, prompt, z.search))
        return out

    def current_key(self):
        return self.model.timezone

    def choose(self, key):
        self.model.choose_timezone(key)

    def below_list(self):
        yield Static(id="clock")

    def on_mount(self):
        # ListStepScreen.on_mount runs too: Textual calls the handlers of base classes by itself.
        self.sync()
        self.set_interval(15, self.sync)

    def sync(self):
        clock = self.query("#clock")
        if not clock:
            return
        now, offset = self.model.local_time()
        t = Text.assemble(("Local time  ", GREY), (now, f"bold {WHITE}"), (f"  {offset}", GREY),
                          ("  ·  ", GREY_DIM), (self.model.zone_label(), WHITE))
        clock.first().update(t)


class AccountScreen(StepScreen):
    title_text = "Create your account"
    subtitle_text = "You'll use it to sign in to your PC."

    def content(self):
        m = self.model
        with Horizontal(id="name-row", classes="pair"):
            with Vertical(classes="field left"):
                yield Static("User name", classes="label")
                yield Input(m.username, placeholder="for example: maria", id="username", max_length=64)
                yield Static(id="username-note", classes="note")
            with Vertical(classes="field"):
                yield Static("Computer name", classes="label")
                yield Input(m.hostname, placeholder="for example: maria-pc", id="hostname", max_length=80)
                yield Static(id="hostname-note", classes="note")
        with Horizontal(id="password-row", classes="pair"):
            with Vertical(classes="field left"):
                yield Static("Password", classes="label")
                yield Input(m.password, password=True, id="password")
                yield Static(id="password-note", classes="note")
            with Vertical(classes="field"):
                yield Static("Confirm password", classes="label")
                yield Input(m.confirm, password=True, id="confirm")
                yield Static(id="confirm-note", classes="note")

    def on_mount(self):
        self.attempted = False
        self.sync()
        self.query_one("#username", Input).focus()

    @on(Input.Changed)
    def _changed(self, event: Input.Changed):
        m = self.model
        if event.input.id == "username":
            m.set_username(event.value)
            host = self.query_one("#hostname", Input)
            if host.value != m.hostname:
                with host.prevent(Input.Changed):
                    host.value = m.hostname
        elif event.input.id == "password":
            m.password = event.value
        elif event.input.id == "confirm":
            m.confirm = event.value
        elif event.input.id == "hostname":
            if event.value != m.hostname:
                m.set_hostname_by_user(event.value)
        self.sync()

    def _note(self, wid: str, text: str, style: str):
        self.query_one(f"#{wid}-note", Static).update(Text(text, style=style))

    def sync(self):
        m, show = self.model, self.attempted
        problem = m.username_problem
        self._note("username", problem if problem and (m.username or show) else "", AMBER)
        problem = m.password_problem
        if problem and (m.password or show):
            self._note("password", problem, AMBER)
        else:
            self._note("password", v.password_hint(m.password), GREY)
        if m.confirm or show:
            if m.passwords_match:
                self._note("confirm", "✓ They match", GREEN)
            else:
                self._note("confirm", "Not the same yet", AMBER)
        else:
            self._note("confirm", "", GREY)
        problem = m.hostname_problem
        if problem and (m.hostname or show):
            self._note("hostname", problem, AMBER)
        elif m.hostname and not m.hostname_edited:
            self._note("hostname", "Suggested from your user name. You can change it.", GREY)
        else:
            self._note("hostname", "", GREY)

    @on(Input.Submitted)
    def _submit(self, event):
        event.stop()
        self.action_next()

    def action_next(self):
        m = self.model
        if m.account_ready:
            self.app.go_next()
            return
        self.attempted = True
        self.sync()
        for wid, bad in (("username", m.username_problem), ("password", m.password_problem),
                         ("confirm", not m.passwords_match), ("hostname", m.hostname_problem)):
            if bad:
                self.query_one(f"#{wid}", Input).focus()
                break


class SummaryScreen(StepScreen):
    title_text = "Does everything look right?"
    back_label = "No, change it"
    next_label = "Yes"

    def content(self):
        m = self.model
        now, offset = m.local_time()
        grid = Table.grid(padding=(0, 4))
        grid.add_column(style=GREY, no_wrap=True)
        grid.add_column(style=f"bold {WHITE}")
        for label, value in (("Language", m.language_name), ("Keyboard", m.keyboard_name),
                             ("Time zone", f"{m.zone_label()} ({offset})"), ("User name", m.username),
                             ("Password", "••••••••"), ("Computer name", m.hostname)):
            grid.add_row(label, value)
        # Nvidia's driver comes with the install (owner 18 Dec): 620 or 580, both from the USB stick
        # (owner 19 and 21 Dec). Said before it starts
        r = m.probe_result
        if r.nvidia_driver and not r.secure_boot:
            grid.add_row("Graphics driver", "NVIDIA, installed with RoninOS")
        yield Center(Static(grid, id="summary", classes="box"), id="summary-row")

    def on_mount(self):
        self.query_one("#next", Button).focus()

    def action_back(self):
        self.app.go(st.ACCOUNT)

    @on(Button.Pressed, "#back")
    def _back_pressed(self, event):
        event.prevent_default()   # not the base class's Back
        self.app.go(st.LANGUAGE)


class SecureBootScreen(StepScreen):
    """Any PC with Secure Boot on: RoninOS doesn't install until it is off (owner 21 Dec). No going past it."""
    title_text = "Turn off Secure Boot to install RoninOS"
    show_next = False
    extra_buttons = (("firmware", "Restart PC"),)
    AUTO_FOCUS = "#firmware"

    def content(self):
        steps = Text.assemble(
            "Secure Boot is on. RoninOS needs Secure Boot turned off to install, and kept off.\n\n",
            ("How to turn it off\n", f"bold {WHITE}"),
            "1. Choose ", ("Restart PC", "bold"), ". Your PC restarts into its settings (BIOS or UEFI).\n",
            "2. Find ", ("Secure Boot", "bold"), ", often under Boot or Security, and set it to ",
            ("Disabled", "bold"), ".\n",
            "3. Save, exit, and start from this USB stick again.")
        steps.stylize(WHITE, 0, steps.plain.index("How to"))
        yield Static(steps, id="secure-boot-box", classes="box")

    def action_next(self):
        pass                             # Enter on nothing else: never past this step

    @on(Button.Pressed, "#firmware")
    def _firmware_pressed(self):
        self.app.restart_to_firmware()


class DiskScreen(StepScreen):
    title_text = "Where should we install RoninOS?"
    BINDINGS = [Binding("enter", "next", show=False)]

    def content(self):
        yield Static("Choose the disk.", id="subtitle", classes="subtitle")
        yield Vertical(id="disk-area")

    def __init__(self):
        super().__init__()
        self._lock = asyncio.Lock()

    def on_mount(self):
        self.sync()

    def sync(self):
        self.run_worker(self._rebuild(), group="rebuild")

    async def _rebuild(self):
        async with self._lock:
            if not self.is_mounted:
                return
            m = self.model
            area = self.query_one("#disk-area", Vertical)
            await area.remove_children()
            self.query_one("#subtitle", Static).display = bool(m.disks)
            area.set_class(not m.disks, "empty")
            if m.disks:
                cards = [Card(str(i), pr.disk_name(d), pr.disk_detail(d), pr.human_size(d.size), id=f"disk-{i}")
                         for i, d in enumerate(m.disks)]
                cl = CardList(cards, str(m.disk_index), id="disks")
                await area.mount(cl)
                cl.focus()
                return
            # Read once: the probe can end while this is drawn, and its own redraw follows.
            probing = m.probing
            if probing:
                head, more = "Looking for disks…", "This takes a moment."
            elif m.probe_result.too_small and not m.probe_error:
                d = m.probe_result.too_small[0]
                head = "Your disk is too small for RoninOS"
                more = (f"{d.model or 'The disk'} has {pr.human_size(d.size)}; RoninOS needs at least "
                        f"{pr.gb(-(-m.probe_result.min_ronin // pr.GB) * pr.GB)}. Connect a bigger disk, then look again.")
            else:
                head = m.probe_error or "No disk found"
                more = ("Connect the disk you want to use, then look again. A disk inside the PC that is not "
                        "found may need its storage mode set to AHCI in the firmware settings (Intel RST or VMD).")
            widgets = [Static(Text(head, style=f"bold {WHITE}"), classes="nodisk-title"),
                       Static(Text(more, style=GREY))]
            if not probing:
                widgets.append(Center(Button("Look again", id="look-again", classes="ghost")))
            await area.mount(Vertical(*widgets, id="nodisk", classes="box"))
            if not probing:
                self.query_one("#look-again", Button).focus()

    @on(CardList.Chosen, "#disks")
    def _chosen(self, event: CardList.Chosen):
        self.model.choose_disk(int(event.key))

    @on(Button.Pressed, "#look-again")
    def _look_again(self, event):
        event.stop()
        self.app.probe_disks()

    def action_next(self):
        if self.model.disk:
            self.app.go_next()


class HowScreen(StepScreen):
    title_text = "Where should RoninOS go?"
    BINDINGS = [Binding("enter", "next", show=False)]

    def content(self):
        m = self.model
        if m.windows:
            found = f"We found {m.windows.name} on {pr.disk_title(m.disk)}."
        else:
            found = f"{pr.disk_title(m.disk)} has {pr.gb(m.free_space)} of free space."
        yield Static(found, id="subtitle", classes="subtitle")
        cards = []
        if m.free_allowed:
            cards.append(Card("free", "Use the free space",
                              f"Keep everything on the disk. RoninOS goes in the {pr.gb(m.free_space)} not in use.",
                              id="mode-free"))
        if m.windows:
            problem = m.alongside_problem
            cards.append(Card("alongside", "Install alongside Windows",
                              "Keep Windows and your files. Choose which one to start each time you turn on the PC.",
                              note=problem, enabled=not problem, id="mode-alongside"))
        cards.append(Card("whole", "Use a whole disk", "Erase one disk completely and put only RoninOS on it.",
                          id="mode-whole"))
        yield CardList(cards, m.mode, id="modes")
        if m.bitlocker_note:
            yield Static(Text(m.bitlocker_note, style="#e3a7a6"), id="bitlocker-note")

    def on_mount(self):
        self.query_one("#modes").focus()

    @on(CardList.Chosen, "#modes")
    def _chosen(self, event):
        self.model.choose_mode(event.key)


class SplitScreen(StepScreen):
    title_text = "How much space for each?"
    subtitle_text = "Windows keeps all its files. You can't go below what Windows already uses."
    BINDINGS = [Binding("enter", "next", show=False)]

    def content(self):
        m = self.model
        yield SplitBar(m, id="split")
        with Horizontal(id="split-legend"):
            yield Static(Text(f"{m.windows.name} uses {pr.human_size(m.disk.used)}", style=GREY), id="win-used")
            yield Static(Text(f"RoninOS needs at least {pr.human_size(m.probe_result.min_ronin)}", style=GREY),
                         id="ronin-min")
        yield Static(Text.assemble(("← →", f"bold {WHITE}"), (" 1 GB    ", GREY),
                                   ("Shift + ← →", f"bold {WHITE}"), (" 10 GB    ", GREY),
                                   ("or click and drag the bar", GREY)), id="split-hint")

    def on_mount(self):
        self.query_one("#split").focus()


class ConfirmScreen(StepScreen):
    title_text = "Last step before installing"
    back_label = "Go back"

    @property
    def next_label(self):
        return "Erase and install" if self.model.mode == "whole" else "Install"

    def content(self):
        m = self.model
        if m.mode == "alongside":
            main = Text.assemble(
                f"{m.windows.name} will shrink to ", (pr.gb(m.windows_size), "bold"),
                " and RoninOS will use ", (pr.gb(m.ronin_size), "bold"), f" on {pr.disk_title(m.disk)}.")
            small = ("Your Windows files are kept. Still, back up anything important first — "
                     "a power cut while resizing can damage data.")
        elif m.mode == "free":
            main = Text(f"RoninOS will use the {pr.gb(m.free_space)} of free space on {pr.disk_title(m.disk)}.")
            small = "Nothing else on the disk is changed. Still, back up anything important first."
        else:
            gone = f"{m.windows.name} and your files." if m.windows else "your files."
            main = Text.assemble(("Everything", "bold"), " on ", (pr.disk_title(m.disk), "bold"),
                                 f" will be erased, including {gone}")
            small = "This can't be undone. Back up anything important first."
        if m.bitlocker_note:
            small = m.bitlocker_note + "\n\n" + small
        main.stylize(WHITE)
        yield Static(Text.assemble(main, "\n\n", (small, "#e3a7a6")), id="confirm-box")

    def on_mount(self):
        # Enter installs (owner 19 Dec: with Go back focused, Enter after choosing the disk went back);
        # the red box above already says what is erased
        self.query_one("#next", Button).focus()

    def action_next(self):
        self.app.install()


class InstallingScreen(StepScreen):
    title_text = "Installing RoninOS"
    subtitle_text = "This doesn't take long. You can leave the PC alone."
    show_footer = False
    centered = True
    BINDINGS = [Binding("escape", "nothing", show=False)]

    def content(self):
        with Center():
            yield ProgressLine(id="progress")
        yield Static(id="phase")
        yield Static(id="eta")
        with Center():
            yield Static(id="tip", classes="box")
        yield Static(id="wait")

    def on_mount(self):
        self.tip = 0
        self.sync()
        self._show_tip()
        self.set_interval(self.app.tip_seconds, self._next_tip)
        self.set_interval(5, self.sync)

    def _show_tip(self):
        tip = Text.assemble(("Tip", f"bold {RED_SOFT}"), "  ", TIPS[self.tip], justify="center")
        self.query_one("#tip", Static).update(tip)

    def _next_tip(self):
        self.tip = (self.tip + 1) % len(TIPS)
        self._show_tip()

    def action_nothing(self):
        self.show_wait()

    def show_wait(self):
        """Someone tried to close the installer: say why it stays."""
        self.query_one("#wait", Static).update(Text(PLEASE_WAIT, style=RED_SOFT))

    def sync(self):
        m = self.model
        self.query_one("#progress", ProgressLine).set_percent(m.percent)
        self.query_one("#phase", Static).update(
            Text.assemble((f"{m.percent}%", f"bold {WHITE}"), ("  ·  ", GREY_DIM), (m.phase, GREY)))
        self.query_one("#eta", Static).update(Text(self.app.eta.text(m.percent, time.monotonic()), style=GREY))


# "Close" after a failed install: not an installer that could not start, which the text console's
# session counts (roninos-installer-session: three of those say so and wait, audit 18 Dec)
CLOSED_AFTER_FAILURE = 3


class FailedScreen(StepScreen):
    title_text = "The installation didn't finish"
    back_label = "Close"
    next_label = "Try again"
    BINDINGS = [Binding("escape", "nothing", show=False)]

    def content(self):
        m = self.model
        yield Static(Text(m.failure, style=f"bold {WHITE}"), id="failure")
        if m.log_tail:
            yield Static("Details", classes="label")
            yield Static(Text(m.log_tail, style=GREY, no_wrap=True, overflow="ellipsis"), id="log", classes="box")

    def on_mount(self):
        self.query_one("#next", Button).focus()

    def action_nothing(self):
        pass

    def action_back(self):
        self.app.exit(CLOSED_AFTER_FAILURE)

    def action_next(self):
        self.app.try_again()


class DoneScreen(StepScreen):
    title_text = "RoninOS is installed."
    subtitle_text = "Restart now, and take out the USB stick when the screen goes dark."
    show_footer = False
    centered = True
    BINDINGS = [Binding("escape", "nothing", show=False)]

    def content(self):
        yield Static(id="took")
        yield Static(id="notes")
        with Center():
            yield Button("Restart now", id="restart", classes="primary")

    def on_mount(self):
        self.sync()
        self.query_one("#restart", Button).focus()

    def sync(self):
        if self.app.rebooting:
            text = Text("Restarting…", style=GREY)
        elif self.model.install_seconds is not None:
            text = Text(took_text(self.model.install_seconds), style=GREY)
        else:
            text = Text("")
        self.query_one("#took", Static).update(text)
        self.query_one("#notes", Static).update(Text("\n".join(self.model.notes)))

    @on(Button.Pressed, "#restart")
    def _restart(self, event):
        event.stop()
        self.app.restart_now()
        self.sync()

    def action_nothing(self):
        pass


SCREENS = {
    st.LANGUAGE: LanguageScreen, st.KEYBOARD: KeyboardScreen, st.TIMEZONE: TimezoneScreen,
    st.ACCOUNT: AccountScreen, st.SUMMARY: SummaryScreen, st.SECURE_BOOT: SecureBootScreen, st.DISK: DiskScreen, st.HOW: HowScreen,
    st.SPLIT: SplitScreen, st.CONFIRM: ConfirmScreen, st.INSTALLING: InstallingScreen,
    st.FAILED: FailedScreen, st.DONE: DoneScreen,
}


class InstallerApp(App):
    CSS_PATH = "installer.tcss"
    TITLE = "Install RoninOS"
    ENABLE_COMMAND_PALETTE = False
    BINDINGS = [
        Binding("ctrl+q", "quit", show=False, priority=True),
        Binding("ctrl+c", "quit", show=False, priority=True),
    ]

    def __init__(self, paths: Paths = None, tip_seconds: float = 8, start_jobs: bool = True,
                 logo_method: str = ""):
        super().__init__()
        self.paths = paths or Paths.from_environment()
        self.logo_method = logo_method   # "sixel", "tgp" or "": see widgets.image_method
        self.model = st.Model(self.paths)
        self.tip_seconds = tip_seconds
        self.start_jobs = start_jobs
        self.eta = Eta()
        self.rebooting = False
        self._installing = False
        # made at the first key or mouse use: someone is at this screen, so the one-screen helper stops
        # trying the others (roninos-installer-one-screen, audit 18 Dec)
        self._input_flag = os.environ.get("RONINOS_INSTALLER_INPUT", "")

    async def on_event(self, event):
        if self._input_flag and isinstance(event, (events.Key, events.MouseDown)):
            try:
                open(self._input_flag, "a").close()
                self._input_flag = ""
            except OSError:
                pass
        await super().on_event(event)

    def on_mount(self):
        self.theme = "textual-dark"
        self.go(self.resume() or st.LANGUAGE)
        self.quiet(False)
        if self.start_jobs:
            self.probe_disks()
            self.check_stick()

    # ---- moving between screens ----
    def go(self, step: str):
        """Shows the screen of a step. The result can be awaited until the screen is up."""
        self.model.step = step
        if step == st.KEYBOARD:
            self.apply_keyboard()
        screen = SCREENS[step]()
        if len(self.screen_stack) <= 1:
            return self.push_screen(screen)
        return self.switch_screen(screen)

    def go_next(self):
        on_keyboard = self.model.step == st.KEYBOARD
        step = self.model.next_step()
        if on_keyboard and step and self.needs_reopen() and self.reopen_with_keyboard(step):
            return               # closing: cage opens again with this keyboard, on the next step
        if step == st.DISK:
            self.go(step)
            self.probe_disks()
        elif step:
            self.go(step)

    def go_back(self):
        step = self.model.back_step()
        if step:
            self.go(step)

    def sync_screen(self):
        # A screen still opening has no widgets yet; it syncs itself when it is up (on_mount).
        sync = getattr(self.screen, "sync", None)
        if sync and self.screen.is_mounted:
            sync()

    def action_quit(self):
        if self.model.step == st.INSTALLING:
            show = getattr(self.screen, "show_wait", None)
            if show:
                show()
            return
        self.exit(0)

    # ---- helpers that run in the background ----
    def probe_disks(self):
        self.model.probe_started()
        if self.model.step == st.DISK:
            self.sync_screen()
        self._probe_worker()

    @work(group="probe", exclusive=True)
    async def _probe_worker(self):
        try:
            proc = await asyncio.create_subprocess_exec(
                self.paths.probe, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
            out, _ = await proc.communicate()
        except OSError:
            self.model.probe_failed()
        else:
            if proc.returncode == 0:
                self.model.apply_probe(out.decode("utf-8", "replace"))
            else:
                self.model.probe_failed()
        m = self.model
        if m.step in (st.DISK, st.HOW, st.SPLIT, st.CONFIRM) and m.secure_boot_due:
            self.go(m.secure_boot_or(m.step))   # the disk step's own probe: Secure Boot is on
        elif m.step == st.DISK:
            self.sync_screen()

    @work(group="check", exclusive=True)
    async def check_stick(self):
        """Has the stick read and checked in the background, so the install need not wait for it. The
        install does it itself when this could not start."""
        if not self.paths.check:
            return
        try:
            proc = await asyncio.create_subprocess_exec(
                *self.paths.check, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            await proc.wait()
        except OSError:
            pass

    # ---- the keyboard on the USB stick ----
    # cage cannot change the keyboard while it runs: going on from the keyboard step with another
    # keyboard, the installer leaves its answers and the keyboard in restart_dir and closes;
    # roninos-installer-session opens cage again with that keyboard and the installer goes on from
    # the next step. Never the password: typed on the old keyboard, it is typed again.
    RESUMED = {"locale": str, "layout": str, "variant": str, "keyboard_chosen": bool,
               "timezone": str, "timezone_chosen": bool,
               "username": str, "hostname": str, "hostname_edited": bool}
    RESUME_STEPS = (st.TIMEZONE, st.ACCOUNT, st.SUMMARY)

    def resume(self) -> Optional[str]:
        """The step to go on from, with the answers left by the installer that closed; None: start."""
        d = self.paths.restart_dir
        if not d:
            return None
        path = os.path.join(d, "state.json")
        try:
            with open(path) as f:
                saved = json.load(f)
            os.unlink(path)
        except (OSError, ValueError):
            return None
        m = self.model
        if (not isinstance(saved, dict) or saved.get("step") not in self.RESUME_STEPS
                or not isinstance(saved.get("locale"), str) or not m.language(saved["locale"])
                or any(k in saved and not isinstance(saved[k], t) for k, t in self.RESUMED.items())):
            return None
        m.choose_language(saved["locale"])      # the language's own guesses first (time zone)
        for key in self.RESUMED:
            if key in saved:
                setattr(m, key, saved[key])
        return saved["step"]

    def quiet(self, on: bool):
        """Asks the check of the stick not to read while the installer opens again from it, or lets it
        read on (roninos-install-check, which waits a few seconds at most)."""
        if not self.paths.restart_dir:
            return
        path = os.path.join(self.paths.restart_dir, "quiet")
        try:
            open(path, "w").close() if on else os.unlink(path)
        except OSError:
            pass

    def needs_reopen(self) -> bool:
        m = self.model
        return bool(self.paths.restart_dir and m.layout and (m.layout, m.variant) != tuple(self.paths.keyboard_now))

    def reopen_with_keyboard(self, step: str) -> bool:
        """Leaves the answers, the step to go on from and the keyboard for the session and closes;
        False when it could not."""
        m, d = self.model, self.paths.restart_dir
        self.quiet(True)
        try:
            with open(os.path.join(d, "state.json"), "w") as f:
                json.dump({"step": step, **{k: getattr(m, k) for k in self.RESUMED}}, f)
            with open(os.path.join(d, "keyboard"), "w") as f:
                f.write(f"{m.layout}\n{m.variant}\n")
        except OSError:
            self.quiet(False)
            return False
        self.exit(0)
        return True

    @work(group="keyboard", exclusive=True)
    async def apply_keyboard(self):
        m = self.model
        if not m.layout:
            return
        if self.paths.restart_dir:
            return               # cage: the keyboard changes on going on (go_next)
        args = [self.paths.probe, "--keyboard", m.layout] + ([m.variant] if m.variant else [])
        try:
            proc = await asyncio.create_subprocess_exec(
                *args, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            await proc.wait()
        except OSError:
            pass   # the test field just keeps the current keyboard

    # ---- installing ----
    @work(group="install", exclusive=True)
    async def install(self):
        m = self.model
        if self._installing or m.step != st.CONFIRM or not m.disk:
            return
        if m.secure_boot_due:                 # never installed with it on, whatever led here
            self.go(m.secure_boot_or(m.step))
            return
        self._installing = True
        m.percent, m.phase, m.failure, m.log_tail = 0, "Getting started", "", ""
        self.eta = Eta()
        parser = ProgressParser()
        outcome = None   # ("done",) or ("failed", message)
        path = ""
        try:
            try:
                path = write_config(self.paths.runtime_dir, m.config())
            except ConfigError as e:
                outcome = ("failed", str(e))
                return
            await self.go(st.INSTALLING)
            started = time.monotonic()
            m.install_seconds = None
            m.notes = []
            self.eta.update(0, started)
            try:
                proc = await asyncio.create_subprocess_exec(
                    *self.paths.install_command(path), stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                    stderr=subprocess.DEVNULL, start_new_session=True)
            except OSError:
                outcome = ("failed", NOT_STARTED)
                return

            def handle(events):
                nonlocal outcome
                for e in events:
                    if outcome:
                        return
                    if e.kind == "progress":
                        m.percent, m.phase = e.percent, e.text or m.phase
                        self.eta.update(e.percent, time.monotonic())
                        if m.step == st.INSTALLING:
                            self.sync_screen()
                    elif e.kind == "note":
                        m.notes.append(e.text)
                    elif e.kind == "done":
                        m.percent = 100
                        m.install_seconds = time.monotonic() - started
                        outcome = ("done",)
                    elif e.kind == "failed":
                        outcome = ("failed", e.text)

            while True:
                chunk = await proc.stdout.read(4096)
                if not chunk:
                    break
                handle(parser.feed(chunk))
            handle(parser.finish())
            code = await proc.wait()
            if not outcome:
                outcome = ("failed", NO_PERMISSION if code in (126, 127) else STOPPED)
        finally:
            remove_config(path)
            self._installing = False
            if outcome and outcome[0] == "done":
                self.go(st.DONE)
            elif outcome:
                self.fail(outcome[1])

    def fail(self, message: str):
        self.model.failure = message
        self.model.read_log_tail()
        self.go(st.FAILED)

    def try_again(self):
        if self.model.step == st.FAILED:
            self.go(st.DISK)
            self.probe_disks()

    def restart_to_firmware(self):
        """Restart straight into the PC's settings (BIOS/UEFI), to turn Secure Boot off."""
        try:
            done = subprocess.run(self.paths.firmware_setup, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                                  stderr=subprocess.DEVNULL, timeout=20).returncode == 0
        except (OSError, subprocess.TimeoutExpired):
            done = False
        if not done:
            self.notify("This PC can't open its settings from here. Restart it and press the settings key "
                        "while it starts (often Del, F2 or F10).", severity="warning", timeout=15)

    def restart_now(self):
        if self.rebooting or not self.paths.reboot:
            return
        try:
            subprocess.Popen(self.paths.reboot, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                             stderr=subprocess.DEVNULL, start_new_session=True)
        except OSError:
            self.notify("Couldn't restart the PC. Remove the USB stick and restart it yourself.",
                        severity="error", timeout=10)
            return
        self.rebooting = True


def main(argv=None) -> int:
    # ask the terminal whether it can draw pictures before the app takes over the screen
    app = InstallerApp(Paths.from_environment(), logo_method=image_method())
    code = app.run()
    return code if isinstance(code, int) else 0
