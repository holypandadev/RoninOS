#include <QSignalSpy>
#include <QTemporaryDir>
#include <QtTest>

#include "desktopsettings.h"
#include "extras.h"
#include "fakes.h"
#include "jsonfile.h"
#include "pluginneeds.h"
#include "pluginplaces.h"

// Plugins & Themes: the registry's lists, and installing through Dux Shell. Nothing leaves this PC here.
class TstExtras : public QObject
{
    Q_OBJECT
    QTemporaryDir *home = nullptr;
    FakeCommands *cmd = nullptr;
    DesktopSettings *desktop = nullptr;
    Extras *extras = nullptr;
    QHash<QString, QByteArray> answers;
    QSet<QString> packages;            // installed on this PC
    QStringList brought;               // asked for with a plugin
    bool bringOk = true;
    QSet<QString> ours;                // brought by RoninHub, as its helper wrote down
    QStringList takenOut;
    bool takeOk = true;
    QStringList order;


    static QByteArray fixture(const char *name)
    {
        QFile f(QStringLiteral(FIXTURES "/extras/") + QLatin1String(name));
        return f.open(QIODevice::ReadOnly) ? f.readAll() : QByteArray();
    }
    QString dms(const char *file) const { return home->path() + "/.config/dms/" + file; }
    static void put(const QString &path, const QByteArray &text)
    {
        QDir().mkpath(QFileInfo(path).path());
        QFile f(path);
        QVERIFY(f.open(QIODevice::WriteOnly));
        f.write(text);
    }
    static QVariantMap one(const QVariantList &list, const QString &id)
    {
        for (const QVariant &v : list)
            if (v.toMap().value("id").toString() == id)
                return v.toMap();
        return {};
    }
    void make()
    {
        delete extras;
        extras = new Extras(cmd, desktop, home->path(), home->path() + "/cache",
                            [this](const QString &what, std::function<void(const QByteArray &)> done) { done(answers.value(what)); });
        extras->setRetryDelay(1);
        extras->setPackages({[this] { return packages; }, [this](const QStringList &p, std::function<void(bool)> done) {
                                 brought << p;
                                 order << cmd->calls.filter("plugins install");
                                 if (bringOk)
                                     for (const QString &one : p)
                                         packages.insert(one);
                                 done(bringOk);
                             }, [this] { return ours; }, [this](const QStringList &p, std::function<void(const QStringList &)> done) {
                                 takenOut << p;
                                 done(takeOk ? p : QStringList{});
                             }});
    }

private slots:
    void init()
    {
        home = new QTemporaryDir;
        put(dms("settings.json"), "{\"currentThemeName\":\"dynamic\",\"keep\":7}");
        qputenv("RONINHUB_EXTRA_PACKAGES", SHIPPED_DATA "/extra-packages.json");
        packages = {"wl-mirror"};
        brought.clear();
        order.clear();
        bringOk = takeOk = true;
        ours.clear();
        takenOut.clear();
        cmd = new FakeCommands;
        cmd->outputs["dpkg-query -W -f=${Version} dms"] = "2.2.1+roninos1";
        cmd->outputs["dms ipc call plugins status barClock"] = "loaded\n";
        desktop = new DesktopSettings(cmd, FIXTURES "/looks", home->path());
        desktop->setThemesDir(SHIPPED_THEMES);
        answers = {{"plugins", fixture("plugins.json")}, {"themes", fixture("themes.json")}};
        make();
    }
    void cleanup()
    {
        delete extras;
        extras = nullptr;
        delete desktop;
        delete cmd;
        delete home;
    }

