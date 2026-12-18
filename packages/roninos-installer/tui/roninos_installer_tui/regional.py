"""Languages, keyboards and time zones read from the system's own lists."""
import os
import re
from dataclasses import dataclass
from typing import List, Tuple

_LOCALE = re.compile(r"([a-z]{2,3})(?:_([A-Z]{2}))?(?:\.[^@]*)?(?:@(.*))?")
_UNI = re.compile(r"<U([0-9A-Fa-f]{4,6})>")


@dataclass
class Language:
    locale: str
    name: str
    search: str


@dataclass
class Keyboard:
    layout: str
    variant: str
    name: str

    @property
    def key(self) -> str:
        return f"{self.layout}:{self.variant}" if self.variant else self.layout


@dataclass
class Zone:
    id: str
    city: str
    country: str
    countries: Tuple[str, ...]
    comment: str = ""

    @property
    def search(self) -> str:
        return f"{self.city} {self.country} {self.id} {self.comment}"


def split_locale(locale: str):
    m = _LOCALE.fullmatch(locale)
    if not m:
        return "", "", ""
    return m.group(1), m.group(2) or "", m.group(3) or ""


def matches(haystack: str, query: str) -> bool:
    """Every word of the query appears somewhere (any order, any case)."""
    h = haystack.casefold()
    return all(w in h for w in query.casefold().split())


def _locale_fields(locales_dir: str, name: str, depth: int = 0) -> dict:
    """lang_name / country_name / language / territory from a glibc locale source file, following copy."""
    out = {}
    if depth > 4:
        return out
    try:
        with open(os.path.join(locales_dir, name), encoding="utf-8", errors="replace") as f:
            text = f.read()
    except OSError:
        return out
    section = ""
    for raw in text.splitlines():
        line = raw.strip()
        if not line or line.startswith(("%", "#")):
            continue
        word, _, rest = line.partition(" ")
        if word in ("LC_ADDRESS", "LC_IDENTIFICATION"):
            section = word
            continue
        if word == "END":
            section = ""
            continue
        if not section:
            continue
        value = rest.strip()
        if value.startswith('"') and value.endswith('"'):
            value = _UNI.sub(lambda m: chr(int(m.group(1), 16)), value[1:-1])
        if word == "copy" and section == "LC_ADDRESS":
            for k, v in _locale_fields(locales_dir, value, depth + 1).items():
                if k in ("lang_name", "country_name"):
                    out.setdefault(k, v)
        elif section == "LC_ADDRESS" and word in ("lang_name", "country_name"):
            out[word] = value
        elif section == "LC_IDENTIFICATION" and word in ("language", "territory"):
            out[word] = value
    return out


def console_draws(text: str) -> bool:
    """True when the text console's font (Uni2: Latin, Greek, Cyrillic) can draw every letter."""
    import unicodedata
    return all(not c.isalpha() or unicodedata.name(c, "").startswith(("LATIN", "GREEK", "CYRILLIC")) for c in text)


def language_name(locale: str, locales_dir: str, console: bool = False):
    """("Español (España)", "Spanish Spain ...") or the locale itself when nothing is known. On the
    text console (console=True), a name its font cannot draw is given in English: "Japanese (Japan)"."""
    lang, territory, modifier = split_locale(locale)
    if not lang:
        return locale, locale
    file = lang + (f"_{territory}" if territory else "") + (f"@{modifier}" if modifier else "")
    f = _locale_fields(locales_dir, file)
    if not f.get("lang_name"):
        # Some regional files (eo_US) leave the names to the language's own file (eo).
        for k, v in _locale_fields(locales_dir, lang).items():
            f.setdefault(k, v)
    native = f.get("lang_name", "")
    if not native:
        return locale, f"{locale} {f.get('language', '')} {f.get('territory', '')}".strip()
    name = native[:1].upper() + native[1:]
    extra = []
    if f.get("country_name"):
        extra.append(f["country_name"])
    if modifier and modifier not in ("latin", "cyrillic"):
        extra.append(modifier)
    if extra:
        name += " (" + ", ".join(extra) + ")"
    search = " ".join(x for x in (name, f.get("language", ""), f.get("territory", ""), locale) if x)
    if console and not console_draws(name) and f.get("language"):
        english = f["language"] + (f" ({f['territory']})" if f.get("territory") else "")
        if modifier and modifier not in ("latin", "cyrillic"):
            english = english[:-1] + f", {modifier})" if english.endswith(")") else f"{english} ({modifier})"
        name = english
    return name, search


def read_languages(supported_path: str, locales_dir: str, console: bool = False) -> List[Language]:
    out, seen = [], set()
    try:
        with open(supported_path, encoding="utf-8", errors="replace") as f:
            lines = f.read().splitlines()
    except OSError:
        return out
    for line in lines:
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        parts = line.split()
        if len(parts) < 2 or parts[1] != "UTF-8" or parts[0] in seen:
            continue
        seen.add(parts[0])
        name, search = language_name(parts[0], locales_dir, console)
        out.append(Language(parts[0], name, search))
    out.sort(key=lambda l: l.name.casefold())
    return out


