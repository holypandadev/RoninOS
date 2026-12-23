"""The installer's own pieces: logo, step dots, choice lists, cards, the split bar and the progress line."""
import os
import re

from rich.table import Table
from rich.text import Text
from textual import _xterm_parser, events
from textual.binding import Binding
from textual.message import Message
from textual.reactive import reactive
from textual.widget import Widget
from textual.widgets import OptionList, Static


RED = "#e6121a"
RED_DIM = "#7a2a2d"
RED_SOFT = "#ff8a8f"
WHITE = "#f5f5f5"
GREY = "#a1a1a1"
GREY_DIM = "#6b6b6b"
LINE = "#2e2e2e"
GREEN = "#4ade80"
AMBER = "#e0b341"
WINDOWS_BLUE = "#2b3a55"


def _read_a_pointer_outside_the_screen() -> None:
    """foot reports a pointer on another monitor at negative coordinates. Textual doesn't know those
    reports and types them, as text, in the search box: here they count as the nearest edge."""
    _xterm_parser._re_mouse_event = re.compile(r"^\x1b\[(<?[\d;-]+[mM]|M...)\Z")
    read = _xterm_parser.XTermParser.parse_mouse_code

    def parse_mouse_code(self, code):
        return read(self, re.sub(r";-\d+", ";1", code))

    _xterm_parser.XTermParser.parse_mouse_code = parse_mouse_code


_read_a_pointer_outside_the_screen()


def image_method() -> str:
    """How this terminal draws pictures: "sixel" (foot, the USB installer), "tgp" (kitty) or "" (none).
    Asks the terminal, so call it before the app takes over the screen."""
    try:
        from textual_image.renderable import Image, SixelImage, TGPImage
    except Exception:
        return ""
    return {SixelImage: "sixel", TGPImage: "tgp"}.get(Image, "")


def logo_widget(path: str, method: str) -> Widget:
    """The real RoninOS logo as a picture where the terminal can draw one; elsewhere the name in red
    (never the logo rebuilt from block characters, which can't look right)."""
    if method in ("sixel", "tgp") and os.path.isfile(path):
        from textual_image.widget import SixelImage, TGPImage
        kind = SixelImage if method == "sixel" else TGPImage
        return kind(path, id="logo", classes="picture")
    return Static(Text("RoninOS", style=f"bold {RED}"), id="logo")


def step_dots(current: int, count: int) -> Text:
    t = Text(no_wrap=True, justify="center")
    if current <= 0:
        return t
    for i in range(1, count + 1):
        style = RED if i == current else RED_DIM if i < current else LINE
        t.append("●", style=style)
        if i < count:
            t.append(" ")
    return t


class ChoiceList(OptionList):
    """An option list where a click only picks, and Enter means "go on"."""

    BINDINGS = [Binding("enter", "submit", show=False)]

    class Submitted(Message):
        pass

    def action_submit(self):
        self.post_message(self.Submitted())


class Card(Static):
    """One selectable box inside a CardList."""

    def __init__(self, key: str, title: str, detail: str = "", right: str = "", note: str = "",
                 enabled: bool = True, **kw):
        super().__init__(**kw)
        self.key, self.title, self.detail, self.right, self.note = key, title, detail, right, note
        self.enabled = enabled
        self.chosen = False
        if not enabled:
            self.add_class("off")

    def set_chosen(self, chosen: bool):
        self.chosen = chosen
        self.set_class(chosen, "chosen")
        self.refresh()

    def render(self):
        mark = ("◉ " if self.chosen else "○ ")
        mark_style = RED if self.chosen else (GREY_DIM if not self.enabled else GREY)
        title_style = f"bold {WHITE}" if self.enabled else f"bold {GREY_DIM}"
        grid = Table.grid(expand=True)
        grid.add_column(width=2, no_wrap=True)
        grid.add_column(ratio=1)
        grid.add_column(justify="right", no_wrap=True)
        grid.add_row(Text(mark, style=mark_style), Text(self.title, style=title_style), Text(self.right, style=GREY))
        if self.detail:
            grid.add_row("", Text(self.detail, style=GREY if self.enabled else GREY_DIM), "")
        if self.note:
            grid.add_row("", Text(self.note, style=AMBER), "")
        return grid

    def on_click(self, event: events.Click):
        parent = self.parent
        if isinstance(parent, CardList):
            parent.focus()
            parent.choose_key(self.key)


