"""Reads the backend's PROGRESS / NOTE / DONE / FAILED lines and estimates the time left."""
import re
from dataclasses import dataclass
from typing import List, Optional

_PROGRESS = re.compile(r"PROGRESS (-?\d{1,9})(?: (.*))?")
FAILED_DEFAULT = "Something went wrong while installing."


@dataclass
class Event:
    kind: Optional[str] = None   # "progress", "note", "done", "failed" or None for other lines
    percent: int = 0
    text: str = ""


class ProgressParser:
    def __init__(self):
        self.percent = 0
        self.phase = ""
        self._buffer = b""

    def parse_line(self, raw: str) -> Event:
        line = raw.strip()
        m = _PROGRESS.fullmatch(line)
        if m:
            n = min(max(int(m.group(1)), 0), 100)
            self.percent = max(self.percent, n)
            words = (m.group(2) or "").strip()
            if words:
                self.phase = words
            return Event("progress", self.percent, self.phase)
        if line.startswith("NOTE ") and line[5:].strip():   # a part that did not go in, said at the end
            return Event("note", self.percent, line[5:].strip())
        if line == "DONE":
            self.percent = 100
            return Event("done", 100)
        if line == "FAILED" or line.startswith("FAILED "):
            return Event("failed", self.percent, line[7:].strip() or FAILED_DEFAULT)
        return Event()

    def feed(self, chunk: bytes) -> List[Event]:
        self._buffer += chunk
        events = []
        while b"\n" in self._buffer:
            line, self._buffer = self._buffer.split(b"\n", 1)
            e = self.parse_line(line.decode("utf-8", "replace"))
            if e.kind:
                events.append(e)
        return events

    def finish(self) -> List[Event]:
        events = []
        if self._buffer:
            e = self.parse_line(self._buffer.decode("utf-8", "replace"))
            self._buffer = b""
            if e.kind:
                events.append(e)
        return events


class Eta:
    """Time left from the rate seen so far: elapsed / gained × still to go."""

    MIN_SECONDS = 45   # don't guess before this much time has passed
    MIN_GAIN = 5       # ... or before this many percent were done

    def __init__(self):
        self._start = None   # (time, percent) of the first update

    def update(self, percent: int, now: float):
        if self._start is None:
            self._start = (now, percent)

    def seconds_left(self, percent: int, now: float):
        if self._start is None:
            return None
        t0, p0 = self._start
        gained, elapsed = percent - p0, now - t0
        if gained < self.MIN_GAIN or elapsed < self.MIN_SECONDS or percent >= 100:
            return None
        return elapsed / gained * (100 - percent)

    def text(self, percent: int, now: float) -> str:
        if percent >= 100:
            return "Almost done"
        left = self.seconds_left(percent, now)
        if left is None:
            return "Working out the time left…"
        if left < 60:
            return "Less than a minute left"
        minutes = int(round(left / 60))
        return "About 1 minute left" if minutes == 1 else f"About {minutes} minutes left"


def took_text(seconds: float) -> str:
    """How long the install took, for the done screen: "It took 7 minutes and 32 seconds." """
    seconds = int(round(seconds))
    minutes, rest = divmod(seconds, 60)

    def part(n, unit):
        return f"{n} {unit}" if n == 1 else f"{n} {unit}s"

    if not minutes:
        return f"It took {part(rest, 'second')}."
    if not rest:
        return f"It took {part(minutes, 'minute')}."
    return f"It took {part(minutes, 'minute')} and {part(rest, 'second')}."
