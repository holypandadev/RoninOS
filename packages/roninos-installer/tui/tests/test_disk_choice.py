"""The disk, the mode and the split never change behind the person's back."""
from conftest import FIXTURES
from roninos_installer_tui import state as st
from roninos_installer_tui.paths import Paths


def probed_model():
    m = st.Model(Paths.from_environment())
    m.apply_probe((FIXTURES / "probe.json").read_text())
    m.step = st.DISK
    m.choose_disk(0)                    # the disk with Windows
    return m


def test_no_going_on_from_the_disk_step_while_disks_are_still_being_looked_for():
    m = probed_model()
    m.probe_started()                   # "Try again" looks for disks again
    assert m.next_step() is None
    m.apply_probe((FIXTURES / "probe.json").read_text())
    assert m.next_step() == st.HOW


def free_model(index):
    m = st.Model(Paths.from_environment())
    m.apply_probe((FIXTURES / "probe-free.json").read_text())
    m.step = st.DISK
    m.choose_disk(index)
    return m


def test_free_space_is_the_first_choice_when_there_is_room_for_roninos():
    m = free_model(0)                   # Linux, 120 GB free
    assert m.mode == "free"
    assert m.next_step() == st.HOW
    m.step = st.HOW
    assert m.next_step() == st.CONFIRM  # no split: RoninOS takes all the free space
    m.step = st.CONFIRM
    assert m.back_step() == st.HOW
    cfg = m.config()
    assert (cfg.mode, cfg.windows_size) == ("free", 0)


def test_next_to_windows_free_space_comes_first_and_shrinking_windows_stays_possible():
    m = free_model(2)
    assert m.mode == "free"
    m.choose_mode("alongside")
    assert m.mode == "alongside"
    m.choose_mode("free")
    assert m.mode == "free"


def test_too_little_free_space_leaves_only_the_whole_disk():
    m = free_model(1)
    assert m.mode == "whole"
    m.choose_mode("free")
    assert m.mode == "whole"
    assert m.next_step() == st.CONFIRM
