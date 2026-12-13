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
