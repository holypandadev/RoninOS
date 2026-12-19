import pytest
from roninos_installer_tui.progress import Eta, ProgressParser


def test_progress_lines():
    pp = ProgressParser()
    e = pp.parse_line("PROGRESS 12 Preparing the disk")
    assert (e.kind, e.percent, e.text) == ("progress", 12, "Preparing the disk")
    assert pp.parse_line("noise from a tool").kind is None
    assert pp.parse_line("PROGRESS 150").percent == 100
    assert pp.parse_line("DONE").kind == "done"


def test_progress_never_goes_back():
    pp = ProgressParser()
    seen = [e.percent for e in pp.feed(b"PROGRESS 40 Copying\nPROGRESS 30 Copying\nPROGRESS -5\nPROGRESS 41\n")]
    assert seen == [40, 40, 40, 41]
    assert pp.feed(b"PROGRESS 45 Half")[:] == []          # no newline yet
    events = pp.feed(b" a line\n")
    assert events[0].text == "Half a line" and events[0].percent == 45


def test_progress_keeps_phase_when_line_has_no_text():
    pp = ProgressParser()
    pp.parse_line("PROGRESS 10 Copying the system")
    assert pp.parse_line("PROGRESS 20").text == "Copying the system"


def test_failed_line():
    pp = ProgressParser()
    assert pp.parse_line("FAILED The disk could not be written to.").text == "The disk could not be written to."
    assert pp.parse_line("FAILED").text == "Something went wrong while installing."
    pp2 = ProgressParser()
    pp2.feed(b"PROGRESS 5 x\nFAILED Bad")
    assert [e.kind for e in pp2.finish()] == ["failed"]


def test_eta_from_rate():
    eta = Eta()
    assert eta.text(0, now=0) == "Working out the time left…"
    eta.update(0, now=0)
    eta.update(10, now=30)
    assert eta.text(10, now=30) == "Working out the time left…"   # too early to tell
    eta.update(20, now=60)
    # 20 % in 60 s → 80 % left takes 240 s
    assert eta.seconds_left(20, now=60) == 240
    assert eta.text(20, now=60) == "About 4 minutes left"
    eta.update(95, now=290)
    assert eta.text(95, now=290) == "Less than a minute left"
    eta.update(50, now=10)
    assert eta.text(100, now=300) == "Almost done"


@pytest.mark.parametrize("seconds, text", [
    (0, "It took 0 seconds."), (1, "It took 1 second."), (45, "It took 45 seconds."),
    (60, "It took 1 minute."), (61, "It took 1 minute and 1 second."),
    (452, "It took 7 minutes and 32 seconds."), (3600, "It took 60 minutes."),
])
def test_how_long_it_took_reads_well(seconds, text):
    from roninos_installer_tui.progress import took_text
    assert took_text(seconds) == text


def test_a_note_is_its_own_event():
    pp = ProgressParser()
    pp.parse_line("PROGRESS 50 Copying")
    e = pp.parse_line("NOTE NVIDIA's driver could not be installed.")
    assert (e.kind, e.percent, e.text) == ("note", 50, "NVIDIA's driver could not be installed.")
    assert pp.parse_line("NOTE").kind is None   # nothing to say
