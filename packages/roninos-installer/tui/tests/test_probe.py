import json

from conftest import FIXTURES
from roninos_installer_tui import probe as p

GB = 1_000_000_000


def load(name="probe.json"):
    return p.parse_probe((FIXTURES / name).read_text())


def test_parse_probe_fixture():
    r = load()
    assert r.ok
    assert r.min_ronin == 42949672960
    assert [d.path for d in r.disks] == ["/dev/nvme0n1", "/dev/sda", "/dev/sdb"]
    w = r.disks[0].windows
    assert w.name == "Windows 11" and w.min_size == 322000000000 and w.free_after == 0
    assert r.disks[1].windows is None
    # the device name too, so two disks of the same model are told apart (audit 2026-12-15)
    assert p.disk_title(r.disks[2]) == "Unnamed disk (256 GB, sdb)"
    assert p.disk_detail(r.disks[0]) == "Fast SSD · nvme0n1 · has Windows 11"
    assert p.disk_detail(r.disks[1]) == "Hard disk · sda · has Linux, encrypted data"
    assert p.disk_detail(r.disks[2]) == "Fast SSD · sdb · empty"


def test_free_space_is_read_and_shown_on_the_disk_card():
    r = load("probe-free.json")
    linux, small, win = r.disks
    assert (linux.free_space, linux.free_usable) == (120 * GB, True)
    assert (small.free_space, small.free_usable) == (20 * GB, False)
    assert p.disk_detail(linux) == "Fast SSD · nvme1n1 · has Linux · 120 GB free"
    assert p.disk_detail(small) == "Hard disk · sdc · has Linux"          # too little to be offered
    assert load().disks[0].free_usable is False                           # an older probe: no free space


def test_parse_probe_bad_json():
    assert not p.parse_probe("not json").ok
    assert not p.parse_probe('{"disks": 3}').ok
    assert p.parse_probe('{"minRoninOS": 1, "disks": []}').disks == []


def test_human_size():
    assert p.human_size(1000204886016) == "1 TB"
    assert p.human_size(2000398934016) == "2 TB"
    assert p.human_size(1500 * GB) == "1.5 TB"
    assert p.human_size(256060514304) == "256 GB"
    assert p.human_size(5_000_000) == "5 MB"


def test_split_bounds_follow_interface():
    w = load().disks[0].windows
    b = p.split_bounds(w, 42949672960)
    assert b.total == w.size + w.free_after
    assert b.min_windows == 322 * GB  # whole GB, rounded up
    # min(maxSize, total - minRoninOS) rounded down to a whole GB
    assert b.max_windows == min(957 * GB, (999 * GB - 42949672960) // GB * GB)
    assert b.possible
    assert b.min_windows <= b.suggested <= b.max_windows
    assert b.ronin_for(b.max_windows) >= 42949672960
    assert b.clamp(10 * GB) == b.min_windows
    assert b.clamp(10_000 * GB) == b.max_windows
    assert b.clamp(500.4 * GB) == 500 * GB


def test_free_after_counts_for_ronin():
    w = p.WindowsInfo(name="W", partition="", size=100 * GB, min_size=40 * GB, max_size=95 * GB, free_after=50 * GB,
                      hibernated=False, usable=True)
    b = p.split_bounds(w, 40 * GB)
    assert b.total == 150 * GB
    assert b.ronin_for(95 * GB) == 55 * GB
    assert b.max_windows == 95 * GB


def test_alongside_states():
    assert p.alongside_problem(load().disks[0], 42949672960) == ""
    hib = load("probe-hibernated.json").disks[0]
    assert p.alongside_problem(hib, 1) == (
        "Windows is not fully shut down. Start Windows, turn off Fast Startup, and shut it down, then try again.")
    nos = load("probe-nospace.json").disks[0]
    assert p.alongside_problem(nos, 1) == "There isn't enough free space in Windows to put RoninOS next to it."
    # Too little room for the minimum RoninOS size is the same as not usable.
    tight = load().disks[0]
    assert p.alongside_problem(tight, 900 * GB) == "There isn't enough free space in Windows to put RoninOS next to it."