class CardList(Widget, can_focus=True):
    """A column of cards; arrows or a click pick one, Enter goes on."""

    BINDINGS = [Binding("up", "move(-1)", show=False), Binding("down", "move(1)", show=False)]

    class Chosen(Message):
        def __init__(self, card_list: "CardList", key: str):
            super().__init__()
            self.card_list = card_list
            self.key = key

        @property
        def control(self) -> "CardList":
            return self.card_list

    def __init__(self, cards, chosen_key: str, **kw):
        super().__init__(**kw)
        self._cards = list(cards)
        self.chosen_key = chosen_key

    def compose(self):
        yield from self._cards

    def on_mount(self):
        self._paint()

    def _paint(self):
        for c in self._cards:
            c.set_chosen(c.key == self.chosen_key)

    def choose_key(self, key: str):
        card = next((c for c in self._cards if c.key == key), None)
        if card is None or not card.enabled:
            return
        if key != self.chosen_key:
            self.chosen_key = key
            self._paint()
            self.post_message(self.Chosen(self, key))

    def action_move(self, delta: int):
        keys = [c.key for c in self._cards if c.enabled]
        if not keys:
            return
        i = keys.index(self.chosen_key) if self.chosen_key in keys else 0
        self.choose_key(keys[max(0, min(len(keys) - 1, i + delta))])


class SplitBar(Widget, can_focus=True):
    """Windows on the left, RoninOS on the right; arrows, Shift+arrows, Home/End, click or drag move the cut."""

    BINDINGS = [
        Binding("left", "nudge(-1)", show=False), Binding("right", "nudge(1)", show=False),
        Binding("shift+left", "nudge(-10)", show=False), Binding("shift+right", "nudge(10)", show=False),
        Binding("pagedown", "nudge(-10)", show=False), Binding("pageup", "nudge(10)", show=False),
        Binding("home", "edge(-1)", show=False), Binding("end", "edge(1)", show=False),
    ]
    GB = 1_000_000_000

    class Changed(Message):
        pass

    def __init__(self, model, **kw):
        super().__init__(**kw)
        self.model = model
        self._dragging = False

    def _set(self, size):
        before = self.model.windows_size
        self.model.set_windows_size(size)
        if self.model.windows_size != before:
            self.refresh()
            self.post_message(self.Changed())

    def action_nudge(self, gb: int):
        self._set(self.model.windows_size + gb * self.GB)

    def action_edge(self, side: int):
        b = self.model.bounds
        self._set(b.min_windows if side < 0 else b.max_windows)

    def _set_from_x(self, x: int):
        width = max(1, self.content_region.width)
        x = max(0, min(width, x))
        self._set(self.model.bounds.total * x / width)

    def _content_x(self, event) -> int:
        offset = event.get_content_offset_capture(self)
        return offset.x if offset is not None else event.x - 1

    def on_mouse_down(self, event: events.MouseDown):
        self.focus()
        self._dragging = True
        self.capture_mouse()
        self._set_from_x(self._content_x(event))

    def on_mouse_move(self, event: events.MouseMove):
        if self._dragging:
            self._set_from_x(self._content_x(event))

    def on_mouse_up(self, event: events.MouseUp):
        if self._dragging:
            self._dragging = False
            self.release_mouse()

    def render(self):
        m = self.model
        width = max(4, self.content_region.width)
        total = max(1, m.bounds.total)
        cut = int(round(width * m.windows_size / total))
        cut = max(1, min(width - 1, cut))
        left_w, right_w = cut, width - cut - 1
        win = f"{m.windows.name} · {m.windows_size // self.GB} GB" if m.windows else ""
        ron = f"RoninOS · {m.ronin_size // self.GB} GB"
        win_short = f"{m.windows_size // self.GB} GB"
        ron_short = f"{m.ronin_size // self.GB} GB"
        win_label = win if len(win) + 2 <= left_w else win_short if len(win_short) + 2 <= left_w else ""
        ron_label = ron if len(ron) + 2 <= right_w else ron_short if len(ron_short) + 2 <= right_w else ""
        handle = "#ffffff" if self.has_focus or self._dragging else "#d4d4d4"
        out = Text(no_wrap=True)
        rows = 3
        for row in range(rows):
            middle = row == rows // 2
            left = win_label.center(left_w) if middle else " " * left_w
            right = ron_label.center(right_w) if middle else " " * right_w
            out.append(left, style=f"bold {WHITE} on {WINDOWS_BLUE}")
            out.append("┃" if middle else "│", style=f"bold #000000 on {handle}")
            out.append(right, style=f"bold #ffffff on {RED}")
            if row < rows - 1:
                out.append("\n")
        return out


class ProgressLine(Widget):
    """A thin red line that fills up; it never goes back."""

    percent = reactive(0)

    def set_percent(self, value: int):
        self.percent = max(self.percent, min(100, max(0, int(value))))

    def render(self):
        width = max(1, self.content_region.width)
        filled = int(round(width * self.percent / 100))
        return Text.assemble(("━" * filled, RED), ("━" * (width - filled), LINE), no_wrap=True)
