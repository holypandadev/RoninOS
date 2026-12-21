"""Everything behind the screens: the answers, where the person is, and what comes next."""
import datetime
import os
from typing import Optional
from zoneinfo import ZoneInfo

from . import probe as pr
from . import regional, validation
from .config import InstallConfig
from .paths import Paths

LANGUAGE, KEYBOARD, TIMEZONE, ACCOUNT, SUMMARY = "language", "keyboard", "timezone", "account", "summary"
DISK, HOW, SPLIT, CONFIRM = "disk", "how", "split", "confirm"
INSTALLING, FAILED, DONE = "installing", "failed", "done"
SECURE_BOOT = "secure-boot"   # Secure Boot on, any PC: no install until it is off (owner 21 Dec)

# Steps shown as 7 dots under the logo; the disk questions share one dot.
_DOT = {LANGUAGE: 1, KEYBOARD: 2, TIMEZONE: 3, ACCOUNT: 4, SUMMARY: 5, DISK: 6, HOW: 6, SPLIT: 6, CONFIRM: 7}
STEP_COUNT = 7


class Model:
    def __init__(self, paths: Paths):
        self.paths = paths
        self.step = LANGUAGE
        self.languages = regional.read_languages(paths.supported, paths.locales, console=paths.text)
        self.keyboards = regional.read_keyboards(paths.xkb_rules)
        zones = regional.read_zones(paths.zone_tab, paths.iso3166_tab)
        self.zones_in_file_order = zones
        self.zones = sorted(zones, key=lambda z: (z.city.casefold(), z.country.casefold()))
        self.taken = validation.names_in_passwd(paths.passwd) + validation.names_in_passwd(paths.group)

        self._secure_boot_from = LANGUAGE

        self.locale = "en_US.UTF-8"
        if not self.language(self.locale) and self.languages:
            self.locale = self.languages[0].locale
        self.layout, self.variant = "us", ""
        self.keyboard_chosen = False
        self.timezone = "Etc/UTC"
        self.timezone_chosen = False
        self._preselect()

        self.username = ""
        self.password = ""
        self.confirm = ""
        self.hostname = ""
        self.hostname_edited = False

        self.probing = False
        self.probe_result = pr.ProbeResult()
        self.probe_error = ""
        self.disk_index = -1
        self._previous_disk = None
        self.mode = "whole"
        self.windows_size = 0

        self.percent = 0
        self.install_seconds = None   # how long the last install took
        self.notes = []               # what the last install could not do, said on the done screen
        self.phase = ""
        self.failure = ""
        self.log_tail = ""

    def __repr__(self):
        return f"<Model step={self.step}>"

    # ---- regional ----
    def language(self, locale) -> Optional[regional.Language]:
        return next((l for l in self.languages if l.locale == locale), None)

    @property
    def language_name(self) -> str:
        l = self.language(self.locale)
        return l.name if l else self.locale

    @property
    def keyboard_key(self) -> str:
        return f"{self.layout}:{self.variant}" if self.variant else self.layout

    def keyboard(self, key) -> Optional[regional.Keyboard]:
        return next((k for k in self.keyboards if k.key == key), None)

    @property
    def keyboard_name(self) -> str:
        k = self.keyboard(self.keyboard_key)
        return k.name if k else self.keyboard_key

    def zone(self, zid) -> Optional[regional.Zone]:
        return next((z for z in self.zones if z.id == zid), None)

    def _preselect(self):
        if not self.keyboard_chosen:
            self.layout, self.variant = regional.default_keyboard(self.locale, self.keyboards)
        if not self.timezone_chosen:
            self.timezone = regional.default_timezone(self.locale, self.zones_in_file_order)

    def choose_language(self, locale):
        if self.language(locale):
            self.locale = locale
            self._preselect()

    def choose_keyboard(self, key) -> bool:
        k = self.keyboard(key)
        if not k:
            return False
        changed = (k.layout, k.variant) != (self.layout, self.variant)
        self.layout, self.variant = k.layout, k.variant
        self.keyboard_chosen = True
        return changed

    def choose_timezone(self, zid):
        if self.zone(zid) and zid != self.timezone:
            self.timezone = zid
            self.timezone_chosen = True

    def zone_label(self) -> str:
        z = self.zone(self.timezone)
        if not z:
            return self.timezone
        return f"{z.city}, {z.country}" if z.country else z.city

    def local_time(self, now: datetime.datetime = None):
        """("14:32", "UTC+1") in the chosen zone."""
        now = now or datetime.datetime.now(datetime.timezone.utc)
        try:
            t = now.astimezone(ZoneInfo(self.timezone))
        except Exception:
            t = now.astimezone(datetime.timezone.utc)
        secs = int(t.utcoffset().total_seconds()) if t.utcoffset() is not None else 0
        if secs == 0:
            off = "UTC"
        else:
            mins = abs(secs) // 60
            off = f"UTC{'-' if secs < 0 else '+'}{mins // 60}" + (f":{mins % 60:02d}" if mins % 60 else "")
        return t.strftime("%H:%M"), off

    # ---- account ----
    def set_username(self, name):
        self.username = name
        if not self.hostname_edited:
            self.hostname = validation.suggested_hostname(name)

    def set_hostname_by_user(self, name):
        self.hostname = name
        self.hostname_edited = True

    @property
    def username_problem(self):
        return validation.username_problem(self.username, self.taken)

    @property
    def password_problem(self):
        return validation.password_problem(self.password)

    @property
    def passwords_match(self):
        return validation.passwords_match(self.password, self.confirm)

    @property
    def hostname_problem(self):
        return validation.hostname_problem(self.hostname)

    @property
    def account_ready(self):
        return (not self.username_problem and not self.password_problem and self.passwords_match
                and not self.hostname_problem)

    # ---- disks ----
    @property
    def disks(self):
        return self.probe_result.disks

    @property
    def disk(self) -> Optional[pr.DiskInfo]:
        if 0 <= self.disk_index < len(self.disks):
            return self.disks[self.disk_index]
        return None

    @property
    def bitlocker_note(self) -> str:
        """What BitLocker on this PC means for the install; empty when there is none. The same in every
        mode, so it shows from the first view (audit 18 Dec)."""
        d = self.disk
        if not d or not any("BitLocker" in x.contents for x in self.disks):
            return ""
        key = ("Before installing, save your BitLocker recovery key (aka.ms/myrecoverykey): Windows may ask "
               "for it the first time it starts after RoninOS is installed.")
        if "BitLocker" in d.contents and not d.windows:
            return ("This disk has a drive locked with BitLocker (Windows' encryption), so RoninOS can't make room "
                    "next to it. To keep it beside RoninOS: start Windows, turn off BitLocker (or Device "
                    "encryption), wait until it has finished decrypting (pausing it is not enough), then start "
                    "this installer again. " + key)
        return "This PC uses BitLocker (Windows' encryption). " + key

    @property
    def windows(self) -> Optional[pr.WindowsInfo]:
        return self.disk.windows if self.disk else None

    @property
    def alongside_problem(self) -> str:
        if not self.windows:
            return ""
        return pr.alongside_problem(self.disk, self.probe_result.min_ronin)

    @property
    def alongside_allowed(self) -> bool:
        return bool(self.windows) and not self.alongside_problem

    @property
    def free_allowed(self) -> bool:
        """RoninOS fits in the disk's free space, next to what is on it."""
        return bool(self.disk) and self.disk.free_usable

    @property
    def free_space(self) -> int:
        return self.disk.free_space if self.disk else 0

    @property
    def bounds(self) -> pr.SplitBounds:
        return pr.split_bounds(self.windows, self.probe_result.min_ronin) if self.windows else pr.SplitBounds()

    @property
    def ronin_size(self) -> int:
        return self.bounds.ronin_for(self.windows_size)

    def _reset_disk_choice(self):
        # The free space changes nothing on the disk, so it comes first; then shrinking Windows.
        self.mode = "free" if self.free_allowed else "alongside" if self.alongside_allowed else "whole"
        b = self.bounds
        self.windows_size = b.suggested if b.possible else 0

    def probe_started(self):
        # The old list goes: nothing chosen from it can be carried past the disk step.
        if self.disk:
            self._previous_disk = self.disk.path
        self.probing = True
        self.probe_error = ""
        self.probe_result = pr.ProbeResult()
        self.disk_index = -1

    def apply_probe(self, text):
        previous = self.disk.path if self.disk else self._previous_disk
        self.probing = False
        self.probe_result = pr.parse_probe(text)
        self.probe_error = "" if self.probe_result.ok else self.probe_result.error
        self.disk_index = 0 if self.disks else -1
        for i, d in enumerate(self.disks):
            if d.path == previous:
                self.disk_index = i
        self._reset_disk_choice()

    def probe_failed(self):
        self.probing = False
        self.probe_result = pr.ProbeResult()
        self.disk_index = -1
        self.probe_error = pr.PROBE_FAILED

    def choose_disk(self, index):
        if 0 <= index < len(self.disks) and index != self.disk_index:
            self.disk_index = index
            self._reset_disk_choice()

    def choose_mode(self, mode):
        if mode == "whole" or (mode == "alongside" and self.alongside_allowed) or (mode == "free" and self.free_allowed):
            self.mode = mode

    def set_windows_size(self, size):
        b = self.bounds
        if b.possible:
            self.windows_size = b.clamp(size)

    # ---- install ----
    def config(self) -> InstallConfig:
        alongside = self.mode == "alongside"
        return InstallConfig(disk=self.disk.path if self.disk else "", mode=self.mode,
                             windows_size=self.windows_size if alongside else 0, username=self.username,
                             password=self.password, hostname=self.hostname, locale=self.locale,
                             keyboard_layout=self.layout, keyboard_variant=self.variant, timezone=self.timezone)

    def read_log_tail(self, lines=10):
        self.log_tail = ""
        try:
            with open(self.paths.log, "rb") as f:
                f.seek(0, os.SEEK_END)
                size = f.tell()
                f.seek(max(0, size - 16384))
                text = f.read().decode("utf-8", "replace")
        except OSError:
            return
        rows = [r for r in text.splitlines()]
        while rows and not rows[-1].strip():
            rows.pop()
        self.log_tail = "\n".join(rows[-lines:])

    # ---- navigation ----
    @property
    def dot(self) -> int:
        return _DOT.get(self._secure_boot_from if self.step == SECURE_BOOT else self.step, 0)

    @property
    def secure_boot_due(self) -> bool:
        """RoninOS installs only with Secure Boot off, on every PC: its kernel and the drivers it signs on
        the PC don't start with it on. Each probe's answer counts, the disk step's too (owner 21 Dec)."""
        r = self.probe_result
        return r.ok and r.secure_boot

    def secure_boot_or(self, step: str) -> str:
        if self.secure_boot_due:
            # from the disk questions, Back goes to the summary (the disk step would only send it here again)
            self._secure_boot_from = LANGUAGE if self.step == LANGUAGE else SUMMARY
            return SECURE_BOOT
        return step

    def next_step(self) -> Optional[str]:
        s = self.step
        if s == LANGUAGE:
            self._preselect()
            return self.secure_boot_or(KEYBOARD)
        if s == SECURE_BOOT:
            return None                  # no going past it: Back, or restart and turn it off
        if s == KEYBOARD:
            return TIMEZONE
        if s == TIMEZONE:
            return ACCOUNT
        if s == ACCOUNT:
            return SUMMARY if self.account_ready else None
        if s == SUMMARY:
            return self.secure_boot_or(DISK)
        if s in (DISK, HOW, SPLIT) and self.secure_boot_due:
            return self.secure_boot_or(s)     # the disk step's own probe said so
        if s == DISK:
            if self.probing or not self.disk:
                return None
            if self.windows or self.free_allowed:
                return HOW
            self.mode = "whole"
            return CONFIRM
        if s == HOW:
            return SPLIT if self.mode == "alongside" and self.alongside_allowed else CONFIRM
        if s == SPLIT:
            return CONFIRM
        return None

    def back_step(self) -> Optional[str]:
        s = self.step
        if s == CONFIRM:
            if self.mode == "alongside":
                return SPLIT
            return HOW if self.windows or self.free_allowed else DISK
        if s == SECURE_BOOT:
            return self._secure_boot_from
        return {KEYBOARD: LANGUAGE, TIMEZONE: KEYBOARD, ACCOUNT: TIMEZONE, SUMMARY: ACCOUNT, DISK: SUMMARY,
                HOW: DISK, SPLIT: HOW}.get(s)
