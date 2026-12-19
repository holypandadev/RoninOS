"""The rules the installer checks before it goes on (INTERFACE.md section 3)."""
import re
import unicodedata

_USER = re.compile(r"[a-z_][a-z0-9_-]{0,31}")
_HOST = re.compile(r"[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?")
_RESERVED = ("root", "ronin")


def _has_line_break(s: str) -> bool:
    return "\n" in s or "\r" in s or "\0" in s


def username_problem(name: str, taken) -> str:
    if not name:
        return "Choose a user name."
    if len(name) > 32:
        return "Use at most 32 characters."
    if any(c.isalpha() and not unicodedata.name(c, "").startswith("LATIN") for c in name):
        # Russian, Greek, Arabic... keyboards get English (US) beside them (roninos-keyboard-xkb)
        return "Use Latin letters a-z: Alt+Shift switches the keyboard to English (US)."
    if not _USER.fullmatch(name):
        return "Use lowercase letters, numbers, - and _, and start with a letter."
    if name in _RESERVED or name in taken:
        return "This name is already used by the system. Pick another one."
    return ""


def password_problem(password: str) -> str:
    if not password:
        return "Choose a password."
    if _has_line_break(password):
        return "The password can't contain a line break."
    return ""


# A short password is allowed (owner 18 Dec: recommend a long one, never force it).
PASSWORD_COMFORT = 12


def password_hint(password: str) -> str:
    if 0 < len(password) < PASSWORD_COMFORT:
        return f"A longer password is safer: {PASSWORD_COMFORT} characters or more."
    return ""


def passwords_match(password: str, confirm: str) -> bool:
    return bool(password) and password == confirm


def hostname_problem(hostname: str) -> str:
    if not hostname:
        return "Give this computer a name."
    if len(hostname) > 63:
        return "Use at most 63 characters."
    if not _HOST.fullmatch(hostname):
        return "Use letters, numbers and -, and don't start or end with -."
    return ""


def suggested_hostname(username: str) -> str:
    if not username:
        return ""
    base = ""
    for c in username:
        if c.isascii() and c.isalnum():
            base += c
        elif base and not base.endswith("-"):
            base += "-"
    base = base.rstrip("-")
    if not base:
        return "my-pc"
    return base[:60].rstrip("-") + "-pc"


def names_in_passwd(path: str) -> list:
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            lines = f.read().splitlines()
    except OSError:
        return []
    names = []
    for line in lines:
        line = line.strip()
        colon = line.find(":")
        if colon > 0:
            names.append(line[:colon])
    return names