    void only_what_runs_on_roninos()
    {
        const auto fits = [](const char *json) { return Extras::fits(QJsonDocument::fromJson(json).object(), "2.2.1+roninos1"); };
        QVERIFY(fits("{}"));
        QVERIFY(fits("{\"compositors\":[\"any\"],\"distro\":[\"any\"],\"requires_dms\":\">=2.2.0\"}"));
        QVERIFY(fits("{\"compositors\":[\"niri\",\"hyprland\"],\"distro\":[\"debian\"]}"));
        QVERIFY(!fits("{\"compositors\":[\"niri\"]}"));
        QVERIFY(!fits("{\"distro\":[\"arch\"]}"));
        QVERIFY(!fits("{\"status\":[\"broken\"]}"));
        QVERIFY(!fits("{\"app\":{\"id\":\"x\"}}"));
        QVERIFY(!fits("{\"requires_dms\":\">=2.3.0\"}"));
        QVERIFY(!fits("{\"requires_dms\":\">2.2.1\"}"));
        QVERIFY(fits("{\"requires_dms\":\">=2.2.1\"}"));
        QVERIFY(fits("{\"requires_dms\":\">=1.10\"}"));
    }
    void lists_the_registry_safely()
    {
        extras->refresh();
        QCOMPARE(extras->state(), QStringLiteral("ready"));
        QStringList ids;
        for (const QVariant &p : extras->plugins())
            ids << p.toMap().value("id").toString();
        QCOMPARE(ids, QStringList({"barClock", "cavaDesk", "shellHooks"}));   // most liked first; not the niri, broken or "../evil" ones
        const QVariantMap clock = one(extras->plugins(), "barClock");
        QCOMPARE(clock.value("places").toStringList(), QStringList("Bar"));
        QCOMPARE(clock.value("brings").toStringList(), QStringList());   // it is here
        QCOMPARE(clock.value("repo").toString(), QString());   // not https
        QCOMPARE(one(extras->plugins(), "cavaDesk").value("category").toString(), QStringLiteral("media"));
        // themes: a plain one, and one whose colours come from its default flavour and accent
        QCOMPARE(extras->themes().size(), 2);
        QCOMPARE(one(extras->themes(), "nightOwl").value("dark").toMap().value("primary").toString(), QStringLiteral("#82aaff"));
        const QVariantMap mocha = one(extras->themes(), "manyFlavours").value("dark").toMap();
        QCOMPARE(mocha.value("surface").toString(), QStringLiteral("#1e1e2e"));
        QCOMPARE(mocha.value("primary").toString(), QStringLiteral("#cba6f7"));
    }
    void without_internet_it_says_so_then_shows_the_last_list()
    {
        const auto good = answers;
        answers.clear();
        extras->refresh();
        QCOMPARE(extras->state(), QStringLiteral("error"));
        answers = good;
        extras->retry();
        QCOMPARE(extras->state(), QStringLiteral("ready"));
        answers = {{"plugins", "<html>sign in</html>"}, {"themes", {}}};
        make();   // opened again without internet
        extras->refresh();
        QCOMPARE(extras->state(), QStringLiteral("ready"));
        QCOMPARE(extras->plugins().size(), 3);
    }
    void installing_a_plugin_turns_it_on()
    {
        extras->refresh();
        cmd->outputs["dms ipc call plugins enable barClock"] = "PLUGIN_ENABLE_SUCCESS: barClock";
        cmd->leaves["dms plugins install barClock"] = [this] { put(dms("plugins/barClock/plugin.json"), "{\"id\":\"barClock\",\"name\":\"Bar Clock\",\"type\":\"widget\"}"); };
        QSignalSpy done(extras, &Extras::done), failed(extras, &Extras::failed);
        extras->installPlugin("barClock");
        QCOMPARE(failed.count(), 0);
        QCOMPARE(done.count(), 1);
        QVERIFY(done.at(0).at(0).toString().startsWith("Bar Clock is on"));
        QCOMPARE(cmd->calls.filter("plugin"), QStringList({"dms plugins install barClock", "dms ipc call plugin-scan scan", "dms ipc call plugins enable barClock", "dms ipc call plugins status barClock"}));
        QCOMPARE(extras->working(), QString());
        QVERIFY(one(extras->plugins(), "barClock").value("installed").toBool());
    }
    // Owner, 23 Dec: installing is easy and automatic. What a plugin needs comes first, then the plugin.
    void what_a_plugin_needs_comes_with_it()
    {
        packages.clear();
        const QByteArray old = qgetenv("PATH");
        qputenv("PATH", "/nonexistent");
        const auto path = qScopeGuard([&old] { qputenv("PATH", old); });
        extras->refresh();
        QCOMPARE(one(extras->plugins(), "barClock").value("brings").toStringList(), QStringList("wl-mirror"));
        bringOk = false;
        QSignalSpy failed(extras, &Extras::failed);
        extras->installPlugin("barClock");
        QCOMPARE(failed.count(), 1);
        QCOMPARE(extras->working(), QString());
        QVERIFY(cmd->calls.filter("plugins install").isEmpty());   // half a plugin is no plugin
        bringOk = true;
        cmd->leaves["dms plugins install barClock"] = [this] { put(dms("plugins/barClock/plugin.json"), "{\"id\":\"barClock\",\"name\":\"Bar Clock\",\"type\":\"widget\"}"); };
        cmd->outputs["dms ipc call plugins enable barClock"] = "PLUGIN_ENABLE_SUCCESS: barClock";
        QSignalSpy done(extras, &Extras::done);
        extras->installPlugin("barClock");
        QTRY_COMPARE(done.count(), 1);
        QCOMPARE(done.at(0).at(0).toString(), QStringLiteral("Bar Clock is on. Added with it: wl-mirror"));
        QCOMPARE(brought, QStringList({"wl-mirror", "wl-mirror"}));
        QVERIFY(order.isEmpty());
        QVERIFY(cmd->calls.contains("dms plugins install barClock"));
    }
    // VM, 23 Dec: slurp put in with apt while RoninHub was open was asked for again, and the plugin was
    // refused; taken out with apt, it wasn't asked for, and the plugin came without it.
    void what_is_here_is_looked_at_again()
    {
        const QByteArray old = qgetenv("PATH");
        qputenv("PATH", "/nonexistent");
        const auto path = qScopeGuard([&old] { qputenv("PATH", old); });
        const auto brings = [this] { return one(extras->plugins(), "barClock").value("brings").toStringList(); };
        extras->look();
        QCOMPARE(extras->state(), QString());   // the page was never opened: nothing to show
        extras->refresh();
        QCOMPARE(brings(), QStringList());
        packages.clear();
        extras->look();
        QCOMPARE(brings(), QStringList("wl-mirror"));
        // the click comes before anyone says something changed
        packages = {"wl-mirror"};
        extras->installPlugin("barClock");
        QVERIFY(brought.isEmpty());
        QTRY_COMPARE(extras->working(), QString());
        packages.clear();
        extras->installPlugin("barClock");
        QCOMPARE(brought, QStringList("wl-mirror"));
    }
    // Owner, 23 Dec: what came with a plugin goes with it, never what the person had before it.
    void what_came_with_a_plugin_goes_with_it()
    {
        const auto here = [this](const char *id, const char *more = "") {
            put(dms("plugins/") + id + "/plugin.json", QByteArray("{\"id\":\"") + id + "\",\"name\":\"One\",\"type\":\"widget\"" + more + "}");
        };
        const auto takes = [this] { extras->refresh(); extras->retry(); return one(extras->plugins(), "barClock").value("takes").toStringList(); };
        QSignalSpy done(extras, &Extras::done);
        here("barClock");
        // there before it: RoninHub's helper wrote nothing down
        QCOMPARE(takes(), QStringList());
        extras->removePlugin("barClock");
        QVERIFY(takenOut.isEmpty());
        QCOMPARE(done.takeLast().at(0).toString(), QStringLiteral("Bar Clock was removed"));
        // brought by RoninHub, but another plugin here uses it, however it says so
        ours = {"wl-mirror", "jq"};
        for (const char *says : {",\"dependencies\":[\"wl-mirror (optional)\"]", ",\"requires\":[\"slurp or wl-mirror\"]"}) {
            here("mine", says);
            QCOMPARE(takes(), QStringList());
        }
        // nobody else does: it goes, and only it
        here("mine");
        QCOMPARE(takes(), QStringList("wl-mirror"));
        extras->removePlugin("barClock");
        QCOMPARE(takenOut, QStringList("wl-mirror"));
        QCOMPARE(done.takeLast().at(0).toString(), QStringLiteral("Bar Clock was removed. Removed with it: wl-mirror"));
        QCOMPARE(extras->working(), QString());
        // no password given: the plugin went, the program stays, and it isn't said to be gone
        takeOk = false;
        extras->removePlugin("barClock");
        QCOMPARE(done.takeLast().at(0).toString(), QStringLiteral("Bar Clock was removed"));
        // the plugin couldn't go: neither does what it uses
        takenOut.clear();
        cmd->exitCode = 1;
        extras->removePlugin("barClock");
        QVERIFY(takenOut.isEmpty());
    }
    void needs_as_authors_write_them()
    {
        const QHash<QString, QString> list{{"jq", "jq"}, {"podman", "podman"}, {"python", "python3"}, {"wl-copy", "wl-clipboard"}};
        const auto check = [&](const QStringList &needs, const QSet<QString> &have = {}, const QString &program = {}) {
            const PluginNeeds n = pluginNeeds(needs, list, have, [&](const QString &p) { return p == program; });
            return n.possible ? n.packages.join(' ') : QStringLiteral("no");
        };
        QCOMPARE(check({}), QString());
        QCOMPARE(check({"jq", "wl-copy", "jq"}), QStringLiteral("jq wl-clipboard"));
        QCOMPARE(check({"jq"}, {"jq"}), QString());
        QCOMPARE(check({"python >= 3.10"}), QStringLiteral("python3"));
        QCOMPARE(check({"docker or podman"}), QStringLiteral("podman"));
        QCOMPARE(check({"docker or podman"}, {}, "docker"), QString());
        QCOMPARE(check({"helper (optional, for more)"}), QString());
        QCOMPARE(check({"somethingelse"}), QStringLiteral("no"));
        QCOMPARE(check({"somethingelse"}, {}, "somethingelse"), QString());
        QCOMPARE(check({"-rf"}, {}, "-rf"), QStringLiteral("no"));
    }
    void it_shows_in_the_bar_and_goes_with_the_plugin()
    {
        const QByteArray before = "{\"keep\":7,\"barConfigs\":[{\"id\":\"default\",\"enabled\":true,\"rightWidgets\":[\"systemTray\",\"powerMenuButton\"]}],\"desktopWidgetInstances\":[]}";
        put(dms("settings.json"), before);
        put(dms("plugins/barClock/plugin.json"), "{\"id\":\"barClock\",\"name\":\"Bar Clock\",\"type\":\"widget\"}");
        extras->refresh();
        cmd->outputs["dms ipc call plugins enable barClock"] = "PLUGIN_ENABLE_SUCCESS: barClock";
        const auto right = [this] { return readJsonObject(dms("settings.json")).value("barConfigs").toArray().at(0).toObject().value("rightWidgets").toArray(); };
        extras->setPluginOn("barClock", true);
        QCOMPARE(right().size(), 3);
        QCOMPARE(right().at(0).toObject().value("id").toString(), QStringLiteral("barClock"));
        extras->setPluginOn("barClock", true);
        QCOMPARE(right().size(), 3);   // once
        extras->removePlugin("barClock");
        QCOMPARE(readJsonObject(dms("settings.json")), QJsonDocument::fromJson(before).object());
    }
    void each_kind_of_plugin_has_its_place()
    {
        const auto json = [](const char *t) { return QJsonDocument::fromJson(t).object(); };
        const QJsonObject s = json("{\"barConfigs\":[{\"id\":\"a\",\"enabled\":false,\"rightWidgets\":[]},{\"id\":\"b\",\"island\":true,\"islandHomeLayout\":[{\"id\":\"clock\"}]}],"
                                   "\"controlCenterWidgets\":[{\"id\":\"user\"}]}");
        const QJsonObject bar = withPlugin(s, "x", "X", PluginPlace::Bar);
        QCOMPARE(bar.value("barConfigs").toArray().at(0), s.value("barConfigs").toArray().at(0));   // not the hidden one
        QCOMPARE(bar.value("barConfigs").toArray().at(1).toObject().value("islandHomeLayout").toArray().size(), 2);
        QCOMPARE(withoutPlugin(bar, "x"), s);
        const QJsonObject centre = withPlugin(s, "x", "X", PluginPlace::ControlCentre);
        QCOMPARE(centre.value("controlCenterWidgets").toArray().at(1).toObject().value("id").toString(), QStringLiteral("plugin_x"));
        QCOMPARE(withoutPlugin(centre, "x"), s);
        const QJsonObject desk = withPlugin(withPlugin(s, "x", "X", PluginPlace::Desktop), "x", "X", PluginPlace::Desktop);
        QCOMPARE(desk.value("desktopWidgetInstances").toArray().size(), 1);
        QCOMPARE(withoutPlugin(desk, "x").value("desktopWidgetInstances").toArray().size(), 0);
        QCOMPARE(withPlugin(s, "x", "X", PluginPlace::None), s);
        QCOMPARE(withoutPlugin(s, "clock").value("controlCenterWidgets"), s.value("controlCenterWidgets"));
    }
    // A look replaces the bar: the plugins in it stay, and the look is still marked as the one in use.
    void a_look_keeps_the_plugins_in_the_bar()
    {
        put(dms("plugins/barClock/plugin.json"), "{\"id\":\"barClock\",\"name\":\"Bar Clock\"}");
        QDir().mkpath(home->path() + "/looks/one");
        put(home->path() + "/looks/one/look.json", "{\"name\":\"One\",\"keys\":{\"barConfigs/default\":{\"id\":\"default\",\"rightWidgets\":[\"clock\"]}}}");
        put(dms("settings.json"), "{\"barConfigs\":[{\"id\":\"default\",\"rightWidgets\":[{\"id\":\"barClock\"},\"battery\"]}]}");
        DesktopSettings d(cmd, home->path() + "/looks", home->path());
        QVERIFY(!d.looks().first().toMap().value("current").toBool());
        d.applyLook("one");
        const QJsonArray right = readJsonObject(dms("settings.json")).value("barConfigs").toArray().at(0).toObject().value("rightWidgets").toArray();
        QCOMPARE(right.size(), 2);
        QCOMPARE(right.at(0).toObject().value("id").toString(), QStringLiteral("barClock"));
        QVERIFY(d.looks().first().toMap().value("current").toBool());
    }
    void the_shell_gets_time_to_find_a_new_plugin()
    {
        extras->refresh();
        cmd->outputs["dms ipc call plugins enable barClock"] = "PLUGIN_NOT_FOUND: barClock";
        QSignalSpy done(extras, &Extras::done), failed(extras, &Extras::failed);
        extras->installPlugin("barClock");
        QCOMPARE(done.count() + failed.count(), 0);
        QCOMPARE(extras->working(), QStringLiteral("barClock"));
        cmd->outputs["dms ipc call plugins enable barClock"] = "PLUGIN_ENABLE_SUCCESS: barClock";
        QTRY_COMPARE(done.count(), 1);
        QCOMPARE(failed.count(), 0);
    }
    // Only "loaded" is on: not "disabled", no answer, nor a plugin the shell doesn't know (review 23 Dec)
    void a_plugin_that_isnt_loaded_isnt_called_on_data()
    {
        QTest::addColumn<QString>("answer");
        QTest::newRow("its own check failed") << "disabled";
        QTest::newRow("no answer") << "";
        QTest::newRow("unknown to the shell") << "PLUGIN_NOT_FOUND: barClock";
    }
    void a_plugin_that_isnt_loaded_isnt_called_on()
    {
        QFETCH(QString, answer);
        put(dms("plugins/barClock/plugin.json"), "{\"id\":\"barClock\",\"name\":\"Bar Clock\",\"type\":\"widget\"}");
        put(dms("settings.json"), "{\"barConfigs\":[{\"id\":\"default\",\"rightWidgets\":[]}]}");
        extras->refresh();
        cmd->outputs["dms ipc call plugins enable barClock"] = "PLUGIN_ENABLE_SUCCESS: barClock";
        cmd->outputs["dms ipc call plugins status barClock"] = answer;
        QSignalSpy done(extras, &Extras::done), failed(extras, &Extras::failed);
        extras->setPluginOn("barClock", true);
        QTRY_COMPARE(failed.count(), 1);
        QCOMPARE(done.count(), 0);
        QVERIFY(pluginsInBar(readJsonObject(dms("settings.json")), {"barClock"}).isEmpty());
    }
    void a_plugin_that_couldnt_be_removed_stays_as_it_was()
    {
        put(dms("plugins/barClock/plugin.json"), "{\"id\":\"barClock\",\"name\":\"Bar Clock\",\"type\":\"widget\"}");
        put(dms("plugin_settings.json"), "{\"barClock\":{\"enabled\":true}}");
        put(dms("settings.json"), "{\"barConfigs\":[{\"id\":\"default\",\"rightWidgets\":[{\"id\":\"barClock\"}]}]}");
        extras->refresh();
        cmd->exitCode = 1;
        QSignalSpy failed(extras, &Extras::failed);
        extras->removePlugin("barClock");
        QCOMPARE(failed.count(), 1);
        QVERIFY(cmd->calls.contains("dms ipc call plugins enable barClock"));
        QCOMPARE(pluginsInBar(readJsonObject(dms("settings.json")), {"barClock"}), QStringList("barClock"));
    }
    void a_failed_install_says_so()
    {
        extras->refresh();
        cmd->exitCode = 1;
        QSignalSpy failed(extras, &Extras::failed);
        extras->installPlugin("barClock");
        QCOMPARE(failed.count(), 1);
        QCOMPARE(extras->working(), QString());
        QVERIFY(cmd->calls.filter("enable").isEmpty());
        extras->installPlugin("../evil");   // not in the list: nothing runs
        QVERIFY(cmd->calls.filter("evil").isEmpty());
    }
    void switches_and_removes()
    {
        put(dms("plugins/barClock/plugin.json"), "{\"id\":\"barClock\",\"name\":\"Bar Clock\",\"type\":\"widget\"}");
        put(dms("plugins/cavaDesk/plugin.json"), "{\"id\":\"cavaDesk\",\"name\":\"Cava\",\"type\":\"desktop\"}");
        put(dms("plugins/mine/plugin.json"), "{\"id\":\"mine\",\"name\":\"Mine\"}");
        put(dms("plugin_settings.json"), "{\"barClock\":{\"enabled\":true}}");
        extras->refresh();
        QVERIFY(one(extras->plugins(), "barClock").value("on").toBool());
        QVERIFY(!one(extras->plugins(), "cavaDesk").value("canSwitch").toBool());
        QVERIFY(one(extras->plugins(), "mine").value("installed").toBool());   // put there by hand
        QVERIFY(!one(extras->plugins(), "mine").value("on").toBool());
        cmd->outputs["dms ipc call plugins disable barClock"] = "PLUGIN_DISABLE_SUCCESS: barClock";
        QSignalSpy failed(extras, &Extras::failed), done(extras, &Extras::done);
        extras->setPluginOn("barClock", false);
        QCOMPARE(failed.count(), 0);
        extras->removePlugin("barClock");
        QVERIFY(cmd->calls.contains("dms plugins uninstall barClock"));
        QCOMPARE(done.count(), 1);
    }
    void a_theme_is_saved_and_used_then_removed()
    {
        extras->refresh();
        extras->useTheme("nightOwl");
        const QString file = dms("themes/nightOwl/theme.json");
        QCOMPARE(readJsonObject(file).value("name").toString(), QStringLiteral("Night Owl"));
        QJsonObject s = readJsonObject(dms("settings.json"));
        QCOMPARE(s.value("currentThemeName").toString(), QStringLiteral("custom"));
        QCOMPARE(s.value("currentThemeCategory").toString(), QStringLiteral("registry"));
        QCOMPARE(s.value("customThemeFile").toString(), file);
        QCOMPARE(s.value("keep").toInt(), 7);
        QVERIFY(one(extras->themes(), "nightOwl").value("current").toBool());
        // the desktop lets go of its colours first: with the file gone at once it said "Failed to read theme file"
        QSignalSpy done(extras, &Extras::done);
        extras->setLetGoDelay(200);
        extras->removeTheme("nightOwl");
        extras->removeTheme("nightOwl");   // a second click
        QVERIFY(QFile::exists(file));
        QCOMPARE(done.count(), 0);
        extras->useTheme("nightOwl");      // chosen again before it went
        done.clear();
        QTest::qWait(400);
        QVERIFY(QFile::exists(file));
        QCOMPARE(done.count(), 0);
        extras->removeTheme("nightOwl");
        QVERIFY(QFile::exists(file));
        QTRY_COMPARE(done.count(), 1);
        QVERIFY(!QFile::exists(dms("themes/nightOwl")));
        s = readJsonObject(dms("settings.json"));
        QVERIFY(s.value("customThemeFile").toString() != file);
        QVERIFY(s.value("currentThemeCategory").toString() != QLatin1String("registry"));
        QVERIFY(!one(extras->themes(), "nightOwl").value("current").toBool());
        // RoninHub closed before it went: it goes then, unless it was chosen again
        extras->setLetGoDelay(60000);
        for (const bool again : {true, false}) {
            extras->useTheme("nightOwl");
            extras->removeTheme("nightOwl");
            QVERIFY(QFile::exists(file));
            if (again)
                extras->useTheme("nightOwl");
            make();
            QCOMPARE(QFile::exists(file), again);
            extras->setLetGoDelay(60000);
            extras->refresh();
        }
        extras->removeTheme("..");
        QVERIFY(QFile::exists(dms("settings.json")));
    }
    void broken_settings_are_left_alone()
    {
        put(dms("settings.json"), "{ broken");
        extras->refresh();
        QSignalSpy failed(extras, &Extras::failed);
        extras->useTheme("nightOwl");
        QCOMPARE(failed.count(), 1);
        QFile f(dms("settings.json"));
        QVERIFY(f.open(QIODevice::ReadOnly));
        QCOMPARE(f.readAll(), QByteArray("{ broken"));
    }
};
QTEST_GUILESS_MAIN(TstExtras)
#include "tst_extras.moc"
