from roninos_installer_tui import validation as v


def test_username_rules():
    assert v.username_problem("", []) == "Choose a user name."
    assert v.username_problem("Maria", []) == "Use lowercase letters, numbers, - and _, and start with a letter."
    assert v.username_problem("1abc", []) != ""
    assert v.username_problem("a" * 33, []) == "Use at most 32 characters."
    assert v.username_problem("a" * 32, []) == ""
    assert v.username_problem("_x-y_1", []) == ""
    assert v.username_problem("root", []) == "This name is already used by the system. Pick another one."
    assert v.username_problem("ronin", []) != ""
    assert v.username_problem("alex", ["alex"]) != ""
    assert v.username_problem("maria", ["alex"]) == ""
    assert v.username_problem("ma ria", []) != ""
    assert v.username_problem("maria\n", []) != ""


def test_password_rules():
    assert v.password_problem("") == "Choose a password."
    # a short one is allowed: the installer recommends a long one, it does not force it (owner 18 Dec)
    assert v.password_problem("a") == ""
    assert v.password_problem("abcde") == ""
    assert v.password_problem("abcdef") == ""
    assert v.password_problem("a b üc") == ""
    assert v.password_problem("a\nb") == "The password can't contain a line break."
    assert v.password_problem("a\rb") != ""
    assert v.passwords_match("abc", "abc")
    assert not v.passwords_match("abc", "abd")
    assert not v.passwords_match("", "")


def test_hostname_rules():
    assert v.hostname_problem("") == "Give this computer a name."
    assert v.hostname_problem("maria-pc") == ""
    assert v.hostname_problem("A1") == ""
    assert v.hostname_problem("a") == ""
    assert v.hostname_problem("-a") == "Use letters, numbers and -, and don't start or end with -."
    assert v.hostname_problem("a-") != ""
    assert v.hostname_problem("a_b") != ""
    assert v.hostname_problem("a" * 63) == ""
    assert v.hostname_problem("a" * 64) == "Use at most 63 characters."


def test_suggested_hostname():
    assert v.suggested_hostname("maria") == "maria-pc"
    assert v.suggested_hostname("ma_ria") == "ma-ria-pc"
    assert v.suggested_hostname("_x_") == "x-pc"
    assert v.suggested_hostname("___") == "my-pc"
    assert v.suggested_hostname("") == ""
    long = v.suggested_hostname("a" * 32)
    assert v.hostname_problem(long) == ""


def test_names_in_passwd(tmp_path):
    p = tmp_path / "passwd"
    p.write_text("root:x:0:0::/root:/bin/bash\nalex:x:1000:1000::/home/alex:/bin/bash\n\n")
    assert v.names_in_passwd(str(p)) == ["root", "alex"]
    assert v.names_in_passwd(str(tmp_path / "missing")) == []


def test_group_names_are_taken_too(tmp_path):
    # a name the system has as a group (audio, video, ...) stops useradd halfway through the install
    g = tmp_path / "group"
    g.write_text("root:x:0:\naudio:x:29:pulse\n")
    assert v.names_in_passwd(str(g)) == ["root", "audio"]
    from roninos_installer_tui.paths import Paths
    assert Paths().group == "/etc/group"
    assert Paths.from_environment({"RONINOS_GROUP": str(g)}).group == str(g)


def test_a_user_name_in_another_alphabet_says_how_to_type_latin_letters():
    # Russian, Greek, Arabic... keyboards get English (US) beside them (audit 18 Dec)
    msg = v.username_problem("мария", [])
    assert msg == "Use Latin letters a-z: Alt+Shift switches the keyboard to English (US)."
    assert v.username_problem("αλεξ", []) == msg
    # a Latin letter with an accent is typed on a Latin keyboard: the usual rule
    assert v.username_problem("maría", []) == "Use lowercase letters, numbers, - and _, and start with a letter."


def test_password_hint_recommends_a_longer_one():
    assert v.password_hint("") == ""
    assert v.password_hint("a") == "A longer password is safer: 12 characters or more."
    assert v.password_hint("a" * 11) != ""
    assert v.password_hint("a" * 12) == ""
