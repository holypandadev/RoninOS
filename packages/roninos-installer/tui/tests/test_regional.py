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
