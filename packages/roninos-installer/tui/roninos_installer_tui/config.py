"""The answers file handed to the backend (INTERFACE.md section 2)."""
import os
import shutil
import tempfile
from dataclasses import dataclass, field


class ConfigError(Exception):
    pass


@dataclass
class InstallConfig:
    disk: str = ""
    mode: str = "whole"
    windows_size: int = 0
    username: str = ""
    password: str = field(default="", repr=False)
    hostname: str = ""
    locale: str = ""
    keyboard_layout: str = ""
    keyboard_variant: str = ""
    timezone: str = ""


def _clean(value: str) -> bool:
    return not any(c in value for c in "\n\r\0")


def config_text(c: InstallConfig) -> str:
    pairs = [("DISK", c.disk), ("MODE", c.mode)]
    if c.mode == "alongside":
        pairs.append(("WINDOWS_SIZE", str(int(c.windows_size))))
    pairs += [("USERNAME", c.username), ("PASSWORD", c.password), ("HOSTNAME", c.hostname),
              ("LOCALE", c.locale), ("KEYBOARD_LAYOUT", c.keyboard_layout),
              ("KEYBOARD_VARIANT", c.keyboard_variant), ("TIMEZONE", c.timezone)]
    text = ""
    for key, value in pairs:
        if not _clean(value):
            raise ConfigError(f"One of your answers contains a line break ({key}). Remove it and try again.")
        text += f"{key}={value}\n"
    return text


def write_config(base_dir: str, c: InstallConfig) -> str:
    """Writes the file 0600 inside a new 0700 folder under base_dir; returns its path."""
    text = config_text(c).encode("utf-8")
    try:
        folder = tempfile.mkdtemp(prefix="roninos-install-", dir=base_dir or None)
        path = os.path.join(folder, "answers.conf")
        fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
    except OSError as e:
        raise ConfigError(f"Couldn't save your answers for the installer ({e.strerror}).") from None
    try:
        os.fchmod(fd, 0o600)
        view = memoryview(text)
        while view:
            view = view[os.write(fd, view):]
    except OSError as e:
        os.close(fd)
        remove_config(path)
        raise ConfigError(f"Couldn't save your answers for the installer ({e.strerror}).") from None
    os.close(fd)
    return path


def remove_config(path: str):
    if not path:
        return
    try:
        os.unlink(path)
    except FileNotFoundError:
        pass
    except OSError:
        pass
    folder = os.path.dirname(path)
    if os.path.basename(folder).startswith("roninos-install-"):
        shutil.rmtree(folder, ignore_errors=True)