def read_keyboards(evdev_lst: str) -> List[Keyboard]:
    out = []
    try:
        with open(evdev_lst, encoding="utf-8", errors="replace") as f:
            lines = f.read().splitlines()
    except OSError:
        return out
    section = ""
    for raw in lines:
        line = raw.strip()
        if line.startswith("! "):
            section = line[2:].strip()
            continue
        if not line or section not in ("layout", "variant"):
            continue
        name, _, desc = line.partition(" ")
        desc = desc.strip()
        if not desc:
            continue
        if section == "layout":
            if name == "custom":    # "A user-defined custom Layout": empty until someone writes it
                continue
            out.append(Keyboard(name, "", desc))
        else:
            layout, sep, rest = desc.partition(": ")
            if sep:
                out.append(Keyboard(layout, name, rest.strip()))
    out.sort(key=lambda k: k.name.casefold())
    return out


def read_countries(iso3166_tab: str) -> dict:
    names = {}
    try:
        with open(iso3166_tab, encoding="utf-8", errors="replace") as f:
            for line in f:
                if line.startswith("#") or "\t" not in line:
                    continue
                code, name = line.rstrip("\n").split("\t", 1)
                names[code] = name.strip()
    except OSError:
        pass
    return names


def read_zones(zone_tab: str, iso3166_tab: str = "") -> List[Zone]:
    """In the file's order (a country's main zone first), plus Etc/UTC at the end."""
    if not iso3166_tab:
        iso3166_tab = os.path.join(os.path.dirname(zone_tab), "iso3166.tab")
    countries = read_countries(iso3166_tab)
    out = []
    try:
        with open(zone_tab, encoding="utf-8", errors="replace") as f:
            lines = f.read().splitlines()
    except OSError:
        lines = []
    for line in lines:
        if not line.strip() or line.startswith("#"):
            continue
        cols = line.split("\t")
        if len(cols) < 3:
            continue
        codes = tuple(c for c in cols[0].split(",") if c)
        zid = cols[2]
        city = zid.rsplit("/", 1)[-1].replace("_", " ")
        all_names = " ".join(countries.get(c, c) for c in codes)
        country = countries.get(codes[0], codes[0]) if codes else ""
        out.append(Zone(zid, city, country, codes, (cols[3] if len(cols) > 3 else "") + " " + all_names))
    out.append(Zone("Etc/UTC", "UTC", "", (), "Coordinated Universal Time"))
    return out


_EXACT_KB = {"fr_CA": ("ca", ""), "fr_CH": ("ch", "fr"), "de_CH": ("ch", ""), "en_GB": ("gb", ""),
             "en_IE": ("ie", ""), "es_ES": ("es", ""), "pt_BR": ("br", ""), "pt_PT": ("pt", "")}
# languages written in Latin letters whose country's own keyboard types another script (Fable 18 Dec:
# Malay preselected Jawi); tests/installer.bats checks every language against xkb-data
_EXACT_KB.update({"be_BY@latin": ("by", "latin"), "sr_RS@latin": ("rs", "latin"), "crh_UA": ("ua", "crh"),
                  "rif_MA": ("ma", "rif"), "sq_MK": ("al", ""), "tt_RU@iqtelif": ("us", ""),
                  "ms_MY": ("us", ""), "sw_TZ": ("us", ""), "mjw_IN": ("us", ""), "om_ET": ("us", ""),
                  "aa_ET": ("us", ""), "sid_ET": ("us", ""), "so_ET": ("us", "")})
_LANG_KB = {"en": "us", "es": "latam", "ar": "ara"}
_MAIN_ZONE = {
    "US": "America/New_York", "BR": "America/Sao_Paulo", "RU": "Europe/Moscow", "CA": "America/Toronto",
    "AU": "Australia/Sydney", "MX": "America/Mexico_City", "AR": "America/Argentina/Buenos_Aires",
    "CN": "Asia/Shanghai", "ID": "Asia/Jakarta", "KZ": "Asia/Almaty", "CL": "America/Santiago",
    "EC": "America/Guayaquil", "ES": "Europe/Madrid", "PT": "Europe/Lisbon", "DE": "Europe/Berlin",
    "NZ": "Pacific/Auckland", "UA": "Europe/Kyiv", "MN": "Asia/Ulaanbaatar", "CD": "Africa/Kinshasa",
}


def default_keyboard(locale: str, keyboards: List[Keyboard]) -> Tuple[str, str]:
    have = {(k.layout, k.variant) for k in keyboards}
    lang, territory, modifier = split_locale(locale)
    exact = (_EXACT_KB.get(f"{lang}_{territory}@{modifier}") if modifier else None) or _EXACT_KB.get(f"{lang}_{territory}")
    if exact and exact in have:
        return exact
    by_lang = _LANG_KB.get(lang)
    if by_lang and (by_lang, "") in have:
        return by_lang, ""
    if territory and (territory.lower(), "") in have:
        return territory.lower(), ""
    if lang and (lang, "") in have:
        return lang, ""
    return "us", ""


def default_timezone(locale: str, zones: List[Zone]) -> str:
    ids = {z.id for z in zones}
    _, country, _ = split_locale(locale)
    if country:
        main = _MAIN_ZONE.get(country)
        if main in ids:
            return main
        for z in zones:
            if z.countries and z.countries[0] == country:
                return z.id
        for z in zones:
            if country in z.countries:
                return z.id
    return "Etc/UTC"
