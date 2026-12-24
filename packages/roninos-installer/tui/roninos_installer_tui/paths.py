"""Where the installer finds its lists, helpers and backend. Tests and demos point these at fakes."""
import os
import shlex
from dataclasses import dataclass, field
from typing import List


@dataclass
class Paths:
    supported: str = "/usr/share/i18n/SUPPORTED"
    locales: str = "/usr/share/i18n/locales"
    xkb_rules: str = "/usr/share/X11/xkb/rules/evdev.lst"
    zone_tab: str = "/usr/share/zoneinfo/zone1970.tab"
    iso3166_tab: str = ""   # empty: iso3166.tab next to zone_tab
    passwd: str = "/etc/passwd"
    group: str = "/etc/group"     # a user name can't be a group's either: useradd would refuse it
    probe: str = "/usr/lib/roninos-installer/roninos-install-probe"
    backend: str = "/usr/lib/roninos-installer/roninos-install"
    no_pkexec: bool = False
    first: bool = False           # opened by the USB stick before the desktop (RONINOS_INSTALLER_FIRST=1)
    text: bool = False            # on the text console, no desktop behind it (RONINOS_INSTALLER_TEXT=1)
    runtime_dir: str = ""
    # From the USB (cage): where the installer leaves its answers and the keyboard to reopen with,
    # and the keyboard cage runs with now (XKB_DEFAULT_LAYOUT/VARIANT). Empty: not in cage.
    restart_dir: str = ""
    keyboard_now: tuple = ("us", "")
    log: str = "/var/log/roninos-install.log"
    logo: str = "/usr/share/roninos-installer/roninos-logo.png"
    # --no-wall: no "The system will reboot now!" on the console behind the installer
    reboot: List[str] = field(default_factory=lambda: ["systemctl", "--no-wall", "reboot"])
    # reads and checks the stick in the background while the person answers (roninos-install-check)
    check: List[str] = field(default_factory=lambda: ["sudo", "-n", "systemctl", "start", "--no-block",
                                                      "roninos-install-check.service"])
    firmware_setup: List[str] = field(default_factory=lambda: ["systemctl", "--no-wall", "reboot", "--firmware-setup"])

    @classmethod
    def from_environment(cls, env=None) -> "Paths":
        """Same switches as the Qt app: RONINOS_INSTALL_PROBE, RONINOS_INSTALL_BACKEND,
        RONINOS_INSTALL_NO_PKEXEC=1, RONINOS_INSTALL_LOG, RONINOS_REBOOT_COMMAND, RONINOS_FIRMWARE_SETUP_COMMAND, RONINOS_INSTALL_CHECK_COMMAND, RONINOS_I18N_SUPPORTED,
        RONINOS_XKB_RULES, RONINOS_ZONE_TAB, RONINOS_PASSWD, RONINOS_GROUP, RONINOS_INSTALLER_LOGO, XDG_RUNTIME_DIR; plus RONINOS_I18N_LOCALES
        and RONINOS_ISO3166_TAB for the language and country names."""
        env = os.environ if env is None else env
        p = cls()
        for var, attr in (("RONINOS_INSTALL_PROBE", "probe"), ("RONINOS_INSTALL_BACKEND", "backend"),
                          ("RONINOS_INSTALL_LOG", "log"), ("RONINOS_I18N_SUPPORTED", "supported"),
                          ("RONINOS_I18N_LOCALES", "locales"), ("RONINOS_XKB_RULES", "xkb_rules"),
                          ("RONINOS_ZONE_TAB", "zone_tab"), ("RONINOS_ISO3166_TAB", "iso3166_tab"),
                          ("RONINOS_PASSWD", "passwd"), ("RONINOS_GROUP", "group"),
                          ("RONINOS_INSTALLER_LOGO", "logo")):
            if env.get(var):
                setattr(p, attr, env[var])
        p.no_pkexec = env.get("RONINOS_INSTALL_NO_PKEXEC") == "1"
        p.first = env.get("RONINOS_INSTALLER_FIRST") == "1"
        p.text = env.get("RONINOS_INSTALLER_TEXT") == "1"
        if env.get("RONINOS_REBOOT_COMMAND"):
            p.reboot = shlex.split(env["RONINOS_REBOOT_COMMAND"])
        if env.get("RONINOS_FIRMWARE_SETUP_COMMAND"):
            p.firmware_setup = shlex.split(env["RONINOS_FIRMWARE_SETUP_COMMAND"])
        if "RONINOS_INSTALL_CHECK_COMMAND" in env:      # empty: none
            p.check = shlex.split(env["RONINOS_INSTALL_CHECK_COMMAND"])
        p.runtime_dir = env.get("XDG_RUNTIME_DIR", "")
        p.restart_dir = env.get("RONINOS_INSTALLER_RESTART_DIR", "")
        # "us,ru" is Russian with English (US) beside it (roninos-keyboard-xkb): the chosen one is the last
        p.keyboard_now = ((env.get("XKB_DEFAULT_LAYOUT") or "us").split(",")[-1] or "us",
                          env.get("XKB_DEFAULT_VARIANT", "").split(",")[-1])
        return p

    def install_command(self, config_path: str, euid: int = None) -> List[str]:
        euid = os.geteuid() if euid is None else euid
        if self.no_pkexec or euid == 0:
            return [self.backend, "--config", config_path]
        return ["pkexec", self.backend, "--config", config_path]
