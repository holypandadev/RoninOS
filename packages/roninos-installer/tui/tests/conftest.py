import os
import sys
from pathlib import Path

import pytest

TUI = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(TUI))

HERE = Path(__file__).resolve().parent
FIXTURES = HERE / "fixtures"
APP_FIXTURES = FIXTURES
APP_FAKES = HERE / "fakes"


@pytest.fixture
def fake_env(tmp_path, monkeypatch):
    """Points every outside file and command at fakes; returns a dict of the interesting paths."""
    runtime = tmp_path / "runtime"
    runtime.mkdir(mode=0o700)
    calls = tmp_path / "calls.txt"
    calls.touch()
    log = tmp_path / "install.log"
    log.write_text((APP_FIXTURES / "install.log").read_text())
    saved = tmp_path / "saved.conf"
    env = {
        "RONINOS_INSTALL_PROBE": str(APP_FAKES / "fake-probe"),
        "RONINOS_INSTALL_BACKEND": str(APP_FAKES / "fake-backend"),
        "RONINOS_INSTALL_NO_PKEXEC": "1",
        "RONINOS_INSTALL_LOG": str(log),
        "RONINOS_REBOOT_COMMAND": f"{APP_FAKES / 'fake-reboot'} now",
        "RONINOS_INSTALL_CHECK_COMMAND": f"{APP_FAKES / 'fake-check'} stick",
        "RONINOS_I18N_SUPPORTED": str(APP_FIXTURES / "SUPPORTED"),
        "RONINOS_I18N_LOCALES": os.environ.get("RONINOS_TEST_LOCALES", str(FIXTURES / "locales")),
        "RONINOS_XKB_RULES": str(APP_FIXTURES / "evdev.lst"),
        "RONINOS_ZONE_TAB": str(APP_FIXTURES / "zone1970.tab"),
        "RONINOS_ISO3166_TAB": str(FIXTURES / "iso3166.tab"),
        "RONINOS_PASSWD": str(APP_FIXTURES / "passwd"),
        "RONINOS_GROUP": str(APP_FIXTURES / "group"),
        "XDG_RUNTIME_DIR": str(runtime),
        "FAKE_CALLS": str(calls),
        "FAKE_PROBE_JSON": str(FIXTURES / "probe.json"),
        "FAKE_SAVE_CONFIG": str(saved),
        "FAKE_INSTALL_LOG": str(log),
        "FAKE_MODE": "",
    }
    for k, v in env.items():
        monkeypatch.setenv(k, v)
    return {"runtime": runtime, "calls": calls, "log": log, "saved": saved, "tmp": tmp_path}
