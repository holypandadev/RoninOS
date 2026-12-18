from conftest import APP_FIXTURES, FIXTURES
from roninos_installer_tui import regional as r


def test_languages_from_supported_with_native_names():
    langs = r.read_languages(str(FIXTURES / "SUPPORTED-small"), str(FIXTURES / "locales"))
    by = {l.locale: l for l in langs}
    assert set(by) == {"en_US.UTF-8", "es_ES.UTF-8", "ca_ES.UTF-8@valencia", "xx_YY.UTF-8"}
    assert by["es_ES.UTF-8"].name == "Español (España)"
    assert "Spanish" in by["es_ES.UTF-8"].search
    assert by["en_US.UTF-8"].name == "English (United States)"
    assert by["ca_ES.UTF-8@valencia"].name == "Català (Espanya, valencia)"
    assert by["xx_YY.UTF-8"].name == "xx_YY.UTF-8"   # no locale data: the code itself
    assert [l.name for l in langs] == sorted((l.name for l in langs), key=str.casefold)


def test_all_supported_utf8_entries_are_listed():
    langs = r.read_languages(str(APP_FIXTURES / "SUPPORTED"), str(FIXTURES / "locales"))
    assert len(langs) == 331
    assert len({l.locale for l in langs}) == 331


def test_keyboards():
    kbs = r.read_keyboards(str(APP_FIXTURES / "evdev.lst"))
    keys = {k.key: k for k in kbs}
    assert keys["us"].name == "English (US)"
    assert keys["es"].layout == "es" and keys["es"].variant == ""
    intl = [k for k in kbs if k.layout == "us" and k.variant == "intl"]
    assert intl and intl[0].key == "us:intl"


def test_zones():
    zones = r.read_zones(str(APP_FIXTURES / "zone1970.tab"), str(FIXTURES / "iso3166.tab"))
    ids = {z.id: z for z in zones}
    assert ids["Europe/Madrid"].city == "Madrid"
    assert ids["Europe/Madrid"].country == "Spain"
    assert ids["America/Argentina/Buenos_Aires"].city == "Buenos Aires"
    assert "Etc/UTC" in ids


def test_defaults():
    kbs = r.read_keyboards(str(APP_FIXTURES / "evdev.lst"))
    zones = r.read_zones(str(APP_FIXTURES / "zone1970.tab"), str(FIXTURES / "iso3166.tab"))
    assert r.default_keyboard("es_ES.UTF-8", kbs) == ("es", "")
    assert r.default_keyboard("es_MX.UTF-8", kbs) == ("latam", "")
    assert r.default_keyboard("en_US.UTF-8", kbs) == ("us", "")
    assert r.default_keyboard("de_DE.UTF-8", kbs) == ("de", "")
    assert r.default_keyboard("zz_QQ.UTF-8", kbs) == ("us", "")
    assert r.default_timezone("es_ES.UTF-8", zones) == "Europe/Madrid"
    assert r.default_timezone("en_US.UTF-8", zones) == "America/New_York"
    assert r.default_timezone("eo.UTF-8", zones) == "Etc/UTC"


def test_filter_matches_words_any_order():
    items = r.read_zones(str(APP_FIXTURES / "zone1970.tab"), str(FIXTURES / "iso3166.tab"))
    hits = [z.id for z in items if r.matches(z.search, "spain mad")]
    assert hits == ["Europe/Madrid"]
    assert r.matches("Español (España) Spanish", "espa")
    assert r.matches("anything", "")


def test_language_name_falls_back_to_the_language_file(tmp_path):
    (tmp_path / "eo").write_text('LC_ADDRESS\nlang_name "Esperanto"\nEND LC_ADDRESS\n')
    (tmp_path / "eo_US").write_text('LC_IDENTIFICATION\nlanguage "Esperanto"\nEND LC_IDENTIFICATION\n')
    assert r.language_name("eo_US.UTF-8", str(tmp_path))[0] == "Esperanto"


def test_the_user_defined_custom_layout_is_not_offered():
    # audit 18 Dec: "A user-defined custom Layout" has no keys until someone writes it; chosen, the
    # installer could reopen with no working keyboard
    kbs = r.read_keyboards(str(APP_FIXTURES / "evdev.lst"))
    assert "custom" not in {k.layout for k in kbs}
    assert "English (US)" in {k.name for k in kbs}


def _locale(d, name, lang_name, country_name, language, territory):
    (d / name).write_text(f'LC_IDENTIFICATION\nlanguage "{language}"\nterritory "{territory}"\nEND LC_IDENTIFICATION\n'
                          f'LC_ADDRESS\nlang_name "{lang_name}"\ncountry_name "{country_name}"\nEND LC_ADDRESS\n',
                          encoding="utf-8")


def test_on_the_text_console_names_it_cannot_draw_are_in_english(tmp_path):
    # the console's font has Latin, Greek and Cyrillic letters only: "日本語" or "العربية" were
    # drawn as boxes (Fable 18 Dec); search still finds the native name
    loc = tmp_path / "locales"
    loc.mkdir()
    _locale(loc, "ja_JP", "日本語", "日本", "Japanese", "Japan")
    _locale(loc, "ar_EG", "العربية", "مصر", "Arabic", "Egypt")
    _locale(loc, "ru_RU", "русский", "Россия", "Russian", "Russia")
    _locale(loc, "el_GR", "ελληνικά", "Ελλάδα", "Greek", "Greece")
    _locale(loc, "es_ES", "español", "España", "Spanish", "Spain")
    sup = tmp_path / "SUPPORTED"
    sup.write_text("ja_JP.UTF-8 UTF-8\nar_EG.UTF-8 UTF-8\nru_RU.UTF-8 UTF-8\nel_GR.UTF-8 UTF-8\nes_ES.UTF-8 UTF-8\n")
    by = {l.locale: l for l in r.read_languages(str(sup), str(loc), console=True)}
    assert by["ja_JP.UTF-8"].name == "Japanese (Japan)"
    assert by["ar_EG.UTF-8"].name == "Arabic (Egypt)"
    assert by["ru_RU.UTF-8"].name == "Русский (Россия)"         # the console font has Cyrillic
    assert by["el_GR.UTF-8"].name == "Ελληνικά (Ελλάδα)"         # and Greek
    assert by["es_ES.UTF-8"].name == "Español (España)"
    assert "日本語" in by["ja_JP.UTF-8"].search
    # on the desktop, every name is its own
    by = {l.locale: l for l in r.read_languages(str(sup), str(loc))}
    assert by["ja_JP.UTF-8"].name == "日本語 (日本)"
