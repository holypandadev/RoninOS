"""The disk probe's JSON, the Windows/RoninOS split and the words for disks (INTERFACE.md section 1)."""
import json
import math
from dataclasses import dataclass, field
from typing import List, Optional

GB = 1_000_000_000

HIBERNATED = ("Windows is not fully shut down. Start Windows, turn off Fast Startup, and shut it down, "
              "then try again.")
NO_ROOM = "There isn't enough free space in Windows to put RoninOS next to it."
NOT_UNDERSTOOD = "The disk check gave an answer the installer doesn't understand."
PROBE_FAILED = "The installer couldn't check the disks."


@dataclass
class WindowsInfo:
    name: str
    partition: str
    size: int
    min_size: int
    max_size: int
    free_after: int
    hibernated: bool
    usable: bool


@dataclass
class DiskInfo:
    path: str
    model: str
    size: int
    ssd: bool
    used: int
    windows: Optional[WindowsInfo] = None
    contents: List[str] = field(default_factory=list)
    free_space: int = 0           # bytes of the biggest free part of the disk
    free_usable: bool = False     # RoninOS fits there, next to what is on the disk


@dataclass
class ProbeResult:
    ok: bool = False
    error: str = ""
    min_ronin: int = 0
    disks: List[DiskInfo] = field(default_factory=list)
    too_small: List[DiskInfo] = field(default_factory=list)   # disks not offered: smaller than min_ronin
    nvidia: bool = False          # an Nvidia graphics card
    broadcom_wl: bool = False     # a Broadcom WiFi card that needs the wl driver
    secure_boot: bool = False     # Secure Boot is on
    nvidia_driver: str = ""       # Nvidia's driver the install puts in: "nvidia" (620), "nvidia-legacy" (580) or ""


def _bytes(v) -> int:
    try:
        return int(float(v))
    except (TypeError, ValueError):
        return 0


def parse_probe(text) -> ProbeResult:
    try:
        root = json.loads(text)
    except (ValueError, TypeError):
        return ProbeResult(error=NOT_UNDERSTOOD)
    if not isinstance(root, dict) or not isinstance(root.get("disks"), list):
        return ProbeResult(error=NOT_UNDERSTOOD)
    r = ProbeResult(ok=True, min_ronin=_bytes(root.get("minRoninOS")),
                    nvidia=root.get("nvidia") is True, broadcom_wl=root.get("broadcomWl") is True,
                    secure_boot=root.get("secureBoot") is True,
                    nvidia_driver=root.get("nvidiaDriver") if root.get("nvidiaDriver") in ("nvidia", "nvidia-legacy") else "")
    for o in root.get("tooSmall") or []:
        if isinstance(o, dict) and o.get("path"):
            r.too_small.append(DiskInfo(path=str(o["path"]), model=str(o.get("model") or "").strip(),
                                        size=_bytes(o.get("size")), ssd=False, used=0))
    for o in root["disks"]:
        if not isinstance(o, dict) or not o.get("path"):
            continue
        d = DiskInfo(path=str(o["path"]), model=str(o.get("model") or "").strip(), size=_bytes(o.get("size")),
                     ssd=bool(o.get("ssd")), used=_bytes(o.get("used")),
                     contents=[str(c) for c in o.get("contents") or [] if c != "Windows"],
                     free_space=_bytes(o.get("freeSpace")), free_usable=o.get("freeUsable") is True)
        w = o.get("windows")
        if isinstance(w, dict):
            d.windows = WindowsInfo(
                name=str(w.get("name") or "Windows"), partition=str(w.get("partition") or ""),
                size=_bytes(w.get("size")), min_size=_bytes(w.get("minSize")), max_size=_bytes(w.get("maxSize")),
                free_after=_bytes(w.get("freeAfter")), hibernated=bool(w.get("hibernated")),
                usable=bool(w.get("usable", True)))
        r.disks.append(d)
    return r


@dataclass
class SplitBounds:
    total: int = 0
    min_windows: int = 0
    max_windows: int = 0
    suggested: int = 0
    possible: bool = False

    def clamp(self, windows_size) -> int:
        rounded = int(round(float(windows_size) / GB)) * GB
        return min(max(rounded, self.min_windows), max(self.min_windows, self.max_windows))

    def ronin_for(self, windows_size: int) -> int:
        return self.total - windows_size


def split_bounds(w: WindowsInfo, min_ronin: int) -> SplitBounds:
    b = SplitBounds(total=w.size + w.free_after)
    hi = min(w.max_size, b.total - min_ronin)
    b.min_windows = -(-w.min_size // GB) * GB
    b.max_windows = hi // GB * GB
    b.possible = hi > 0 and b.max_windows >= b.min_windows
    b.suggested = b.clamp(b.total / 2) if b.possible else b.min_windows
    return b


def alongside_problem(disk: DiskInfo, min_ronin: int) -> str:
    """Empty when "Install alongside Windows" can be offered on this disk."""
    w = disk.windows
    if w is None:
        return NO_ROOM
    if w.hibernated:
        return HIBERNATED
    if not w.usable or not split_bounds(w, min_ronin).possible:
        return NO_ROOM
    return ""


def human_size(n: int) -> str:
    if n >= 1000 * GB:
        tenth = round(n / (1000 * GB) * 10) / 10
        if abs(tenth - round(tenth)) < 0.05:
            return f"{int(round(tenth))} TB"
        return f"{tenth:.1f} TB"
    if n >= GB:
        return f"{int(round(n / GB))} GB"
    return f"{int(round(n / 1e6))} MB"


def gb(n: int) -> str:
    return f"{int(round(n / GB))} GB"


def disk_name(d: DiskInfo) -> str:
    return d.model or "Unnamed disk"


def disk_kind(d: DiskInfo) -> str:
    return "Fast SSD" if d.ssd else "Hard disk"


def disk_detail(d: DiskInfo) -> str:
    has = ([d.windows.name] if d.windows else []) + d.contents
    second = "has " + ", ".join(has) if has else "empty"
    free = f" · {human_size(d.free_space)} free" if d.free_usable else ""
    return f"{disk_kind(d)} · {d.path.rsplit('/', 1)[-1]} · {second}{free}"


def disk_title(d: DiskInfo) -> str:
    """Model, size and device: two disks of the same model are told apart before anything is changed."""
    return f"{disk_name(d)} ({human_size(d.size)}, {d.path.rsplit('/', 1)[-1]})"
