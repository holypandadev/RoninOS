import os
import stat

import pytest

from roninos_installer_tui.config import InstallConfig, ConfigError, config_text, write_config, remove_config


def sample(**kw):
    c = InstallConfig(disk="/dev/nvme0n1", mode="whole", windows_size=0, username="maria",
                      password="p ss=wörd #1", hostname="maria-pc", locale="es_ES.UTF-8",
                      keyboard_layout="es", keyboard_variant="", timezone="Europe/Madrid")
    for k, v in kw.items():
        setattr(c, k, v)
    return c


def test_config_text_whole():
    assert config_text(sample()) == (
        "DISK=/dev/nvme0n1\nMODE=whole\nUSERNAME=maria\nPASSWORD=p ss=wörd #1\nHOSTNAME=maria-pc\n"
        "LOCALE=es_ES.UTF-8\nKEYBOARD_LAYOUT=es\nKEYBOARD_VARIANT=\nTIMEZONE=Europe/Madrid\n")


def test_config_text_alongside():
    text = config_text(sample(mode="alongside", windows_size=480000000000))
    assert text.splitlines()[:3] == ["DISK=/dev/nvme0n1", "MODE=alongside", "WINDOWS_SIZE=480000000000"]


def test_config_refuses_line_breaks():
    with pytest.raises(ConfigError) as e:
        config_text(sample(password="a\nb"))
    assert "PASSWORD" in str(e.value) and "a\nb" not in str(e.value)


def test_config_repr_hides_password():
    assert "p ss" not in repr(sample())


def test_write_config_is_private_and_removable(tmp_path):
    path = write_config(str(tmp_path), sample())
    st = os.stat(path)
    assert stat.S_IMODE(st.st_mode) == 0o600
    folder = os.path.dirname(path)
    assert os.path.dirname(folder) == str(tmp_path)
    assert stat.S_IMODE(os.stat(folder).st_mode) == 0o700
    assert open(path).read() == config_text(sample())
    remove_config(path)
    assert not os.path.exists(path) and not os.path.exists(folder)
    remove_config(path)  # twice is fine (the backend may have deleted it already)


def test_write_config_mode_ignores_umask(tmp_path):
    old = os.umask(0)
    try:
        path = write_config(str(tmp_path), sample())
    finally:
        os.umask(old)
    assert stat.S_IMODE(os.stat(path).st_mode) == 0o600
    remove_config(path)
