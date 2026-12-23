"""A pointer on another monitor, or past the edge of this one: the terminal reports it at negative
coordinates, and the reports ended up typed in the search box (owner's PC, two monitors, 23 Dec 2026)."""
import pytest
from textual import events
from textual._xterm_parser import XTermParser

import roninos_installer_tui.app  # noqa: F401  (it teaches the parser)


@pytest.mark.parametrize("report", ["\x1b[<35;-3;882M", "\x1b[<35;12;-40M", "\x1b[<35;-3;-7M", "\x1b[<0;-3;5m"])
def test_a_pointer_outside_the_screen_types_nothing(report):
    messages = list(XTermParser().feed(report))
    assert [m for m in messages if isinstance(m, events.Key)] == []
    assert len(messages) == 1 and isinstance(messages[0], events.MouseEvent)
    assert messages[0].x >= 0 and messages[0].y >= 0


def test_a_pointer_inside_is_where_it_was():
    (move,) = XTermParser().feed("\x1b[<35;12;40M")
    assert (move.x, move.y) == (11, 39)
