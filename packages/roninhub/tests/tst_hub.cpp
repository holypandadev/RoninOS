#include <unistd.h>
#include <QElapsedTimer>
#include <QDateTime>
#include <QJsonObject>
#include <QJsonDocument>
#include <QTemporaryDir>
#include <QSignalSpy>
#include <QScopeGuard>
#include <QThread>
#include <atomic>
#include <QtTest>
#include <QNetworkInformation>

#include "aptsources.h"

#include "applistmodel.h"
#include "backends.h"
#include "hub.h"
#include "notifier.h"
#include "fakes.h"

static void finish(Job *j, bool ok = true, const QString &msg = {}, const QString &refusal = {})
{
    j->finish(ok, msg, refusal);
    QCoreApplication::processEvents();
    QCoreApplication::processEvents();
}

class TstHub : public QObject
{
    Q_OBJECT
    FakeFlatpak *fp = nullptr;
    FakeDebs *debs = nullptr;
    FakeFiles *files = nullptr;
    Hub *hub = nullptr;

    FakeNotifier *notifier = nullptr;
    FakeCommands *commands = nullptr;
    QTemporaryDir stateDir;
    QString restartFile() const { return stateDir.path() + "/restart"; }
    QString rebootRequired() const { return stateDir.path() + "/reboot-required"; }
    void wireRestart(const QString &bootId = "boot-1")
    {
        notifier = new FakeNotifier;
        commands = new FakeCommands;
        hub->setNotifier(notifier);
        hub->setCommands(commands);
        hub->setRebootRequiredPath(rebootRequired());
        hub->setRestartState(restartFile(), bootId);
    }
    void make(bool emptyCatalogue = false)
    {
        delete hub;
        fp = new FakeFlatpak;
        debs = new FakeDebs;
        hub = new Hub(fp, debs, [emptyCatalogue](Catalog &c) {
            return emptyCatalogue ? c.load({}, {}) : c.load({FIXTURES "/catalog/flatpak"}, {FIXTURES "/catalog/roninos"});
        });
        files = new FakeFiles;
        hub->setFiles(files);
    }
    QVariantMap pkg(const QVariantMap &app, const QString &kind)
    {
        for (const auto &p : app.value("packages").toList())
            if (p.toMap().value("kind") == kind)
                return p.toMap();
        return {};
    }
    // A catalogue large enough for Discover's banner; these change what the next read finds.
    bool catalogOk = true, catalogFlathub = true;
private slots:
    // An app that moved to a newer platform: the add-on it was using comes again in the version it takes now.
    void an_updated_app_gets_its_addons_back()
    {
        auto *own = new FakeFlatpak;   // the Hub's to delete
        FakeFlatpak &flatpak = *own;
        flatpak.installedList = {{"org.example.Game", "app/org.example.Game/x86_64/stable", "flathub", "1"}};
        flatpak.updateList = flatpak.installedList;
        const QString id = "org.freedesktop.Platform.VulkanLayer.MangoHud";
        flatpak.addonList = {{id, "runtime/" + id + "/x86_64/26.08", "flathub", false}};
        Hub hub(own, new FakeDebs, [](Catalog &c) { return c.load({}, {}); });
        hub.load();
        hub.refreshUpdateList();
        const auto update = [&] {
            hub.updateAll();
            while (hub.busy()) {
                flatpak.jobs.last()->finish(true, {});
                QCoreApplication::processEvents();
            }
            QTest::qWait(100);
        };
        update();
        QVERIFY(flatpak.calls.filter("install").isEmpty());   // it wasn't using any
        flatpak.setAppVariable("org.example.Game", "MANGOHUD", "1");
        hub.refreshUpdateList();
        update();
        QTRY_VERIFY(flatpak.calls.contains("install runtime/" + id + "/x86_64/26.08"));
    }

    void init() { make(); }
    void cleanup()
    {
        delete hub;
        hub = nullptr;
    }

    // An app installed or removed elsewhere (apt or flatpak in a terminal, another user) stayed as it
    // was here until RoninHub was opened again (review 23 Dec).
    void apps_changed_outside_show_at_once()
    {
        hub->load();
        QTemporaryDir dir;
        const QString status = dir.filePath("dpkg/status"), changed = dir.filePath("flatpak/.changed");
        QVERIFY(QDir(dir.path()).mkpath("dpkg") && QDir(dir.path()).mkpath("flatpak"));
        const auto save = [](const QString &path) {   // as dpkg and flatpak do: written beside it, then renamed
            QSaveFile f(path);
            return f.open(QIODevice::WriteOnly) && f.write("x") == 1 && f.commit();
        };
        QVERIFY(save(status) && save(changed));
        hub->watchInstalled(dir.path(), {status, changed}, 50);
        QCOMPARE(hub->app("org.blender.Blender").value("installedKind").toString(), QString());

        fp->installedList = {{"org.blender.Blender", hub->catalog().find("org.blender.Blender")->package(AppPackage::Flatpak)->ref, "flathub", "5.1"}};
        QVERIFY(save(changed));
        QTRY_COMPARE(hub->app("org.blender.Blender").value("installedKind").toString(), QStringLiteral("flatpak"));

        // dpkg touches its files all the time: nothing is drawn again when nothing changed
        QSignalSpy again(hub, &Hub::installedChanged);
        QVERIFY(save(status));
        QTest::qWait(400);
        QCOMPARE(again.size(), 0);

        fp->installedList.clear();
        QVERIFY(save(changed));
        QTRY_COMPARE(hub->app("org.blender.Blender").value("installedKind").toString(), QString());
    }

    void flatpak_preselected_when_nothing_installed()
    {
        hub->load();
        QCOMPARE(hub->state(), QStringLiteral("ready"));
        const QVariantMap b = hub->app("org.blender.Blender");
        QCOMPARE(b.value("preferredKind").toString(), QStringLiteral("flatpak"));
        QCOMPARE(b.value("installedKind").toString(), QString());
        QCOMPARE(pkg(b, "flatpak").value("version").toString(), QStringLiteral("5.1"));
        QCOMPARE(pkg(b, "deb").value("label").toString(), QStringLiteral("RoninOS package (.deb)"));
        QCOMPARE(pkg(b, "flatpak").value("label").toString(), QStringLiteral("Flatpak"));
    }
    // What a .deb takes is looked up when its page opens, once, and never for one already in.
    void a_debs_page_says_what_it_takes()
    {
        debs->sizes["blender"] = {264000000, 958000000};
        hub->readDetails("org.blender.Blender");   // opened before the catalogue is in
        hub->load();
        QTRY_COMPARE(pkg(hub->app("org.blender.Blender"), "deb").value("download").toLongLong(), qint64(264000000));
        QCOMPARE(pkg(hub->app("org.blender.Blender"), "deb").value("disk").toLongLong(), qint64(958000000));
        QCOMPARE(pkg(hub->app("org.blender.Blender"), "flatpak").value("download").toLongLong(), qint64(0));
        hub->readDetails("org.kde.krita");
        hub->readDetails("org.blender.Blender");
        QTest::qWait(50);
        QCOMPARE(debs->sizesAsked.loadRelaxed(), 2);   // once each
    }
    void a_deb_that_is_in_isnt_asked_about()
    {
        debs->installedList.insert("blender", "4.3");
        hub->load();
        hub->readDetails("org.blender.Blender");
        QTest::qWait(50);
        QCOMPARE(debs->sizesAsked.loadRelaxed(), 0);
    }
    // A server that doesn't answer holds up nothing else, even where there is one thread for everything.
    void a_silent_maker_doesnt_hold_up_the_rest()
    {
        hub->load();
        QThreadPool *all = QThreadPool::globalInstance();
        const int threads = all->maxThreadCount();
        debs->sizeSlow = true;
        const auto back = qScopeGuard([&] { debs->sizeSlow = false; all->waitForDone(); all->setMaxThreadCount(threads); });
        all->waitForDone();
        all->setMaxThreadCount(1);
        fp->detailsOf["app/org.kde.krita/x86_64/stable"] = {true, 1, {}};
        hub->readDetails("org.blender.Blender");
        QTRY_COMPARE(debs->sizesAsked.loadRelaxed(), 1);
        hub->readDetails("org.kde.krita");
        QTRY_VERIFY_WITH_TIMEOUT(hub->details("org.kde.krita").value("known").toBool(), 2000);
        debs->upgradeList = {{"base-files", "13.8", "13.9", 70000}};
        hub->refreshUpdateList();
        QTRY_COMPARE_WITH_TIMEOUT(hub->updateCount(), 1, 2000);
    }
    void closing_doesnt_wait_for_a_silent_maker()
    {
        hub->load();
        debs->sizeSlow = true;
        hub->readDetails("org.blender.Blender");
        QTRY_COMPARE(debs->sizesAsked.loadRelaxed(), 1);
        QElapsedTimer t;
        t.start();
        delete hub;
        hub = nullptr;
        QVERIFY2(t.elapsed() < 1500, qPrintable(QString::number(t.elapsed())));
    }
    // AnyDesk's starts with the PC (owner, 27 Dec): offered, said, and never what one click installs.
    void a_makers_deb_with_something_to_know_first_isnt_recommended()
    {
        noticedSteam();
        const QVariantMap s = hub->app("com.valvesoftware.Steam");
        QCOMPARE(pkg(s, "deb").value("recommended").toBool(), false);
        QCOMPARE(pkg(s, "flatpak").value("recommended").toBool(), false);
        QCOMPARE(pkg(s, "deb").value("notice").toString(), QStringLiteral("It starts with the PC."));
    }
    void nor_is_it_what_one_click_installs()
    {
        noticedSteam();
        QCOMPARE(hub->app("com.valvesoftware.Steam").value("preferredKind").toString(), QStringLiteral("flatpak"));
    }
private:
    void noticedSteam()
    {
        QTemporaryDir dir;
        QFile f(dir.filePath("v.json"));
        QVERIFY(f.open(QIODevice::WriteOnly));
        f.write(R"({"apps": [{"app": "com.valvesoftware.Steam", "name": "Steam", "vendor": "Valve", "package": "steam-launcher", "url": "u",
                   "suite": "s", "component": "m", "keyring": "k", "notice": "It starts with the PC."}]})");
        f.close();
        qputenv("RONINHUB_VENDOR_APPS", QFile::encodeName(f.fileName()));
        const auto unset = qScopeGuard([] { qunsetenv("RONINHUB_VENDOR_APPS"); });
        delete hub;
        fp = new FakeFlatpak;
        debs = new FakeDebs;
        hub = new Hub(fp, debs, [](Catalog &c) { return c.load({FIXTURES "/catalog/search"}, {}); });
        hub->load();
    }
private slots:
    // Steam: Valve's own .deb is the one RoninHub recommends and installs, and says whose it is.
    void steam_is_valves_own_deb_unless_the_flatpak_is_there()
    {
        qputenv("RONINHUB_VENDOR_APPS", SHIPPED_DATA "/vendor-apps.json");
        const auto unset = qScopeGuard([] { qunsetenv("RONINHUB_VENDOR_APPS"); });
        delete hub;
        fp = new FakeFlatpak;
        debs = new FakeDebs;
        hub = new Hub(fp, debs, [](Catalog &c) { return c.load({FIXTURES "/catalog/search"}, {}); });
        hub->load();
        const QString steam = "com.valvesoftware.Steam";
        QVariantMap s = hub->app(steam);
        QCOMPARE(s.value("preferredKind").toString(), QStringLiteral("deb"));
        QCOMPARE(pkg(s, "deb").value("label").toString(), QStringLiteral("Valve's package (.deb)"));
        QCOMPARE(pkg(s, "deb").value("detail").toString(), QStringLiteral("From Valve, not RoninOS · updates with the system"));
        QCOMPARE(pkg(s, "deb").value("recommended").toBool(), true);
        QCOMPARE(pkg(s, "flatpak").value("recommended").toBool(), false);
        hub->install(steam, "deb");
        QCOMPARE(debs->calls.last(), QStringLiteral("install steam-launcher"));
        debs->installedList.insert("steam-launcher", "1:1.0.0.87");
        finish(debs->jobs.last());
        s = hub->app(steam);
        QCOMPARE(s.value("installedKind").toString(), QStringLiteral("deb"));
        QCOMPARE(pkg(s, "deb").value("version").toString(), QStringLiteral("1:1.0.0.87"));   // Valve's catalogue has none
        QVERIFY(hub->removable(steam, "deb"));
        hub->remove(steam, "deb");
        QCOMPARE(debs->calls.last(), QStringLiteral("remove steam-launcher"));
        debs->installedList.clear();
        finish(debs->jobs.last());
        fp->installedList = {{steam, hub->catalog().find(steam)->package(AppPackage::Flatpak)->ref, "flathub", "1"}};
        hub->load();
        QCOMPARE(hub->app(steam).value("preferredKind").toString(), QStringLiteral("flatpak"));
    }
    // Owner, 23 Dec: what the Flatpak has as add-ons, Steam's .deb has as packages. One click makes one job.
    // What RoninHub brought for a plugin can go with it; what was there before, an app of the menu, an app's
    // add-on, and anything on a PC of two people stay.
    void only_a_plugins_own_programs_can_go()
    {
        qputenv("RONINHUB_EXTRA_PACKAGES", SHIPPED_DATA "/extra-packages.json");
        const auto unset = qScopeGuard([] { qunsetenv("RONINHUB_EXTRA_PACKAGES"); });
        delete hub;
        fp = new FakeFlatpak;
        debs = new FakeDebs;
        hub = new Hub(fp, debs, [](Catalog &c) { return c.load({FIXTURES "/catalog/search"}, {}); });
        hub->load();
        QTemporaryDir dir;
        const auto put = [&dir](const char *name, const QByteArray &text) {
            QFile f(dir.filePath(name));
            QVERIFY(f.open(QIODevice::WriteOnly | QIODevice::Truncate));
            f.write(text);
        };
        const QByteArray one = "root:x:0:0::/root:/bin/bash\nronin:x:1000:1000::/home/ronin:/usr/bin/fish\nold:x:1001:1001::/:/usr/sbin/nologin\n";
        put("passwd", one);
        debs->installedList = {{"jq", "1"}, {"socat", "1"}, {"gamescope", "3"}, {"geary", "46"}};
        debs->addedList = {{"jq", {"jq"}}, {"gamescope", {"gamescope"}}, {"geary", {"geary"}}, {"slurp", {"slurp"}}};
        const auto can = [&] { return hub->removablePrograms(dir.filePath("passwd")); };
        QCOMPARE(can(), QSet<QString>({"jq", "geary"}));   // an app of the menu too; gamescope is an add-on, slurp is gone
        put("passwd", one + "ana:x:1002:1002::/home/ana:/bin/bash\n");
        QVERIFY(can().isEmpty());
        QFile::remove(dir.filePath("passwd"));
        QVERIFY(can().isEmpty());

        // one after the other; one that can't go doesn't stop the next, and no password stops them all
        QStringList gone{"-"};
        const auto remember = [&gone](const QStringList &g) { gone = g; };
        hub->removePrograms({"jq", "slurp", "socat"}, remember);
        debs->jobs.at(0)->finish(true, {});
        QTRY_COMPARE(debs->calls.size(), 2);
        debs->jobs.at(1)->finish(false, "slurp is needed", "WouldRemove");
        QTRY_COMPARE(debs->calls, QStringList({"remove jq", "remove slurp", "remove socat"}));
        debs->jobs.at(2)->finish(true, {});
        QTRY_COMPARE(gone, QStringList({"jq", "socat"}));
        hub->removePrograms({"jq", "socat"}, remember);
        debs->jobs.at(3)->finish(false, "No password", "NotAllowed");
        QTRY_COMPARE(gone, QStringList());
        QCOMPARE(debs->calls.size(), 4);
    }
    void steams_deb_has_its_addons()
    {
        qputenv("RONINHUB_VENDOR_APPS", SHIPPED_DATA "/vendor-apps.json");
        qputenv("RONINHUB_EXTRA_PACKAGES", SHIPPED_DATA "/extra-packages.json");
        const auto unset = qScopeGuard([] { qunsetenv("RONINHUB_VENDOR_APPS"); qunsetenv("RONINHUB_EXTRA_PACKAGES"); });
        delete hub;
        fp = new FakeFlatpak;
        debs = new FakeDebs;
        debs->archList = {"mangohud", "vkbasalt"};
        hub = new Hub(fp, debs, [](Catalog &c) { return c.load({FIXTURES "/catalog/search"}, {}); });
        hub->load();
        const QString steam = "com.valvesoftware.Steam";
        QVERIFY(hub->programAddons(steam).isEmpty());   // not installed
        hub->install(steam, "deb");
        hub->install(steam, "deb");
        QCOMPARE(debs->calls, QStringList("install steam-launcher"));
        debs->installedList.insert("steam-launcher", "1:1.0.0.87");
        finish(debs->jobs.last());
        QCOMPARE(debs->calls.size(), 1);
        const auto addon = [&](const QString &id) {
            for (const QVariant &v : hub->programAddons(steam))
                if (v.toMap().value("id") == id)
                    return v.toMap();
            return QVariantMap();
        };
        QCOMPARE(hub->programAddons(steam).size(), 3);
        QVERIFY(addon("mangohud").value("installed").toBool() && addon("mangohud").value("automatic").toBool());   // RoninOS's
        QVERIFY(!addon("vkbasalt").value("installed").toBool());   // without its 32-bit half
        hub->changeProgramAddon(steam, "gamescope", true);
        hub->changeProgramAddon(steam, "gamescope", true);
        QCOMPARE(debs->calls.count("install gamescope"), 1);
        QVERIFY(!addon("gamescope").value("status").toString().isEmpty());
        debs->archList << "gamescope";
        debs->addedList.insert("gamescope", {"gamescope"});
        finish(debs->jobs.last());
        QCOMPARE(debs->calls.count("install gamescope"), 1);
        QVERIFY(addon("gamescope").value("installed").toBool() && !addon("gamescope").value("automatic").toBool());
        hub->changeProgramAddon(steam, "mangohud", false);
        hub->changeProgramAddon(steam, "cowsay", true);
        QCOMPARE(debs->calls.last(), QStringLiteral("install gamescope"));
        hub->changeProgramAddon(steam, "gamescope", false);
        QCOMPARE(debs->calls.last(), QStringLiteral("remove gamescope"));
        finish(debs->jobs.last());
        // Steam gone: nothing to offer
        debs->installedList.clear();
        hub->load();
        QVERIFY(hub->programAddons(steam).isEmpty());
    }
    // Valve's launcher isn't called like the app in Flathub: Open uses the one the package installed.
    void the_makers_own_deb_opens_its_own_launcher()
    {
        qputenv("RONINHUB_VENDOR_APPS", SHIPPED_DATA "/vendor-apps.json");
        QTemporaryDir data;
        QVERIFY(QDir(data.path()).mkpath("applications") && QDir(data.path()).mkpath("info"));
        const auto write = [&](const QString &file, const QByteArray &text) {
            QFile f(data.filePath(file));
            return f.open(QIODevice::WriteOnly) && f.write(text) == text.size();
        };
        const QByteArray before = qgetenv("XDG_DATA_DIRS");
        QVERIFY(write("applications/steam-test.desktop", "[Desktop Entry]\nType=Application\nName=Steam\nExec=true\n"));
        QVERIFY(write("info/steam-launcher.list", "/usr/share/applications/steam-test.desktop\n"));
        qputenv("RONINHUB_DPKG_INFO", QFile::encodeName(data.filePath("info")));
        qputenv("XDG_DATA_DIRS", QFile::encodeName(data.path()));
        const auto unset = qScopeGuard([&] {
            qunsetenv("RONINHUB_VENDOR_APPS");
            qunsetenv("RONINHUB_DPKG_INFO");
            before.isEmpty() ? qunsetenv("XDG_DATA_DIRS") : qputenv("XDG_DATA_DIRS", before);
        });
        delete hub;
        fp = new FakeFlatpak;
        debs = new FakeDebs;
        debs->installedList.insert("steam-launcher", "1");
        hub = new Hub(fp, debs, [](Catalog &c) { return c.load({FIXTURES "/catalog/search"}, {}); });
        commands = new FakeCommands;
        hub->setCommands(commands);
        hub->load();
        QVERIFY(hub->open("com.valvesoftware.Steam", "deb"));
        QCOMPARE(commands->calls.last(), "gio launch " + data.filePath("applications/steam-test.desktop"));
    }
    void app_page_gets_the_screenshots()
    {
        hub->load();
        const QVariantList shots = hub->app("org.blender.Blender").value("screenshots").toList();
        QCOMPARE(shots.size(), 2);
        QCOMPARE(shots[0].toMap().value("large").toString(), QStringLiteral("https://dl.flathub.org/media/blender/image-1-1248x702.png"));
        QCOMPARE(shots[0].toMap().value("small").toString(), QStringLiteral("https://dl.flathub.org/media/blender/image-1-752x423.png"));
        QCOMPARE(shots[0].toMap().value("caption").toString(), QStringLiteral("Modelling a scene"));
        QVERIFY(hub->app("org.kde.krita").value("screenshots").toList().isEmpty());
    }
    void app_installed_as_deb_preselects_deb()
    {
        debs->installedList.insert("blender", "5.0-1");
        hub->load();
        const QVariantMap b = hub->app("org.blender.Blender");
        QCOMPARE(b.value("preferredKind").toString(), QStringLiteral("deb"));
        QCOMPARE(b.value("installedKind").toString(), QStringLiteral("deb"));
    }
    // Apps go to the disk chosen in Settings; without it, installing stops and says so.
    void a_new_app_goes_to_the_chosen_disk_and_never_quietly_to_another()
    {
        make();
        hub->load();
        fp->target = {"roninhub-games", "My Games", true};
        hub->install("org.kde.krita", "flatpak");
        QCOMPARE(fp->calls.size(), 1);
        QVERIFY2(fp->calls.first().startsWith("install app/org.kde.krita/") && fp->calls.first().endsWith(" on roninhub-games"), qPrintable(fp->calls.first()));
        finish(fp->jobs.last(), false, "stopped");
        fp->calls.clear();
        fp->target.ready = false;
        hub->install("org.kde.krita", "flatpak");
        QTRY_VERIFY(!hub->busy());
        QVERIFY(fp->calls.isEmpty());
        QCOMPARE(hub->message(), QStringLiteral("New apps install on My Games, which isn't connected. Connect it, or choose another disk in Settings."));
    }
    // An app on a disk that isn't connected stays in Library, which says where it is.
    void an_app_on_a_missing_disk_says_which_disk_it_needs()
    {
        make();
        InstalledFlatpak a;
        a.id = "com.discordapp.Discord";
        a.ref = "app/com.discordapp.Discord/x86_64/stable";
        a.disk = "roninhub-games";
        a.diskName = "My Games";
        a.available = false;
        fp->installedList = {a};
        hub->load();
        QCOMPARE(hub->library()->rowCount(), 1);
        QCOMPARE(hub->library()->rows().at(0).summary, QStringLiteral("On My Games, which isn't connected"));
        QVERIFY(!hub->open(a.id, "flatpak"));
        QCOMPARE(hub->message(), QStringLiteral("This app is on My Games, which isn't connected. Connect it to open the app."));
        hub->remove(a.id, "flatpak");
        QVERIFY(fp->calls.isEmpty());
        QCOMPARE(hub->message(), QStringLiteral("This app is on My Games, which isn't connected. Connect it to remove the app."));
        // the disk is back
        fp->installedList[0].available = true;
        hub->disksChanged();
        QVERIFY(hub->library()->rows().at(0).detail.endsWith(" · My Games"));
        hub->remove(a.id, "flatpak");
        QCOMPARE(fp->calls, QStringList{"remove " + a.ref});
    }

    void library_lists_one_row_per_installed_format()
    {
        debs->installedList.insert("blender", "5.0-1");
        fp->installedList << InstalledFlatpak{"org.blender.Blender", "app/org.blender.Blender/x86_64/stable", "flathub", "5.1"};
        hub->load();
        AppListModel *lib = hub->library();
        QCOMPARE(lib->rowCount(), 2);
        QStringList kinds;
        for (int i = 0; i < 2; ++i)
            kinds << lib->data(lib->index(i), AppListModel::KindRole).toString();
        kinds.sort();
        QCOMPARE(kinds, (QStringList{"deb", "flatpak"}));
    }
    void install_uses_the_chosen_format()
    {
        hub->load();
        hub->install("org.blender.Blender", "deb");
        QCOMPARE(debs->calls, QStringList{"install blender"});
        hub->install("org.kde.krita", "flatpak");
        finish(debs->jobs.first());
        QCOMPARE(fp->calls, QStringList{"install app/org.kde.krita/x86_64/stable"});
    }
    void hub_queues_a_second_job()
    {
        hub->load();
        QSignalSpy spy(hub, &Hub::jobChanged);
        hub->install("org.blender.Blender", "flatpak");
        hub->install("org.kde.krita", "flatpak");
        QCOMPARE(fp->calls.size(), 1);
        QCOMPARE(hub->jobStatus("org.kde.krita"), QStringLiteral("waiting"));
        QCOMPARE(hub->jobStatus("org.blender.Blender"), QStringLiteral("running"));
        fp->installedList << InstalledFlatpak{"org.blender.Blender", "app/org.blender.Blender/x86_64/stable", "flathub", "5.1"};
        finish(fp->jobs.first());
        QCOMPARE(fp->calls.size(), 2);
        QCOMPARE(hub->jobStatus("org.blender.Blender"), QString());
        QCOMPARE(hub->jobStatus("org.kde.krita"), QStringLiteral("running"));
        QVERIFY(hub->app("org.blender.Blender").value("installedKind") == QStringLiteral("flatpak"));
    }
    // Audit 2026-12-12: a job that hangs (a stalled download) blocked every later one for good.
    void a_job_that_stops_responding_is_stopped_and_the_queue_goes_on()
    {
        hub->load();
        hub->setStallTimeout(300);
        hub->install("org.blender.Blender", "flatpak");
        hub->install("org.kde.krita", "flatpak");
        bool cancelled = false;
        fp->jobs.first()->setCancelHandler([&cancelled] { cancelled = true; });
        QTest::qWait(200);
        fp->jobs.first()->reportProgress(10, QStringLiteral("Downloading"));  // progress keeps it going
        QTest::qWait(200);
        QCOMPARE(hub->jobStatus("org.kde.krita"), QStringLiteral("waiting"));
        QTRY_COMPARE_WITH_TIMEOUT(hub->jobStatus("org.kde.krita"), QStringLiteral("running"), 3000);
        QVERIFY(cancelled);
        QVERIFY2(hub->message().contains("stopped responding"), qPrintable(hub->message()));
        QCOMPARE(hub->jobStatus("org.blender.Blender"), QString());
        // the stopped job ending late changes nothing
        finish(fp->jobs.first());
        QCOMPARE(hub->jobStatus("org.kde.krita"), QStringLiteral("running"));
        QCOMPARE(fp->calls.size(), 2);
    }
    // Audit 2026-12-13: a system job (apt, run by the helper as root) can't be stopped from here,
    // so RoninHub must not say it stopped it, nor start the next one while apt still runs.
    void a_slow_system_job_that_cannot_be_stopped_is_waited_for()
    {
        hub->load();
        hub->setStallTimeout(300);
        hub->install("org.blender.Blender", "deb");
        hub->install("org.kde.krita", "flatpak");
        QTest::qWait(700);
        QCOMPARE(hub->jobStatus("org.blender.Blender"), QStringLiteral("running"));
        QCOMPARE(hub->jobStatus("org.kde.krita"), QStringLiteral("waiting"));
        QVERIFY2(!hub->message().contains("stopped"), qPrintable(hub->message()));
        finish(debs->jobs.first());
        QCOMPARE(hub->jobStatus("org.blender.Blender"), QString());
        QCOMPARE(hub->jobStatus("org.kde.krita"), QStringLiteral("running"));
        QCOMPARE(fp->calls.size(), 1);
    }
    // Audit 2026-12-13: a system list that could not be read, or a check that failed, read as
    // "Everything is up to date".
    void an_update_list_that_could_not_be_read_is_not_called_up_to_date()
    {
        debs->upgradeList << UpgradeInfo{"base-files", "13.8", "13.9", 70000};
        hub->load();
        hub->checkUpdates();
        finish(debs->jobs.last());  // refresh
        QTRY_COMPARE(hub->updateCount(), 1);
        QCOMPARE(hub->updatesError(), QString());
        debs->upgradeError = QStringLiteral("x");
        hub->checkUpdates();
        finish(debs->jobs.last());
        QTRY_COMPARE(hub->updatesError(), QStringLiteral("Couldn't check RoninOS for updates. Try again later."));
        QCOMPARE(hub->updateCount(), 1);   // what was known stays
        debs->upgradeError.clear();
        hub->checkUpdates();
        finish(debs->jobs.last(), false, QStringLiteral("no network"));
        QTRY_COMPARE(hub->updatesError(), QStringLiteral("Couldn't check for updates. Check your internet connection."));
        hub->checkUpdates();
        finish(debs->jobs.last(), false, kRefreshNoRoom);   // a full disk is not the connection
        QTRY_COMPARE(hub->updatesError(), kRefreshNoRoom);
        hub->checkUpdates();
        finish(debs->jobs.last());
        QTRY_COMPARE(hub->updatesError(), QString());
    }
    void failed_job_reports_plain_message_and_others_continue()
    {
        hub->load();
        hub->install("org.blender.Blender", "flatpak");
        hub->install("org.kde.krita", "flatpak");
        finish(fp->jobs.first(), false, "Couldn't download Blender. Check your internet connection.");
        QCOMPARE(hub->message(), QStringLiteral("Couldn't download Blender. Check your internet connection."));
        QCOMPARE(fp->calls.size(), 2);
    }
    void update_all_updates_flatpaks_then_stages_the_system()
    {
        fp->updateList << InstalledFlatpak{"org.kde.krita", "app/org.kde.krita/x86_64/stable", "flathub", "5.3"};
        debs->upgradeList << UpgradeInfo{"base-files", "13.8", "13.9", 70000} << UpgradeInfo{"linux-image-amd64", "6.17", "6.18", 900000};
        hub->load();
        hub->checkUpdates();
        finish(debs->jobs.last());  // refresh
        QTRY_COMPARE(hub->updateCount(), 3);  // one row per system package + one app
        AppListModel *u = hub->updates();
        hub->updateAll();
        QCOMPARE(fp->calls.last(), QStringLiteral("update app/org.kde.krita/x86_64/stable"));
        finish(fp->jobs.last());
        QCOMPARE(fp->calls.last(), QStringLiteral("update-all"));  // runtimes and the rest, as before
        QVERIFY(!debs->calls.contains("download"));
        finish(fp->jobs.last());
        QCOMPARE(debs->calls.last(), QStringLiteral("download"));  // everything chosen: the whole batch
        QVERIFY(debs->planCalls.isEmpty());
        debs->stagedNames = {"base-files", "linux-image-amd64"};
        finish(debs->jobs.last());
        QTRY_COMPARE(rowsByKey(u).value("system:base-files").status, QStringLiteral("staged"));
        QCOMPARE(rowsByKey(u).value("system:linux-image-amd64").status, QStringLiteral("staged"));
    }
    void start_does_not_wait_for_update_checks()
    {
        fp->updatesDelayMs = 1500;
        fp->updateList << InstalledFlatpak{"org.kde.krita", "app/org.kde.krita/x86_64/stable", "flathub", "5.3"};
        QElapsedTimer t;
        t.start();
        hub->start();
        QVERIFY2(t.elapsed() < 500, qPrintable(QString::number(t.elapsed()) + " ms"));
        QTRY_COMPARE(hub->state(), QStringLiteral("ready"));
        QTRY_COMPARE_WITH_TIMEOUT(hub->updateCount(), 1, 5000);
    }
    // Reading the catalogue takes seconds on a slow PC: the window keeps drawing meanwhile.
    void start_does_not_wait_for_the_catalogue()
    {
        delete hub;
        fp = new FakeFlatpak;
        debs = new FakeDebs;
        hub = new Hub(fp, debs, [](Catalog &c) {
            QThread::msleep(1500);
            return c.load({FIXTURES "/catalog/flatpak"}, {FIXTURES "/catalog/roninos"});
        });
        QElapsedTimer t;
        t.start();
        hub->start();
        QVERIFY2(t.elapsed() < 500, qPrintable(QString::number(t.elapsed()) + " ms"));
        QCOMPARE(hub->state(), QStringLiteral("loading"));
        QTRY_COMPARE_WITH_TIMEOUT(hub->state(), QStringLiteral("ready"), 5000);
        QCOMPARE(hub->discover()->rowCount(), 3);
    }
    // First start (a live USB): the Flathub apps show as soon as Flathub's catalogue is in,
    // without waiting for the system's package lists to refresh too.
    void flathub_apps_show_before_the_system_refresh_ends()
    {
        delete hub;
        std::atomic<bool> haveApps = false;
        fp = new FakeFlatpak;
        debs = new FakeDebs;
        hub = new Hub(fp, debs, [&haveApps](Catalog &c) {
            return haveApps ? c.load({FIXTURES "/catalog/flatpak"}, {}) : c.load({}, {});
        });
        hub->start();
        QTRY_COMPARE(fp->calls.count("refresh"), 1);
        haveApps = true;
        finish(fp->jobs.last());
        QTRY_COMPARE(hub->state(), QStringLiteral("ready"));
        QCOMPARE(debs->calls.count("refresh"), 1);  // still running
        QCOMPARE(hub->discover()->rowCount(), 2);
        finish(debs->jobs.last());
        QTRY_COMPARE(hub->state(), QStringLiteral("ready"));
        delete hub;
        hub = nullptr;
    }
    void library_actions_work_for_apps_missing_from_the_catalogue()
    {
        fp->installedList << InstalledFlatpak{"org.example.Gone", "app/org.example.Gone/x86_64/stable", "flathub", "1.0"};
        hub->load();
        QCOMPARE(hub->library()->rowCount(), 1);
        hub->remove("org.example.Gone", "flatpak");
        QCOMPARE(fp->calls, QStringList{"remove app/org.example.Gone/x86_64/stable"});
        finish(fp->jobs.last());
        QTRY_COMPARE(fp->calls.last(), QStringLiteral("remove-unused"));  // its runtimes, if nothing else uses them
    }
    void an_install_can_be_cancelled()
    {
        wireRestart();
        hub->load();
        hub->setWindowActive(false);
        hub->install("org.blender.Blender", "flatpak");
        hub->install("org.kde.krita", "flatpak");
        QVERIFY(!hub->canCancel("org.blender.Blender"));   // this job can't be stopped
        QVERIFY(hub->canCancel("org.kde.krita"));          // still in the queue
        hub->cancel("org.blender.Blender");
        QCOMPARE(hub->jobStatus("org.blender.Blender"), QStringLiteral("running"));
        hub->cancel("org.kde.krita");
        QCOMPARE(hub->jobStatus("org.kde.krita"), QString());
        finish(fp->jobs.last());
        QCOMPARE(fp->calls, QStringList{"install app/org.blender.Blender/x86_64/stable"});   // the other one never started

        const int said = notifier->titles.size();
        hub->install("org.kde.krita", "flatpak");
        Job *job = fp->jobs.last();
        bool stopped = false;
        job->setCancelHandler([&] { stopped = true; });
        QVERIFY(hub->app("org.kde.krita").value("cancellable").toBool());
        hub->cancel("org.kde.krita");
        QVERIFY(stopped);
        QVERIFY(hub->app("org.kde.krita").value("cancelling").toBool());
        QVERIFY(!hub->canCancel("org.kde.krita"));   // once
        finish(job, false, "Couldn't install Krita. Try again later.");
        QCOMPARE(hub->message(), QString());   // stopped by the person: no failure
        QCOMPARE(notifier->titles.size(), said);
        QVERIFY(!hub->busy());
        // the next one that fails does say so
        hub->install("org.kde.krita", "flatpak");
        finish(fp->jobs.last(), false, "Couldn't install Krita. Try again later.");
        QCOMPARE(hub->message(), QStringLiteral("Couldn't install Krita. Try again later."));
        QVERIFY(fp->calls.last().startsWith("install "));   // a failed one keeps what it brought, for the next try
    }
    // A cancelled install leaves runtimes behind, and Flatpak's service may still be putting one in: they are cleared
    // with nothing else going, again later, and after RoninHub was closed.
    void what_a_cancelled_install_left_is_cleared_with_nothing_else_going()
    {
        const QString file = stateDir.path() + "/sweep";
        const auto forget = qScopeGuard([&] { QFile::remove(file); });
        const auto sweeps = [this] { return fp->calls.count("remove-unused"); };
        const auto cancelKrita = [this] {
            hub->install("org.kde.krita", "flatpak");
            fp->jobs.last()->setCancelHandler([] {});
            hub->cancel("org.kde.krita");
        };
        hub->setSweepDelays(100, 1500);
        hub->setSweepFile(file);
        hub->load();
        cancelKrita();
        QVERIFY(QFileInfo::exists(file));   // written before the job ends: RoninHub may be closed now
        finish(fp->jobs.last(), false);
        // the same app and another one, at once: nothing is cleared under them
        hub->install("org.kde.krita", "flatpak");
        hub->install("org.blender.Blender", "flatpak");
        QTest::qWait(300);
        QCOMPARE(sweeps(), 0);
        finish(fp->jobs.last());
        QTest::qWait(50);
        QCOMPARE(fp->calls.last(), QStringLiteral("install app/org.blender.Blender/x86_64/stable"));
        QCOMPARE(sweeps(), 0);
        finish(fp->jobs.last());
        QCOMPARE(sweeps(), 1);
        // one asked for while it clears waits for its turn
        hub->install("org.kde.krita", "flatpak");
        QCOMPARE(fp->calls.last(), QStringLiteral("remove-unused"));
        finish(fp->jobs.last(), false, "Couldn't free the space");
        QCOMPARE(hub->message(), QString());   // nobody asked for it
        QCOMPARE(fp->calls.last(), QStringLiteral("install app/org.kde.krita/x86_64/stable"));
        finish(fp->jobs.last());
        QVERIFY(QFileInfo::exists(file));   // the piece may have come in after that
        // and once more, long after: that one is the last
        QTRY_COMPARE_WITH_TIMEOUT(sweeps(), 2, 4000);
        finish(fp->jobs.last());
        QVERIFY(!QFileInfo::exists(file));
        QTest::qWait(1700);
        QCOMPARE(sweeps(), 2);

        // closed before any: the next start clears it
        cancelKrita();
        make();
        QVERIFY(QFileInfo::exists(file));
        hub->setSweepDelays(50, 300);
        hub->setSweepFile(file);
        hub->load();
        QCOMPARE(sweeps(), 0);
        QTest::qWait(400);
        QCOMPARE(sweeps(), 1);
        finish(fp->jobs.last());
        QTRY_VERIFY(sweeps() == 2 || !QFileInfo::exists(file));
        // nothing was cancelled: nothing is cleared
        QFile::remove(file);
        make();
        hub->setSweepDelays(20, 40);
        hub->setSweepFile(file);
        hub->load();
        QTest::qWait(150);
        QCOMPARE(sweeps(), 0);
    }
    // A .deb: the helper says while it can be stopped, and may answer that it no longer can (review 25 Dec).
    void a_deb_is_cancelled_while_the_helper_says_so()
    {
        hub->load();
        const auto can = [this] { return hub->app("org.blender.Blender").value("cancellable").toBool(); };
        hub->install("org.blender.Blender", "deb");
        QVERIFY(!can());
        QSignalSpy shown(hub, &Hub::revisionChanged);
        int asked = 0;
        debs->jobs.last()->setCancelHandler([&] { ++asked; }, true);
        QVERIFY(can());
        QVERIFY(!shown.isEmpty());   // the page hears of it
        hub->cancel("org.blender.Blender");
        QCOMPARE(asked, 1);
        QVERIFY(hub->app("org.blender.Blender").value("cancelling").toBool());
        finish(debs->jobs.last(), false);
        QCOMPARE(hub->message(), QString());
        QVERIFY(!hub->busy());
        // too late: it goes on, and if it fails it says so
        hub->install("org.blender.Blender", "deb");
        debs->jobs.last()->setCancelHandler([&] { ++asked; }, true);
        hub->cancel("org.blender.Blender");
        debs->jobs.last()->setCancelHandler({});
        debs->jobs.last()->refuseCancel();
        QVERIFY(!hub->app("org.blender.Blender").value("cancelling").toBool());
        QVERIFY(!can());
        QVERIFY(hub->busy());
        finish(debs->jobs.last(), false, "Couldn't install Blender. Try again later.");
        QCOMPARE(hub->message(), QStringLiteral("Couldn't install Blender. Try again later."));
        // nothing new for a while: only a person stops it, and the next one waits for it
        hub->setStallTimeout(200);
        hub->install("org.blender.Blender", "deb");
        debs->jobs.last()->setCancelHandler([&] { ++asked; }, true);
        hub->install("org.kde.krita", "flatpak");
        QTest::qWait(500);
        QCOMPARE(asked, 2);
        QCOMPARE(hub->jobStatus("org.kde.krita"), QStringLiteral("waiting"));
        finish(debs->jobs.last());
        QCOMPARE(hub->jobStatus("org.kde.krita"), QStringLiteral("running"));
    }
    void an_install_the_helper_has_no_time_for_yet_is_shown_as_waiting()
    {
        hub->load();
        hub->setStallTimeout(200);
        hub->install("org.blender.Blender", "deb");
        debs->jobs.last()->reportProgress(0, "Waiting for another task to finish");
        QTRY_COMPARE(hub->jobStatus("org.blender.Blender"), QStringLiteral("waiting"));
        QTest::qWait(500);   // it hasn't begun, so it isn't slow either
        QCOMPARE(hub->jobStatus("org.blender.Blender"), QStringLiteral("waiting"));
        hub->install("org.kde.krita", "flatpak");   // a second click, on another app: after the first
        QCOMPARE(hub->jobStatus("org.kde.krita"), QStringLiteral("waiting"));
        debs->jobs.last()->reportProgress(0, {});
        QTRY_COMPARE(hub->jobStatus("org.blender.Blender"), QStringLiteral("running"));
        QCOMPARE(hub->jobStatus("org.kde.krita"), QStringLiteral("waiting"));
        finish(debs->jobs.last());
        QCOMPARE(hub->jobStatus("org.kde.krita"), QStringLiteral("running"));
        finish(fp->jobs.last());
        QVERIFY(!hub->busy());
    }
    // as HelperClient leaves a job while the helper is busy
    static void makeWait(Job *job)
    {
        job->reportProgress(0, Job::waitingPhase());
        job->setCancelHandler([job] { job->finish(false); }, true);
    }
    // review of 392115d: only an install could be taken back; the rest held the queue for up to ten minutes
    void whatever_waits_for_the_helper_can_be_taken_back()
    {
        machine(rtx3080("nouveau"));
        debs->installedList.insert("blender", "4.3");
        debs->upgradeList = {{"base-files", "13.8", "13.9", 70000}};
        hub->load();
        hub->refreshUpdateList();
        QTRY_COMPARE(hub->updateCount(), 1);
        const QList<std::pair<QString, std::function<void()>>> all{
            {"org.blender.Blender", [this] { hub->remove("org.blender.Blender", "deb"); }},
            {"driver:0", [this] { hub->installDriver(0); }},
            {"system", [this] { hub->updateAll(); finish(fp->jobs.last()); }},   // the runtimes go first
            {"source:/etc/apt/sources.list.d/a.list", [this] { hub->removeSource("/etc/apt/sources.list.d/a.list"); }}};
        for (const auto &[key, start] : all) {
            const auto before = debs->calls.size();
            start();
            QTRY_COMPARE(debs->calls.size(), before + 1);
            QVERIFY2(!hub->canCancel(key), qPrintable(key));   // under way: as before
            QCOMPARE(hub->waitingJob(), QString());
            makeWait(debs->jobs.last());
            QTRY_COMPARE(hub->waitingJob(), key);
            hub->install("org.kde.krita", "flatpak");   // behind it
            QCOMPARE(hub->jobStatus("org.kde.krita"), QStringLiteral("waiting"));
            hub->cancel(key);
            QTRY_COMPARE(hub->jobStatus("org.kde.krita"), QStringLiteral("running"));   // the queue goes on
            QCOMPARE(hub->jobStatus(key), QString());
            QCOMPARE(hub->waitingJob(), QString());
            QCOMPARE(hub->message(), QString());   // no failure to tell of
            QVERIFY(hub->lastWasCancelled());
            QCOMPARE(debs->calls.size(), before + 1);
            finish(fp->jobs.last());
            QTRY_VERIFY(!hub->busy());
        }
        // nothing was tried
        QCOMPARE(driverRow().value("failed").toBool(), false);
        QCOMPARE(driverRow().value("state").toString(), QStringLiteral("install"));
        QCOMPARE(hub->property("updatesState").toString(), QStringLiteral("done"));
        QVERIFY(!hub->systemStaged());
        // of several programs, the rest are not asked for either
        QStringList gone{"-"};
        hub->removePrograms({"jq", "socat"}, [&gone](const QStringList &g) { gone = g; });
        makeWait(debs->jobs.last());
        QTRY_COMPARE(hub->waitingProgram(), QStringLiteral("jq"));
        hub->cancel("jq");
        QTRY_COMPARE(gone, QStringList());
        QVERIFY(!debs->calls.contains("remove socat"));
    }
    // seen in the VM, 25 Dec: the page said "Updating..." until the helper was free and the list read again
    void a_cancelled_update_shows_at_once()
    {
        debs->upgradeList = {{"base-files", "13.8", "13.9", 70000}};
        hub->load();
        hub->refreshUpdateList();
        QTRY_COMPARE(hub->updateCount(), 1);
        hub->updateAll();
        finish(fp->jobs.last());   // the runtimes go first
        QTRY_COMPARE(debs->calls, QStringList{"download"});
        makeWait(debs->jobs.last());
        QTRY_VERIFY(hub->canCancel("system"));
        QCOMPARE(hub->selectedUpdateCount(), 0);
        QSignalSpy changed(hub, &Hub::updatesChanged);
        int told = -1, selected = -1;
        QString state;
        connect(hub, &Hub::jobFinished, this, [&](const QString &key) {   // before any list comes back
            if (key != QLatin1String("system"))
                return;
            told = int(changed.size());
            selected = hub->selectedUpdateCount();
            state = hub->property("updatesState").toString();
        });
        hub->cancel("system");
        QTRY_VERIFY(told >= 0);
        disconnect(hub, &Hub::jobFinished, this, nullptr);
        QVERIFY(told > 0);
        QCOMPARE(selected, 1);   // to be chosen again
        QCOMPARE(state, QStringLiteral("done"));
    }
    // what was updated before the wait was cancelled is not to be updated again
    void a_cancelled_update_keeps_what_was_already_updated()
    {
        debs->upgradeList = {{"base-files", "13.8", "13.9", 70000}};
        fp->updateList = {{"org.kde.krita", "app/org.kde.krita/x86_64/stable", "flathub", "5.3"},
                          {"org.blender.Blender", "app/org.blender.Blender/x86_64/stable", "flathub", "5.0"}};
        hub->load();
        hub->refreshUpdateList();
        QTRY_COMPARE(hub->updateCount(), 3);
        hub->updateAll();
        // krita goes in, Blender doesn't, and the runtimes after them
        for (int i = 0; i < 3; ++i) {
            QTRY_COMPARE(fp->jobs.size(), i + 1);
            finish(fp->jobs.last(), !fp->calls.last().contains("Blender"));
        }
        QTRY_COMPARE(debs->calls, QStringList{"download"});
        makeWait(debs->jobs.last());
        QTRY_VERIFY(hub->canCancel("system"));
        const auto row = [this](const QString &id) {
            for (const auto &r : hub->updates()->rows())
                if (r.appId == id)
                    return QString(r.status + (r.selected ? "+" : "-"));
            return QStringLiteral("gone");
        };
        QStringList seen;
        connect(hub, &Hub::jobFinished, this, [&](const QString &key) {   // before any list comes back
            if (key == QLatin1String("system"))
                seen = {row("org.kde.krita"), row("org.blender.Blender"), row("base-files")};
        });
        fp->updateList.removeFirst();
        hub->cancel("system");
        QTRY_VERIFY(!seen.isEmpty());
        disconnect(hub, &Hub::jobFinished, this, nullptr);
        QCOMPARE(seen, QStringList({"updated-", "+", "+"}));
        // and the next list has only what is left
        QTRY_COMPARE(hub->updateCount(), 2);
        QCOMPARE(row("org.kde.krita"), QStringLiteral("gone"));
        QCOMPARE(row("org.blender.Blender"), QStringLiteral("+"));
    }
    // Update pressed while the list is still being read: that list, from before, came in with the run half done and
    // took "Updated" off what had just gone in.
    void a_list_read_during_an_update_keeps_what_it_already_updated()
    {
        fp->updateList = {{"org.kde.krita", "app/org.kde.krita/x86_64/stable", "flathub", "5.3"},
                          {"org.blender.Blender", "app/org.blender.Blender/x86_64/stable", "flathub", "5.0"}};
        hub->load();
        refreshUpdates();
        const auto status = [this](const QString &id) {
            for (const auto &r : hub->updates()->rows())
                if (r.appId == id)
                    return r.status;
            return QStringLiteral("gone");
        };
        fp->updatesDelayMs = 300;   // a slow network
        QSignalSpy read(hub, &Hub::updatesRefreshed);
        hub->refreshUpdateList();
        hub->updateAll();
        QTRY_COMPARE(fp->jobs.size(), 1);
        const QString first = fp->calls.last().contains("krita") ? "org.kde.krita" : "org.blender.Blender";
        finish(fp->jobs.last());
        QTRY_COMPARE(status(first), QStringLiteral("updated"));
        QVERIFY(read.isEmpty());
        QTRY_COMPARE(read.size(), 1);
        QCOMPARE(hub->updatesState(), QStringLiteral("updating"));   // the other one is still going in
        QCOMPARE(status(first), QStringLiteral("updated"));
        // done, the next list has only what is left
        fp->updateList.removeIf([&](const InstalledFlatpak &f) { return f.id == first; });
        QTRY_COMPARE(fp->jobs.size(), 2);
        finish(fp->jobs.last(), false);
        QTRY_COMPARE(fp->jobs.size(), 3);
        finish(fp->jobs.last());
        QTRY_COMPARE(status(first), QStringLiteral("gone"));
    }
    void an_update_is_not_cancelled_from_the_apps_page()
    {
        fp->updateList << InstalledFlatpak{"org.kde.krita", "app/org.kde.krita/x86_64/stable", "flathub", "5.3"};
        hub->load();
        hub->refreshUpdateList();
        QTRY_COMPARE(hub->updateCount(), 1);
        hub->updateAll();
        fp->jobs.last()->setCancelHandler([] {});
        QVERIFY(!hub->canCancel("org.kde.krita"));
        QVERIFY(!hub->canCancel("system"));
    }
    void an_apps_data_goes_to_the_trash_only_when_asked()
    {
        QTemporaryDir home;
        const QByteArray before = qgetenv("HOME"), dataBefore = qgetenv("XDG_DATA_HOME");
        const auto back = qScopeGuard([&] { qputenv("HOME", before); dataBefore.isNull() ? qunsetenv("XDG_DATA_HOME") : qputenv("XDG_DATA_HOME", dataBefore); });
        qputenv("HOME", home.path().toUtf8());
        qputenv("XDG_DATA_HOME", (home.path() + "/.local/share").toUtf8());
        const QString id = "org.example.Gone", data = home.path() + "/.var/app/" + id;
        QVERIFY(!hub->removeInfo(id, "flatpak").value("data").toBool());
        QVERIFY(QDir().mkpath(data + "/config"));
        QVERIFY(QDir().mkpath(home.path() + "/.var/app/org.example.Other"));
        const InstalledFlatpak app{id, "app/org.example.Gone/x86_64/stable", "flathub", "1.0"};
        const auto removeIt = [&](bool deleteData, bool ok, bool gone) {
            fp->installedList = {app};
            hub->load();
            QVERIFY(hub->removeInfo(id, "flatpak").value("data").toBool());
            hub->remove(id, "flatpak", deleteData);
            if (gone)
                fp->installedList.clear();
            finish(fp->jobs.last(), ok);
            if (ok)
                finish(fp->jobs.last());   // the sweep
        };
        removeIt(false, true, true);
        QVERIFY(QFileInfo::exists(data));    // not asked
        removeIt(true, false, false);
        QVERIFY(QFileInfo::exists(data));    // the app is still there
        removeIt(true, true, false);
        QVERIFY(QFileInfo::exists(data));    // another copy of it uses the folder
        removeIt(true, true, true);
        QVERIFY(!QFileInfo::exists(data));
        QVERIFY(QFileInfo::exists(home.path() + "/.local/share/Trash/files/" + id + "/config"));
        QVERIFY(QFileInfo::exists(home.path() + "/.var/app/org.example.Other"));
        // no name reaches outside the apps' folder
        QVERIFY(!hub->removeInfo("..", "flatpak").value("data").toBool());
        QVERIFY(!hub->removeInfo("", "flatpak").value("data").toBool());
    }
    void an_apps_page_says_what_it_takes_and_what_it_can_do()
    {
        fp->detailsOf["app/org.kde.krita/x86_64/stable"] = {true, 300000000, {"Use the internet"}};
        hub->readDetails("org.kde.krita");   // opened before the catalogue is in
        hub->load();
        QTRY_VERIFY(hub->details("org.kde.krita").value("known").toBool());
        QCOMPARE(hub->details("org.kde.krita").value("download").toLongLong(), qint64(300000000));
        QCOMPARE(hub->details("org.kde.krita").value("permissions").toStringList(), QStringList{"Use the internet"});
        QVERIFY(hub->details("org.blender.Blender").isEmpty());
        hub->readDetails("org.blender.Blender");
        hub->readDetails("org.kde.krita");   // quickly from one to another: the last one stays
        QTRY_VERIFY(hub->details("org.kde.krita").value("known").toBool());
        // no internet: said, and asked again when the page opens again
        hub->readDetails("org.blender.Blender");
        QTRY_VERIFY(!hub->details("org.blender.Blender").isEmpty());
        QVERIFY(!hub->details("org.blender.Blender").value("known").toBool());
        fp->detailsOf["app/org.blender.Blender/x86_64/stable"] = {true, 1, {}};
        hub->readDetails("org.blender.Blender");
        QTRY_VERIFY(hub->details("org.blender.Blender").value("known").toBool());
        // once something came in or went, there is more or less to download; with the connection gone, what was read stays
        fp->detailsOf["app/org.blender.Blender/x86_64/stable"].download = 2;
        hub->install("org.kde.krita", "flatpak");
        finish(fp->jobs.last());
        QTRY_COMPARE(hub->details("org.blender.Blender").value("download").toLongLong(), qint64(2));
        fp->detailsOf.clear();
        hub->install("org.kde.krita", "flatpak");
        finish(fp->jobs.last());
        QTest::qWait(100);
        QVERIFY(hub->details("org.blender.Blender").value("known").toBool());
    }
    void an_app_says_who_publishes_it()
    {
        hub->load();
        const QVariantMap blender = hub->app("org.blender.Blender"), krita = hub->app("org.kde.krita");
        QVERIFY(pkg(blender, "flatpak").value("verified").toBool());
        QCOMPARE(pkg(blender, "flatpak").value("publisher").toString(), QStringLiteral("Published by its maker, blender.org"));
        QCOMPARE(pkg(blender, "deb").value("publisher").toString(), QStringLiteral("Packaged for RoninOS"));
        QVERIFY(!pkg(krita, "flatpak").value("verified").toBool());
        QVERIFY(pkg(krita, "flatpak").value("publisher").toString().contains("hasn't confirmed"));
        QCOMPARE(blender.value("license").toString(), QStringLiteral("GPL 3.0 or later"));
        QCOMPARE(blender.value("newsDate").toString(), QLocale(QLocale::English).toString(QDateTime::fromSecsSinceEpoch(1764000000).date(), "d MMMM yyyy"));
    }
    void an_abandoned_app_says_what_it_continues_as()
    {
        fp->installedList = {{"org.example.Gone", "app/org.example.Gone/x86_64/stable", "flathub", "1.0"},
                             {"org.example.Dead", "app/org.example.Dead/x86_64/stable", "flathub", "1.0"},
                             {"org.kde.krita", "app/org.kde.krita/x86_64/stable", "flathub", "5.3"}};
        fp->endOfLifeList = {{"org.example.Gone", "This app was renamed to org.blender.Blender", "org.blender.Blender"},
                             {"org.example.Dead", "The project is archived", ""}, {"org.example.NotHere", "x", ""}};
        hub->load();
        QVERIFY(hub->abandoned().isEmpty());
        hub->refreshUpdateList();
        QTRY_COMPARE(hub->abandoned().size(), 2);
        const QVariantMap gone = hub->abandoned().at(0).toMap(), dead = hub->abandoned().at(1).toMap();
        QCOMPARE(gone.value("replacement").toString(), QStringLiteral("org.blender.Blender"));
        QCOMPARE(gone.value("text").toString(), QStringLiteral("It continues as Blender. Install that one to keep getting updates."));
        QVERIFY(dead.value("replacement").toString().isEmpty());
        QVERIFY(dead.value("text").toString().contains("The project is archived"));
        QVERIFY(hub->app("org.kde.krita").value("abandoned").toMap().isEmpty());
        fp->installedList.removeFirst();
        hub->load();
        QCOMPARE(hub->abandoned().size(), 1);   // removed: said no more
    }
    // The store takes an abandoned app out of its catalogue: its name and icon are the ones it brought.
    void an_app_the_store_has_no_more_keeps_its_name()
    {
        InstalledFlatpak gone{"org.example.Gone", "app/org.example.Gone/x86_64/stable", "flathub", "1.0"};
        gone.name = "Blender";
        gone.icon = "/x/gone.png";
        fp->installedList = {gone};
        fp->updateList = {gone};
        fp->endOfLifeList = {{"org.example.Gone", "Renamed", "org.blender.Blender"}};
        hub->load();
        hub->refreshUpdateList();
        QTRY_COMPARE(hub->updateCount(), 1);
        QCOMPARE(hub->updates()->rows().first().name, QStringLiteral("Blender"));
        QCOMPARE(hub->updates()->rows().first().icon, QStringLiteral("/x/gone.png"));
        QCOMPARE(hub->library()->rows().first().name, QStringLiteral("Blender"));
        QCOMPARE(hub->library()->rows().first().icon, QStringLiteral("/x/gone.png"));
        const QVariantMap said = hub->abandoned().first().toMap();
        QCOMPARE(said.value("name").toString(), QStringLiteral("Blender"));
        QCOMPARE(said.value("text").toString(), QStringLiteral("A new Blender takes its place. Install it to keep getting updates."));
    }
    void an_update_says_what_it_can_do_now_and_what_is_new()
    {
        InstalledFlatpak u = blenderUpdate();
        u.asks = {"Use the internet"};
        fp->updateList = {u};
        hub->load();
        hub->refreshUpdateList();
        QTRY_COMPARE(hub->updateCount(), 1);
        QCOMPARE(hub->updates()->rows().first().asks, QStringList{"Use the internet"});
        QCOMPARE(hub->updates()->rows().first().news, QStringLiteral("<p>Faster sculpting.</p>"));
    }
    void firmware_never_goes_with_the_other_updates()
    {
        const auto forget = qScopeGuard([this] { QFile::remove(restartFile()); });   // the other tests start with no restart waiting
        wireRestart();
        auto *fw = new FakeFirmware;
        hub->setFirmware(fw);
        FirmwareUpdate bios;
        bios.device = "bios";
        bios.name = "System Firmware";
        bios.from = "1.0";
        bios.to = "1.1";
        fw->list = {bios};
        fp->updateList = {blenderUpdate()};
        hub->load();
        hub->checkUpdates();
        finish(debs->jobs.last());
        QTRY_COMPARE(hub->updateCount(), 2);
        QCOMPARE(fw->refreshes.load(), 1);
        QCOMPARE(hub->updateRowsIn("firmware"), 1);
        QCOMPARE(hub->selectedUpdateCount(), 1);
        hub->selectAllUpdates();
        hub->setUpdateSelected("firmware:bios", true);
        QCOMPARE(hub->selectedUpdateCount(), 1);
        hub->updateAll();
        finish(fp->jobs.last());
        finish(fp->jobs.last());
        QVERIFY(fw->calls.isEmpty());
        QTRY_COMPARE(hub->updatesState(), QStringLiteral("done"));
        QVERIFY(QTest::qWaitFor([&] { return hub->updateRowsIn("firmware") == 1; }));
        QCOMPARE(fw->reads.load(), 1);   // the hardware isn't read again after every install

        hub->installFirmware("bios");
        hub->installFirmware("bios");   // a second click
        hub->installFirmware("other");
        QCOMPARE(fw->calls, QStringList{"install bios"});
        QVERIFY(!hub->canCancel("bios"));
        finish(fw->jobs.last(), false, "Connect your PC to power to update System Firmware.");
        QCOMPARE(hub->updateRowsIn("firmware"), 1);   // still to do
        QVERIFY(hub->restartReason().isEmpty());
        fw->restart = true;
        hub->installFirmware("bios");
        finish(fw->jobs.last());
        QCOMPARE(hub->updateRowsIn("firmware"), 0);
        QCOMPARE(hub->restartReason(), QStringLiteral("Restart your PC to finish updating System Firmware"));
    }
    // Reading the firmware takes up to 40 seconds: the rest doesn't wait for it (review 25 Dec).
    void the_updates_are_listed_while_the_firmware_is_still_being_read()
    {
        auto *fw = new FakeFirmware;
        const auto go = qScopeGuard([fw] { fw->slow = false; });
        hub->setFirmware(fw);
        const QString status = stateDir.path() + "/state-firmware/updates.json";
        hub->setStatusFile(status);
        FirmwareUpdate dock;
        dock.device = "dock";
        dock.name = "Dock";
        dock.to = "2";
        fw->list = {dock};
        fw->slow = true;
        fp->updateList = {blenderUpdate()};
        hub->load();
        QSignalSpy both(hub, &Hub::updatesRefreshed);
        hub->checkUpdates();
        finish(debs->jobs.last());
        QTRY_COMPARE(hub->updateRowsIn("apps"), 1);
        QCOMPARE(hub->updatesState(), QString());
        QCOMPARE(hub->updateRowsIn("firmware"), 0);
        QCOMPARE(both.size(), 0);
        QVERIFY(!QFileInfo::exists(status));   // the bar doesn't lose the firmware for a moment
        // nor does an install that ends meanwhile
        fp->updateList.clear();
        hub->refreshUpdateList();
        QTRY_COMPARE(hub->updateRowsIn("apps"), 0);
        fw->slow = false;
        QTRY_COMPARE(hub->updateRowsIn("firmware"), 1);
        QTRY_COMPARE(both.size(), 1);
        QCOMPARE(fw->reads.load(), 1);
        QCOMPARE(readStatus(status).value("count").toInt(), 1);
        // one that went in while it was being read again isn't offered once more
        fw->slow = true;
        hub->checkUpdates();
        finish(debs->jobs.last());
        QTRY_COMPARE(fw->reads.load(), 2);
        hub->installFirmware("dock");
        finish(fw->jobs.last());
        QCOMPARE(hub->updateRowsIn("firmware"), 0);
        QSignalSpy rows(hub, &Hub::updatesChanged);
        fw->list.clear();
        fw->slow = false;
        QTRY_COMPARE(fw->reads.load(), 3);
        QTRY_COMPARE(both.size(), 2);
        QCOMPARE(hub->updateRowsIn("firmware"), 0);
    }
    void firmware_that_cannot_be_read_keeps_what_was_known()
    {
        auto *fw = new FakeFirmware;
        hub->setFirmware(fw);
        FirmwareUpdate dock;
        dock.device = "dock";
        dock.name = "Dock";
        dock.to = "2";
        fw->list = {dock};
        hub->load();
        refreshUpdates();
        QCOMPARE(hub->updateCount(), 1);
        QCOMPARE(fw->refreshes.load(), 0);
        fw->readable = false;
        checkNow();
        QCOMPARE(fw->reads.load(), 2);
        QCOMPARE(hub->updateCount(), 1);
    }
    // Before removing: what stays, and whether the app is open (RoninHub closes it first).
    void removing_an_open_flatpak_says_so_and_closes_it_first()
    {
        auto *commands = new FakeCommands;
        commands->outputs.insert("flatpak ps --columns=application", "org.example.Gone\n");
        hub->setCommands(commands);
        fp->installedList << InstalledFlatpak{"org.example.Gone", "app/org.example.Gone/x86_64/stable", "flathub", "1.0"};
        hub->load();
        const QVariantMap info = hub->removeInfo("org.example.Gone", "flatpak");
        QVERIFY(info.value("open").toBool());
        QCOMPARE(info.value("keeps").toString(),
                 QStringLiteral("Its settings and files stay in your home folder, so they come back if you install it again."));
        hub->remove("org.example.Gone", "flatpak");
        QCOMPARE(commands->calls.last(), QStringLiteral("flatpak kill org.example.Gone"));
        QCOMPARE(fp->calls, QStringList{"remove app/org.example.Gone/x86_64/stable"});
    }
    void removing_a_closed_app_closes_nothing()
    {
        auto *commands = new FakeCommands;
        hub->setCommands(commands);
        fp->installedList << InstalledFlatpak{"org.example.Gone", "app/org.example.Gone/x86_64/stable", "flathub", "1.0"};
        hub->load();
        QVERIFY(!hub->removeInfo("org.example.Gone", "flatpak").value("open").toBool());
        hub->remove("org.example.Gone", "flatpak");
        QVERIFY(!commands->calls.join('\n').contains("kill"));
        QCOMPARE(hub->removeInfo("thirdparty-app", "deb").value("keeps").toString(), QStringLiteral("Its settings in your home folder stay."));
        QCOMPARE(hub->removeInfo("Cool-App", "appimage").value("keeps").toString(),
                 QStringLiteral("The AppImage file in your Applications folder is deleted. Its settings in your home folder stay."));
    }
    // A fresh install has RoninOS's own apps but no Flathub catalogue yet: the start fetches it,
    // keeping RoninOS's apps on screen meanwhile, and Flathub's apps appear when it is in.
    void a_start_without_flathubs_catalogue_fetches_it()
    {
        delete hub;
        bool haveFlathub = false;
        fp = new FakeFlatpak;
        debs = new FakeDebs;
        hub = new Hub(fp, debs, [&haveFlathub](Catalog &c) {
            return c.load(haveFlathub ? QStringList{FIXTURES "/catalog/flatpak"} : QStringList{}, {FIXTURES "/catalog/roninos"});
        });
        hub->start();
        QTRY_COMPARE(hub->state(), QStringLiteral("ready"));
        QTRY_COMPARE(fp->calls.count("refresh"), 1);
        QCOMPARE(hub->state(), QStringLiteral("ready"));
        haveFlathub = true;
        QVERIFY(pkg(hub->app("org.kde.krita"), "flatpak").isEmpty());
        finish(fp->jobs.last());
        QTRY_VERIFY(!pkg(hub->app("org.kde.krita"), "flatpak").isEmpty());
        delete hub;
        hub = nullptr;
    }
    // With Flathub's catalogue already there, a start fetches nothing.
    void a_start_with_flathubs_catalogue_fetches_nothing()
    {
        make();
        hub->start();
        QTRY_COMPARE(hub->state(), QStringLiteral("ready"));
        QTest::qWait(200);
        QCOMPARE(fp->calls.count("refresh"), 0);
    }
    void empty_catalogue_sets_state_empty()
    {
        make(true);
        hub->load();
        QCOMPARE(hub->state(), QStringLiteral("empty"));
    }
    // A catalogue refresh that never ends (a helper waiting on polkit, a bus that is gone) must not
    // leave Discover on "Loading apps..." for good.
    void discover_settles_when_the_catalogue_refresh_never_ends()
    {
        delete hub;
        bool haveApps = false;
        fp = new FakeFlatpak;
        debs = new FakeDebs;
        hub = new Hub(fp, debs, [&haveApps](Catalog &c) {
            return haveApps ? c.load({FIXTURES "/catalog/flatpak"}, {FIXTURES "/catalog/roninos"}) : c.load({}, {});
        });
        hub->setCatalogTimeout(300);
        hub->start();
        QCOMPARE(hub->state(), QStringLiteral("loading"));
        QTRY_COMPARE_WITH_TIMEOUT(hub->state(), QStringLiteral("empty"), 3000);
        // Try again while the first refresh is still running waits for it, without a second one.
        hub->retry();
        QCOMPARE(hub->state(), QStringLiteral("loading"));
        QTRY_COMPARE_WITH_TIMEOUT(hub->state(), QStringLiteral("empty"), 3000);
        QCOMPARE(fp->calls.count("refresh"), 1);
        // The refresh ends after all: the apps appear.
        haveApps = true;
        finish(fp->jobs.last());
        QTRY_COMPARE(debs->calls.count("refresh"), 1);
        finish(debs->jobs.last());
        QTRY_COMPARE(hub->state(), QStringLiteral("ready"));
        delete hub;
        hub = nullptr;
    }
    // RoninHub opened for the first time by an account that isn't an administrator (29 Dec): there is no
    // catalogue, so it fetches one by itself, and the system's part is refused. Nobody asked for that:
    // no "You are not allowed to do this." over the welcome page. Any other failure still says why.
    void a_first_start_without_an_administrator_says_nothing_of_it_data()
    {
        QTest::addColumn<bool>("flathubFails");
        QTest::addColumn<QString>("why");
        QTest::addColumn<QString>("refusal");
        QTest::addColumn<QString>("shown");
        const QString no = "You are not allowed to do this.", net = "Couldn't reach the servers.";
        QTest::newRow("not an administrator") << false << no << "NotAllowed" << QString();
        QTest::newRow("no network") << false << net << QString() << net;
        QTest::newRow("another refusal") << false << net << "Busy" << net;
        QTest::newRow("Flathub's part fails") << true << QString() << QString() << net;
        // both at once: the network's reason stays, the refusal doesn't take its place
        QTest::newRow("not an administrator, no network") << true << no << "NotAllowed" << net;
    }
    void a_first_start_without_an_administrator_says_nothing_of_it()
    {
        QFETCH(bool, flathubFails);
        QFETCH(QString, why);
        QFETCH(QString, refusal);
        QFETCH(QString, shown);
        make(true);
        hub->start();
        QTRY_COMPARE(fp->calls.count("refresh"), 1);
        finish(fp->jobs.last(), !flathubFails, flathubFails ? "Couldn't reach the servers." : "");
        QTRY_COMPARE(debs->calls.count("refresh"), 1);
        finish(debs->jobs.last(), why.isEmpty(), why, refusal);
        QCOMPARE(hub->message(), shown);
        QTRY_COMPARE(hub->state(), QStringLiteral("empty"));   // it doesn't stay loading
    }
    void search_and_categories_fill_models()
    {
        hub->load();
        hub->search("krita");
        QCOMPARE(hub->searchResults()->rowCount(), 1);
        hub->showCategory("Create & Design");
        QCOMPARE(hub->discover()->rowCount(), 2);
        hub->showCategory(QString());
        QCOMPARE(hub->discover()->rowCount(), 3);  // apps only; the add-on is not in Discover
    }

    void withLargeCatalogue()
    {
        delete hub;
        fp = new FakeFlatpak;
        debs = new FakeDebs;
        catalogOk = catalogFlathub = true;
        hub = new Hub(fp, debs, [this](Catalog &c) {
            if (!catalogOk)
                return false;
            return c.load(catalogFlathub ? QStringList{FIXTURES "/catalog/flatpak", FIXTURES "/catalog/search"} : QStringList{},
                          {FIXTURES "/catalog/roninos"});
        });
    }
    // Owner, 23 Dec: Discover without its banner. Choosing a category took it away, and it stayed away
    // after visiting other pages, as the category does.
    void the_banner_stays_in_every_category()
    {
        withLargeCatalogue();
        hub->load();
        const QStringList banner = hub->featured();
        QCOMPARE(banner.size(), 2);
        QSignalSpy changed(hub, &Hub::featuredChanged);
        for (const QString &category : hub->categories() + QStringList{QString()}) {
            hub->showCategory(category);
            QCOMPARE(hub->featured(), banner);
        }
        // the home grid starts after the banner's apps; a category lists all of its own
        for (const auto &r : hub->discover()->rows())
            QVERIFY(!banner.contains(r.appId));
        hub->showCategory("Create & Design");
        QStringList ids;
        for (const auto &r : hub->discover()->rows())
            ids << r.appId;
        QVERIFY2(ids.contains("org.blender.Blender"), qPrintable(ids.join(' ')));
        QCOMPARE(changed.size(), 0);   // the same two apps: the banner is not started again
    }
    // The catalogue read again and failing, or read while Flathub's part is being replaced: the apps
    // shown, banner included, stay.
    void a_failed_reload_keeps_the_apps_shown()
    {
        withLargeCatalogue();
        hub->load();
        const QStringList banner = hub->featured();
        const int apps = hub->discover()->rowCount();
        for (const bool ok : {false, true}) {
            catalogOk = ok;
            catalogFlathub = false;
            hub->load();
            QCOMPARE(hub->state(), QStringLiteral("ready"));
            QCOMPARE(hub->featured(), banner);
            QCOMPARE(hub->discover()->rowCount(), apps);
            QCOMPARE(hub->message(), QString());
        }
        // nothing shown yet: it does say so
        withLargeCatalogue();
        catalogOk = false;
        hub->load();
        QCOMPARE(hub->state(), QStringLiteral("error"));
        QCOMPARE(hub->message(), QStringLiteral("Can't load apps right now. Check your internet connection."));
    }
    // Nothing to show because there is no room to read it: the connection has nothing to do with it
    void no_apps_on_a_full_disk_blames_the_disk()
    {
        const QByteArray cache = qgetenv("XDG_CACHE_HOME");
        const auto back = qScopeGuard([&] { cache.isNull() ? qunsetenv("XDG_CACHE_HOME") : qputenv("XDG_CACHE_HOME", cache); });
        withLargeCatalogue();
        catalogOk = false;
        qputenv("XDG_CACHE_HOME", "/proc/sys/fs");   // a file system with no room, ever
        hub->load();
        QCOMPARE(hub->message(), QStringLiteral("Can't load apps right now. There isn't enough free space. Free up some space and try again."));
        cache.isNull() ? qunsetenv("XDG_CACHE_HOME") : qputenv("XDG_CACHE_HOME", cache);
        QSignalSpy changed(hub, &Hub::loadProblemChanged);
        hub->load();   // there is room again, and it still can't be read
        QCOMPARE(hub->loadProblem(), QStringLiteral("Check your internet connection."));
        QCOMPARE(changed.size(), 1);
    }
    // Review, 23 Dec: an app installed from the search results went on saying it was not installed, and
    // the lists were made again (back to their top) at every change.
    void lists_change_in_place()
    {
        withLargeCatalogue();
        hub->load();
        hub->search("krita");
        QSignalSpy searchReset(hub->searchResults(), &QAbstractItemModel::modelReset);
        QSignalSpy discoverReset(hub->discover(), &QAbstractItemModel::modelReset);
        QVERIFY(!hub->searchResults()->rows().at(0).installed);
        fp->installedList << InstalledFlatpak{"org.kde.krita", "app/org.kde.krita/x86_64/stable", "flathub", "5.3"};
        hub->disksChanged();
        QVERIFY(hub->searchResults()->rows().at(0).installed);
        QCOMPARE(searchReset.size(), 0);
        QCOMPARE(discoverReset.size(), 0);
        // Library: one app more, one less
        QSignalSpy libraryReset(hub->library(), &QAbstractItemModel::modelReset);
        QCOMPARE(hub->library()->rowCount(), 1);
        fp->installedList.prepend(InstalledFlatpak{"org.blender.Blender", "app/org.blender.Blender/x86_64/stable", "flathub", "5.1"});
        hub->disksChanged();
        QCOMPARE(hub->library()->rowCount(), 2);
        QCOMPARE(hub->library()->rows().at(0).appId, QStringLiteral("org.blender.Blender"));
        fp->installedList.removeLast();
        hub->disksChanged();
        QCOMPARE(hub->library()->rowCount(), 1);
        QCOMPARE(hub->library()->rows().at(0).appId, QStringLiteral("org.blender.Blender"));
        QCOMPARE(libraryReset.size(), 0);
    }

    // --- downloaded files ---
    FileInfo steam()
    {
        FileInfo i;
        i.kind = FileKind::Deb;
        i.id = "steam-launcher";
        i.name = "Steam";
        i.version = "1:1.0.0.81";
        i.publisher = "Valve Corporation";
        i.size = 3 << 20;
        i.pullsIn = {"libfoo1", "xterm"};
        i.addsSource = true;
        return i;
    }
    QVariantMap opened(const QString &path)
    {
        hub->openFile(path);
        if (!QTest::qWaitFor([this] { return hub->file().value("state").toString() != QLatin1String("checking"); }, 5000))
            qWarning("the file was never read");
        return hub->file();
    }

    void opening_a_deb_shows_its_page()
    {
        files->infos["/d/steam.deb"] = steam();
        hub->load();
        const QVariantMap f = opened("/d/steam.deb");
        QCOMPARE(f.value("state").toString(), QStringLiteral("ready"));
        QCOMPARE(f.value("name").toString(), QStringLiteral("Steam"));
        QCOMPARE(f.value("kind").toString(), QStringLiteral("deb"));
        QCOMPARE(f.value("typeLabel").toString(), QStringLiteral(".deb package"));
        QCOMPARE(f.value("publisher").toString(), QStringLiteral("Valve Corporation"));
        QCOMPARE(f.value("pullsIn").toStringList(), (QStringList{"libfoo1", "xterm"}));
        QCOMPARE(f.value("action").toString(), QStringLiteral("Install"));
        const QStringList w = f.value("warnings").toStringList();
        QCOMPARE(w.value(0), QStringLiteral("This app doesn't come from RoninOS. Only install apps from sites you trust."));
        QVERIFY(w.contains("It also adds its own app source, so it will get updates from there."));
        QCOMPARE(f.value("note").toString(), QStringLiteral("Installing it asks for your password."));
    }

    void flatpak_and_appimage_pages_say_what_they_are()
    {
        FileInfo ref;
        ref.kind = FileKind::FlatpakRef;
        ref.id = "org.example.Game";
        ref.name = "Example Game";
        ref.addsSource = true;
        ref.permissions = {"Use the internet"};
        files->infos["/d/game.flatpakref"] = ref;
        FileInfo ai;
        ai.kind = FileKind::AppImage;
        ai.id = "Cool-App";
        ai.name = "Cool App";
        files->infos["/d/Cool.AppImage"] = ai;
        hub->load();
        QVariantMap f = opened("/d/game.flatpakref");
        QCOMPARE(f.value("typeLabel").toString(), QStringLiteral("Flatpak"));
        QCOMPARE(f.value("permissions").toStringList(), QStringList{"Use the internet"});
        QVERIFY(f.value("warnings").toStringList().contains("It also adds its own app source, so it will get updates from there."));
        QCOMPARE(f.value("note").toString(), QString());
        f = opened("/d/Cool.AppImage");
        QCOMPARE(f.value("typeLabel").toString(), QStringLiteral("AppImage"));
        QCOMPARE(f.value("action").toString(), QStringLiteral("Add to my apps"));
        QVERIFY(f.value("warnings").toStringList().contains("AppImages aren't sandboxed: it can read and change all your files."));
        QVERIFY(!f.value("warnings").toStringList().contains("It also adds its own app source, so it will get updates from there."));
    }

    // A file opened while another is still being read: the window goes on answering, and shows the
    // newest one.
    void the_newest_file_opened_is_the_one_shown()
    {
        for (const char *p : {"/a.deb", "/b.deb", "/c.deb"}) {
            FileInfo i = steam();
            i.name = QString::fromLatin1(p);
            files->infos[p] = i;
        }
        files->inspectMs = 300;
        QElapsedTimer t;
        t.start();
        hub->openFile("/a.deb");
        hub->openFile("/b.deb");
        hub->openFile("/c.deb");
        QVERIFY2(t.elapsed() < 150, qPrintable(QString::number(t.elapsed())));
        QCOMPARE(hub->file().value("state").toString(), QStringLiteral("checking"));
        QTRY_COMPARE(hub->file().value("state").toString(), QStringLiteral("ready"));
        QCOMPARE(hub->file().value("name").toString(), QStringLiteral("/c.deb"));
    }
    // Another file opened in the middle of an install: the install goes on to its end, and the page
    // shows the new file, free to be installed after it.
    void a_file_opened_during_an_install_leaves_it_running()
    {
        FileInfo a = steam(), b = steam();
        b.id = "other"; b.name = "Other";
        files->infos["/a.deb"] = a;
        files->infos["/b.deb"] = b;
        hub->load();
        opened("/a.deb");
        hub->installFile();
        QCOMPARE(debs->calls.last(), QStringLiteral("install-file /a.deb"));
        debs->jobs.last()->reportProgress(40, QStringLiteral("Installing"));
        QCOMPARE(opened("/b.deb").value("name").toString(), QStringLiteral("Other"));
        QCOMPARE(hub->file().value("status").toString(), QString());
        QVERIFY(hub->busy());
        hub->installFile();   // waits for its turn
        QCOMPARE(debs->calls.filter("install-file").size(), 1);
        QCOMPARE(hub->file().value("status").toString(), QStringLiteral("waiting"));
        debs->installedList.insert("steam-launcher", "1");
        finish(debs->jobs.last());
        QTRY_COMPARE(debs->calls.filter("install-file").size(), 2);
        QVERIFY(!hub->file().value("installed").toBool());   // the first one's end says nothing of this
        debs->installedList.insert("other", "1");
        debs->fileList.insert("other", {});
        finish(debs->jobs.last());
        QTRY_VERIFY(hub->file().value("installed").toBool());
        // removed from Library later: its page no longer says it is installed
        debs->installedList.remove("other");
        hub->disksChanged();
        QVERIFY(!hub->file().value("installed").toBool());
    }
    void a_file_says_what_it_takes_the_place_of()
    {
        FileInfo i = steam();
        i.replaces = {"steam-devices"};
        files->infos["/d/steam.deb"] = i;
        hub->load();
        QVERIFY(opened("/d/steam.deb").value("warnings").toStringList().contains("It includes steam-devices, so the one you have is removed."));
        i.replaces = {"a", "b", "c"};
        files->infos["/d/steam.deb"] = i;
        QVERIFY(opened("/d/steam.deb").value("warnings").toStringList().contains("It includes a, b and c, so the ones you have are removed."));
    }
    void installing_each_kind_uses_its_backend()
    {
        const QList<QPair<QString, FileKind>> cases{{"/d/steam.deb", FileKind::Deb},
                                                    {"/d/x.flatpak", FileKind::FlatpakBundle},
                                                    {"/d/x.flatpakref", FileKind::FlatpakRef},
                                                    {"/d/Cool.AppImage", FileKind::AppImage}};
        for (const auto &c : cases) {
            FileInfo i = steam();
            i.kind = c.second;
            files->infos[c.first] = i;
        }
        hub->load();
        for (const auto &c : cases) {
            opened(c.first);
            hub->installFile();
        }
        // one job at a time: each starts when the one before it ends
        QCOMPARE(debs->calls, QStringList{"install-file /d/steam.deb"});
        QCOMPARE(hub->file().value("status").toString(), QStringLiteral("waiting"));
        finish(debs->jobs.at(0));
        finish(fp->jobs.at(0));
        finish(fp->jobs.at(1));
        QCOMPARE(fp->calls, (QStringList{"install-bundle /d/x.flatpak", "install-ref /d/x.flatpakref"}));
        QCOMPARE(files->calls, QStringList{"add /d/Cool.AppImage"});
        // the page still open (the AppImage's) follows its own job and ends on Open
        QCOMPARE(hub->file().value("status").toString(), QStringLiteral("running"));
        QCOMPARE(hub->file().value("installed").toBool(), false);
        finish(files->jobs.first());
        QCOMPARE(hub->file().value("installed").toBool(), true);
        QCOMPARE(hub->file().value("status").toString(), QString());
    }

    void bad_file_cannot_be_installed()
    {
        FileInfo bad;
        bad.kind = FileKind::Unknown;
        bad.error = "This file isn't a valid package.";
        files->infos["/d/notes.deb"] = bad;
        hub->load();
        hub->openFile("/d/notes.deb");
        QTRY_COMPARE(hub->file().value("state").toString(), QStringLiteral("error"));
        QCOMPARE(hub->file().value("error").toString(), QStringLiteral("This file isn't a valid package."));
        hub->installFile();
        QVERIFY(debs->calls.isEmpty() && fp->calls.isEmpty() && files->calls.isEmpty());
    }

    // An app installed from a downloaded file keeps the file's name and icon in the Library,
    // also after RoninHub restarts and after the file and the download cache are gone.
    void library_keeps_the_name_and_icon_of_an_app_installed_from_a_file()
    {
        QTemporaryDir home;
        qputenv("XDG_DATA_HOME", home.filePath("data").toUtf8());
        const QString icon = home.filePath("cached.png");
        QFile f(icon);
        QVERIFY(f.open(QIODevice::WriteOnly));
        f.write("\x89PNG\r\n\x1a\n-icon");
        f.close();
        const QList<QPair<QString, FileKind>> cases{{"/d/orc.flatpak", FileKind::FlatpakBundle}, {"/d/web.deb", FileKind::Deb}};
        for (const auto &c : cases) {
            make();
            FileInfo i;
            i.kind = c.second;
            i.path = c.first;
            i.id = c.second == FileKind::Deb ? "vendor-web" : "io.example.Orc";
            i.name = c.second == FileKind::Deb ? "Vendor Web" : "Decode Orc";
            i.iconPath = icon;
            files->infos[c.first] = i;
            hub->load();
            hub->openFile(c.first);
            QTRY_COMPARE(hub->file().value("state").toString(), QStringLiteral("ready"));
            hub->installFile();
            if (c.second == FileKind::Deb) {
                QVERIFY(!debs->jobs.isEmpty());
                finish(debs->jobs.last());
            } else {
                QVERIFY(!fp->jobs.isEmpty());
                finish(fp->jobs.last());
            }
        }
        QFile::remove(icon);
        make();
        fp->installedList = {{"io.example.Orc", "app/io.example.Orc/x86_64/stable", "", "2.12", true, false}};
        debs->installedList.insert("vendor-web", "1.0");
        debs->fileList = {{"vendor-web", {}}};
        hub->load();
        const auto rows = rowsOf(hub->library());
        QCOMPARE(rows.value("io.example.Orc").name, QStringLiteral("Decode Orc"));
        QCOMPARE(rows.value("vendor-web").name, QStringLiteral("Vendor Web"));
        for (const QString id : {"io.example.Orc", "vendor-web"}) {
            QFile kept(rows.value(id).icon);
            QVERIFY2(kept.open(QIODevice::ReadOnly), qPrintable(id + ": " + rows.value(id).icon));
            QCOMPARE(kept.readAll(), QByteArray("\x89PNG\r\n\x1a\n-icon"));
        }
        qunsetenv("XDG_DATA_HOME");
    }

    // --- the bar's updates icon and RoninHub's own notifications ---
    QJsonObject readStatus(const QString &file)
    {
        QFile f(file);
        return f.open(QIODevice::ReadOnly) ? QJsonDocument::fromJson(f.readAll()).object() : QJsonObject();
    }
    InstalledFlatpak blenderUpdate() { return {"org.blender.Blender", "app/org.blender.Blender/x86_64/stable", "flathub", "5.2"}; }

    // Opened from "Updates available": while the first list is read, the page says it is checking,
    // never "Everything is up to date".
    void updates_say_checking_until_the_first_list_is_in()
    {
        fp->updatesDelayMs = 400;
        fp->updateList = {blenderUpdate()};
        hub->load();
        QSignalSpy done(hub, &Hub::updatesRefreshed);
        hub->refreshUpdateList();
        QCOMPARE(hub->updatesState(), QStringLiteral("checking"));
        QVERIFY(done.wait(5000));
        QCOMPARE(hub->updatesState(), QString());
        QCOMPARE(hub->updateCount(), 1);
        hub->refreshUpdateList();  // later refreshes keep the list on screen
        QCOMPARE(hub->updatesState(), QString());
        QVERIFY(done.wait(5000));
    }

    void the_status_file_counts_update_rows_and_says_when_a_restart_waits()
    {
        wireRestart();
        const QString status = stateDir.path() + "/state/updates.json";
        hub->setStatusFile(status);
        debs->upgradeList = {{"app-dummy", "1.0", "1.1", 10}, {"libfoo1", "1", "2", 5}};
        fp->updateList = {blenderUpdate()};
        hub->load();
        checkNow();
        QJsonObject j = readStatus(status);
        QCOMPARE(j.value("count").toInt(), 3);  // one row per system package, and Blender
        QCOMPARE(j.value("restart").toBool(), false);
        QVERIFY(qAbs(j.value("checked").toInteger() - QDateTime::currentSecsSinceEpoch()) < 60);
        QFile reboot(rebootRequired());
        QVERIFY(reboot.open(QIODevice::WriteOnly));
        reboot.close();
        debs->upgradeList.clear();
        refreshUpdates();
        j = readStatus(status);
        QCOMPARE(j.value("count").toInt(), 1);
        QCOMPARE(j.value("restart").toBool(), true);
        QFile::remove(rebootRequired());
        debs->stagedFlag = true;
        debs->upgradeList = {{"app-dummy", "1.0", "1.1", 10}};
        refreshUpdates();
        QCOMPARE(readStatus(status).value("restart").toBool(), true);
    }

    // audit 2026-12-15: a check that couldn't read the system's list wrote "count": 0, which the bar's
    // icon showed as up to date. A failed check says so, and keeps the count and time of the last good one.
    void a_failed_check_is_not_written_as_up_to_date()
    {
        const QString status = stateDir.path() + "/failed/updates.json";
        wireRestart();
        hub->setStatusFile(status);
        debs->upgradeList = {{"app-dummy", "1.0", "1.1", 10}, {"libfoo1", "1", "2", 5}};
        hub->load();
        checkNow();
        QJsonObject good = readStatus(status);
        QCOMPARE(good.value("count").toInt(), 2);
        QCOMPARE(good.value("failed").toBool(), false);
        good.insert("checked", 1000);   // an earlier check, so a new time can't pass for the old one
        {
            QFile f(status);
            QVERIFY(f.open(QIODevice::WriteOnly | QIODevice::Truncate));
            f.write(QJsonDocument(good).toJson(QJsonDocument::Compact));
        }
        // the timer's check, in a process of its own, that can't read the list
        make();
        wireRestart();
        hub->setStatusFile(status);
        debs->upgradeError = QStringLiteral("apt is busy");
        hub->load();
        refreshUpdates();
        const QJsonObject bad = readStatus(status);
        QCOMPARE(bad.value("failed").toBool(), true);
        QCOMPARE(bad.value("count").toInt(), 2);
        QCOMPARE(bad.value("checked").toInteger(), 1000);
        // and the next good check clears it
        debs->upgradeError.clear();
        debs->upgradeList = {{"app-dummy", "1.0", "1.1", 10}};
        checkNow();
        QCOMPARE(readStatus(status).value("failed").toBool(), false);
        QCOMPARE(readStatus(status).value("count").toInt(), 1);
    }

    // audit 2026-12-15: with no internet, apt update fails but the old list still reads fine; the bar
    // showed "up to date". A check whose refresh failed is written as failed, keeping the last good time.
    void a_check_without_internet_is_written_as_failed()
    {
        const QString status = stateDir.path() + "/offline/updates.json";
        wireRestart();
        hub->setStatusFile(status);
        debs->upgradeList = {{"app-dummy", "1.0", "1.1", 10}};
        hub->load();
        hub->checkUpdates();
        finish(debs->jobs.last());  // refresh
        QTRY_COMPARE(readStatus(status).value("count").toInt(), 1);
        QCOMPARE(readStatus(status).value("failed").toBool(), false);
        const qint64 good = readStatus(status).value("checked").toInteger();
        QTest::qWait(1100);   // a new check would get a later time
        hub->checkUpdates();
        finish(debs->jobs.last(), false, QStringLiteral("no network"));
        QTRY_COMPARE(readStatus(status).value("failed").toBool(), true);
        QCOMPARE(readStatus(status).value("checked").toInteger(), good);
        QCOMPARE(hub->listFailed(), true);
        hub->checkUpdates();
        finish(debs->jobs.last());
        QTRY_COMPARE(readStatus(status).value("failed").toBool(), false);
    }

    // audit of main 2026-12-16: a laptop with no network at login failed its check ~4 minutes in, and
    // the bar showed a problem at once. A check that fails while the PC has no internet says so
    // ("offline"), apart from a real failure; a refresh that fails with the network up is a real one.
    void a_check_that_fails_without_a_network_says_offline()
    {
        const QString status = stateDir.path() + "/nonet/updates.json";
        wireRestart();
        hub->setStatusFile(status);
        bool online = true;
        hub->setOnlineProbe([&online] { return online; });
        debs->upgradeList = {{"app-dummy", "1.0", "1.1", 10}};
        hub->load();
        hub->checkUpdates();
        finish(debs->jobs.last());
        QTRY_COMPARE(readStatus(status).value("count").toInt(), 1);
        QCOMPARE(readStatus(status).value("offline").toBool(), false);
        const qint64 good = readStatus(status).value("checked").toInteger();
        online = false;
        hub->checkUpdates();
        finish(debs->jobs.last(), false, QStringLiteral("no network"));
        QTRY_COMPARE(readStatus(status).value("failed").toBool(), true);
        QCOMPARE(readStatus(status).value("offline").toBool(), true);
        QCOMPARE(readStatus(status).value("checked").toInteger(), good);
        QCOMPARE(readStatus(status).value("count").toInt(), 1);
        QCOMPARE(hub->listFailed(), true);   // the timer's service still tries again soon
        // opening RoninHub afterwards (no check) keeps that word
        make();
        hub->setStatusFile(status);
        QSignalSpy listed(hub, &Hub::updatesRefreshed);
        hub->load();
        hub->refreshUpdateList();
        QTRY_COMPARE(listed.size(), 1);
        QCOMPARE(readStatus(status).value("offline").toBool(), true);
        // with the network up, a failed refresh is a real failure
        make();
        wireRestart();
        hub->setStatusFile(status);
        hub->setOnlineProbe([] { return true; });
        hub->load();
        hub->checkUpdates();
        finish(debs->jobs.last(), false, QStringLiteral("NO_PUBKEY"));
        QTRY_COMPARE(readStatus(status).value("offline").toBool(), false);
        QCOMPARE(readStatus(status).value("failed").toBool(), true);
        // a list that can't be read is never "offline"
        make();
        wireRestart();
        hub->setStatusFile(status);
        hub->setOnlineProbe([] { return false; });
        debs->upgradeError = QStringLiteral("apt is busy");
        hub->load();
        hub->checkUpdates();
        finish(debs->jobs.last());
        QTRY_COMPARE(readStatus(status).value("failed").toBool(), true);
        QCOMPARE(readStatus(status).value("offline").toBool(), false);
        // the next good check clears both
        debs->upgradeError.clear();
        hub->setOnlineProbe([] { return true; });
        hub->checkUpdates();
        finish(debs->jobs.last());
        QTRY_COMPARE(readStatus(status).value("failed").toBool(), false);
        QCOMPARE(readStatus(status).value("offline").toBool(), false);
    }

    // second audit of main 2026-12-16: without Debian's connectivity check NetworkManager calls a
    // captive portal or a provider outage "online". The helper says when apt failed for want of a
    // network (kRefreshNoNetwork); that is offline whatever NetworkManager says. The real probe, no
    // setOnlineProbe here: where this runs with a network, NetworkManager's word is "online".
    // independent audit of main 2026-12-16: a refresh the helper turned away because it was busy (an
    // app or the driver installing, two users' timers at once) is no failed check: the bar keeps
    // the last check's word. The timer's check does end in failure, so its service tries again in
    // minutes, not at the next turn of the timer (review of #52).
    void a_refresh_refused_as_busy_is_no_failure()
    {
        const QString status = stateDir.path() + "/busy/updates.json";
        QDir().mkpath(stateDir.path() + "/busy");
        {
            QFile f(status);
            QVERIFY(f.open(QIODevice::WriteOnly));
            f.write(R"({"count":2,"restart":false,"checked":1765900000,"failed":false,"offline":false})");
        }
        wireRestart();
        hub->setStatusFile(status);
        hub->load();
        QSignalSpy read(hub, &Hub::updatesRefreshed);
        hub->checkUpdates();
        finish(debs->jobs.last(), false, "RoninHub is busy with another task.", "Busy");
        QTRY_VERIFY(read.count() > 0);   // the list was read again
        QCOMPARE(readStatus(status).value("checked").toInteger(), qint64(1765900000));
        QCOMPARE(readStatus(status).value("failed").toBool(), false);
        QCOMPARE(hub->listFailed(), false);
        QCOMPARE(hub->checkTurnedAway(), true);   // the timer's service tries again soon
        QVERIFY(!hub->updatesError().contains("internet"));
        hub->checkUpdates();
        finish(debs->jobs.last());
        QTRY_VERIFY(readStatus(status).value("checked").toInteger() > qint64(1765900000));
        QCOMPARE(hub->checkTurnedAway(), false);
    }
    // review of #52: a good check still waiting for its list (another reading was under way) was
    // forgotten when the next one was turned away as busy
    void a_busy_refusal_never_forgets_a_good_check_waiting_for_its_list()
    {
        const QString status = stateDir.path() + "/busy3/updates.json";
        QDir().mkpath(stateDir.path() + "/busy3");
        {
            QFile f(status);
            QVERIFY(f.open(QIODevice::WriteOnly));
            f.write(R"({"count":2,"restart":false,"checked":1765900000,"failed":false,"offline":false})");
        }
        wireRestart();
        hub->setStatusFile(status);
        hub->load();
        QSignalSpy read(hub, &Hub::updatesRefreshed);
        fp->updatesDelayMs = 1000;   // still being read while both checks end
        hub->refreshUpdateList();
        hub->checkUpdates();
        Job *good = debs->jobs.last();
        good->finish(true);
        QCoreApplication::sendPostedEvents(good);
        hub->checkUpdates();
        Job *busy = debs->jobs.last();
        QVERIFY(busy != good);
        busy->finish(false, "RoninHub is busy with another task.", "Busy");
        QCoreApplication::sendPostedEvents(busy);
        QTRY_VERIFY(read.count() > 0);
        QTRY_VERIFY(readStatus(status).value("checked").toInteger() > qint64(1765900000));
    }
    // review of lab/roninhub-audit8: a busy refusal after a check that really failed kept the bar's
    // word but cleared the page's "Couldn't check for updates": no check changes nothing
    void a_busy_refusal_keeps_the_last_checks_error()
    {
        const QString status = stateDir.path() + "/busy2/updates.json";
        QDir().mkpath(stateDir.path() + "/busy2");
        wireRestart();
        hub->setStatusFile(status);
        hub->load();
        hub->checkUpdates();
        finish(debs->jobs.last(), false, "Couldn't check for updates. Check your internet connection.");
        QTRY_COMPARE(hub->updatesError(), QStringLiteral("Couldn't check for updates. Check your internet connection."));
        QSignalSpy read(hub, &Hub::updatesRefreshed);
        hub->checkUpdates();
        finish(debs->jobs.last(), false, "RoninHub is busy with another task.", "Busy");
        QTRY_VERIFY(read.count() > 0);
        QCOMPARE(hub->updatesError(), QStringLiteral("Couldn't check for updates. Check your internet connection."));
        QCOMPARE(readStatus(status).value("failed").toBool(), true);
    }
    // independent audit of main 2026-12-16: someone who isn't an administrator may not refresh
    // (polkit says no). That is no failure either: the check reads the lists the system has, dated
    // when the system last fetched them, and the page says who can check.
    void a_refresh_not_allowed_reads_the_system_lists_as_they_are()
    {
        const QString status = stateDir.path() + "/notadmin/updates.json";
        wireRestart();
        hub->setStatusFile(status);
        debs->listsFetched = 1765800000;
        hub->load();
        QSignalSpy read(hub, &Hub::updatesRefreshed);
        hub->checkUpdates();
        finish(debs->jobs.last(), false, "You are not allowed to do this.", "NotAllowed");
        QTRY_VERIFY(read.count() > 0);
        QCOMPARE(readStatus(status).value("checked").toInteger(), qint64(1765800000));
        QCOMPARE(readStatus(status).value("failed").toBool(), false);
        QCOMPARE(hub->listFailed(), false);
        QCOMPARE(hub->updatesError(), QStringLiteral("Only an administrator can check for updates."));
        // and nothing over the page they are on: RoninHub checks by itself when it opens (24 Dec)
        QCOMPARE(hub->message(), QString());
    }

    // only that one is kept quiet: any other check that fails, and any other job turned away, says why
    void a_failed_check_and_another_job_turned_away_still_say_why()
    {
        wireRestart();
        hub->load();
        hub->checkUpdates();
        finish(debs->jobs.last(), false, kRefreshNoNetwork);
        QCOMPARE(hub->message(), QString(kRefreshNoNetwork));
        hub->clearMessage();
        const int before = debs->jobs.size();
        hub->removePrograms({QStringLiteral("some-program")}, [](const QStringList &) {});
        QCOMPARE(debs->jobs.size(), before + 1);
        finish(debs->jobs.last(), false, "You are not allowed to do this.", "NotAllowed");
        QCOMPARE(hub->message(), QStringLiteral("You are not allowed to do this."));
    }

    void a_refresh_apt_says_failed_for_want_of_a_network_is_offline()
    {
        const QString status = stateDir.path() + "/aptnonet/updates.json";
        wireRestart();
        hub->setStatusFile(status);
        hub->load();
        hub->checkUpdates();
        finish(debs->jobs.last(), false, kRefreshNoNetwork);
        QTRY_COMPARE(readStatus(status).value("failed").toBool(), true);
        QCOMPARE(readStatus(status).value("offline").toBool(), true);
        // any other failure: offline only if the PC really has no network (the real probe decides)
        QNetworkInformation::loadBackendByFeatures(QNetworkInformation::Feature::Reachability);
        const auto r = QNetworkInformation::instance() ? QNetworkInformation::instance()->reachability()
                                                         : QNetworkInformation::Reachability::Unknown;
        const bool noNetwork = r != QNetworkInformation::Reachability::Online && r != QNetworkInformation::Reachability::Unknown;
        qInfo("the real probe: reachability %d, no network %d", int(r), noNetwork);
        hub->checkUpdates();
        finish(debs->jobs.last(), false, QStringLiteral("Couldn't check for updates. Check your internet connection."));
        QTRY_COMPARE(readStatus(status).value("offline").toBool(), noNetwork);
        QCOMPARE(readStatus(status).value("failed").toBool(), true);
    }

    // audit 2026-12-15 (fifth): opening RoninHub reads the list apt already has, without checking:
    // that is no check, so the bar keeps what the last check said and when.
    void opening_roninhub_without_a_check_keeps_what_the_last_check_said()
    {
        const QString status = stateDir.path() + "/open/updates.json";
        QDir().mkpath(QFileInfo(status).absolutePath());
        for (const QByteArray &before : {QByteArray("{\"checked\":1000,\"count\":2,\"failed\":true,\"restart\":false}\n"),
                                         QByteArray("{\"checked\":1000,\"count\":0,\"failed\":false,\"restart\":false}\n")}) {
            {
                QFile f(status);
                QVERIFY(f.open(QIODevice::WriteOnly | QIODevice::Truncate));
                f.write(before);
            }
            make();
            hub->setStatusFile(status);
            QSignalSpy listed(hub, &Hub::updatesRefreshed);
            hub->load();
            hub->refreshUpdateList();
            QTRY_COMPARE(listed.size(), 1);
            const QJsonObject before_ = QJsonDocument::fromJson(before).object();
            QCOMPARE(readStatus(status).value("checked").toInteger(), 1000);
            QCOMPARE(readStatus(status).value("failed").toBool(), before_.value("failed").toBool());
        }
    }

    // The timer's check runs with nobody at the computer: it asks the helper only to refresh (polkit
    // without a dialog) and reads lists, never an action that can ask for a password (fifth audit).
    void the_background_check_asks_the_helper_only_to_refresh()
    {
        const QString status = stateDir.path() + "/bg/updates.json";
        wireRestart();
        hub->setStatusFile(status);
        debs->upgradeList = {{"app-dummy", "1.0", "1.1", 10}};
        hub->load();
        debs->calls.clear();
        QSignalSpy checked(hub, &Hub::checked);
        hub->checkInBackground();
        finish(debs->jobs.last());
        QTRY_COMPARE(checked.size(), 1);
        QCOMPARE(debs->calls, QStringList{"refresh"});
    }

    // With no system bus at all a check has looked at nothing: it writes neither "up to date" nor
    // "failed", and the bar keeps the last state it had, with its time (review 2026-12-15).
    void a_check_with_no_system_bus_leaves_the_bar_as_it_was()
    {
        const QString status = stateDir.path() + "/nobus/updates.json";
        QDir().mkpath(QFileInfo(status).absolutePath());
        const QByteArray before = "{\"checked\":1000,\"count\":3,\"failed\":false,\"restart\":false}\n";
        {
            QFile f(status);
            QVERIFY(f.open(QIODevice::WriteOnly | QIODevice::Truncate));
            f.write(before);
        }
        wireRestart();
        hub->setStatusFile(status);
        debs->systemAvailableFlag = false;
        hub->load();
        hub->checkUpdates();
        finish(debs->jobs.last(), false, QStringLiteral("RoninHub's helper isn't available. Restart your computer and try again."));
        QTRY_VERIFY(hub->updatesError().size() > 0);
        QFile f(status);
        QVERIFY(f.open(QIODevice::ReadOnly));
        QCOMPARE(f.readAll(), before);
    }

    void the_background_check_says_updates_are_available_only_when_there_are_more()
    {
        const QString status = stateDir.path() + "/check/updates.json";
        QStringList opened;
        auto check = [&](const QList<InstalledFlatpak> &apps) {
            make();
            wireRestart();
            hub->setStatusFile(status);
            hub->setPageOpener([&](const QString &page, const QString &) { opened << page; });
            fp->updateList = apps;
            hub->load();
            QSignalSpy checked(hub, &Hub::checked);
            hub->checkInBackground();
            QTRY_VERIFY(!debs->jobs.isEmpty());
            finish(debs->jobs.last());
            // counted, not waited for: the signal can already have come while finish() ran
            QTRY_COMPARE_WITH_TIMEOUT(checked.count(), 1, 5000);
            // it only looks: nothing is downloaded or installed
            QVERIFY2(fp->calls.isEmpty(), qPrintable(fp->calls.join(", ")));
            QCOMPARE(debs->calls, QStringList{"refresh"});
        };
        check({blenderUpdate()});
        QCOMPARE(notifier->titles, QStringList{"Updates available"});
        QCOMPARE(notifier->bodies.last(), QStringLiteral("Blender"));
        QCOMPARE(notifier->labels.last(), QStringLiteral("Open Updates"));
        notifier->action();
        QCOMPARE(opened, QStringList{"updates"});
        QCOMPARE(readStatus(status).value("count").toInt(), 1);
        check({blenderUpdate()});  // the same update the next time: no new notice
        QVERIFY(notifier->titles.isEmpty());
        check({});
        QVERIFY(notifier->titles.isEmpty());
        QCOMPARE(readStatus(status).value("count").toInt(), 0);
        debs->upgradeList = {};
        check({blenderUpdate()});  // more than last time again
        QCOMPARE(notifier->titles, QStringList{"Updates available"});
    }

    // With the Updates page in view the timer's check gives no notice: the page has to show what it found.
    void what_the_timers_check_found_comes_to_the_open_page()
    {
        debs->upgradeList = {};
        hub->load();
        refreshUpdates();
        QCOMPARE(hub->updates()->rows().size(), 0);
        fp->updateList = {blenderUpdate()};
        hub->updatesFoundElsewhere();
        QTRY_COMPARE(hub->updates()->rows().size(), 1);
        QCOMPARE(debs->calls.count("refresh"), 0);   // that check has just done it
        // what the person left out stays out: the list is read with the page before them
        hub->setUpdateSelected("flatpak:org.blender.Blender", false);
        QCOMPARE(hub->selectedUpdateCount(), 0);
        QSignalSpy read(hub, &Hub::updatesRefreshed);
        hub->updatesFoundElsewhere();
        QTRY_COMPARE(read.size(), 1);
        QCOMPARE(hub->updates()->rows().size(), 1);
        QCOMPARE(hub->selectedUpdateCount(), 0);
        // not under an install: when it ends, once
        fp->updateList.clear();
        hub->install("org.kde.krita", "flatpak");
        QVERIFY(hub->busy());
        hub->updatesFoundElsewhere();
        QTest::qWait(300);
        QCOMPARE(read.size(), 1);
        finish(fp->jobs.last());
        QTRY_COMPARE(hub->updates()->rows().size(), 0);
        QTest::qWait(300);
        QCOMPARE(read.size(), 2);
        hub->install("org.kde.krita", "flatpak");   // the next one has nothing to look for
        finish(fp->jobs.last());
        QTest::qWait(300);
        QCOMPARE(read.size(), 2);
    }
    // Firmware too: an open window reads it at its own checks only (review 26 Dec).
    void firmware_the_timers_check_found_comes_to_the_open_page_data()
    {
        QTest::addColumn<bool>("busy");
        QTest::newRow("nothing going on") << false;
        QTest::newRow("under an install") << true;
    }
    void firmware_the_timers_check_found_comes_to_the_open_page()
    {
        QFETCH(bool, busy);
        auto *fw = new FakeFirmware;
        hub->setFirmware(fw);
        const QString status = stateDir.path() + "/found-firmware-" + (busy ? "busy" : "free") + "/updates.json";
        hub->setStatusFile(status);
        debs->upgradeList = {};
        hub->load();
        refreshUpdates();
        QCOMPARE(hub->updateCount(), 0);
        FirmwareUpdate dock;
        dock.device = "dock";
        dock.name = "Dock";
        dock.to = "2";
        fw->list = {dock};
        if (busy)
            hub->install("org.kde.krita", "flatpak");
        hub->updatesFoundElsewhere();
        if (busy) {
            QTest::qWait(300);
            QCOMPARE(hub->updateRowsIn("firmware"), 0);
            finish(fp->jobs.last());
        }
        QTRY_COMPARE(hub->updateRowsIn("firmware"), 1);
        QTRY_COMPARE(readStatus(status).value("count").toInt(), 1);   // the bar has it as well
        QCOMPARE(fw->reads.load(), 2);
        QCOMPARE(fw->refreshes.load(), 0);   // that check has just fetched it
    }

    void finished_work_is_announced_only_while_the_window_is_behind()
    {
        wireRestart();
        QList<QPair<QString, QString>> opened;
        hub->setPageOpener([&](const QString &page, const QString &app) { opened << qMakePair(page, app); });
        hub->load();
        hub->setWindowActive(true);
        hub->install("org.blender.Blender", "flatpak");
        finish(fp->jobs.last());
        QVERIFY(notifier->titles.isEmpty());
        hub->setWindowActive(false);
        hub->install("org.blender.Blender", "flatpak");
        finish(fp->jobs.last());
        QCOMPARE(notifier->titles.last(), QStringLiteral("Blender is installed"));
        QCOMPARE(notifier->labels.last(), QStringLiteral("Open RoninHub"));
        notifier->action();
        QCOMPARE(opened.last(), qMakePair(QStringLiteral("app"), QStringLiteral("org.blender.Blender")));
        hub->install("org.blender.Blender", "flatpak");
        finish(fp->jobs.last(), false, "Couldn't download Blender. Check your internet connection.");
        QCOMPARE(notifier->titles.last(), QStringLiteral("Couldn't install Blender"));
        QCOMPARE(notifier->bodies.last(), QStringLiteral("Couldn't download Blender. Check your internet connection."));
        fp->updateList = {blenderUpdate()};
        refreshUpdates();
        hub->updateAll();
        QTRY_COMPARE(fp->calls.last(), QStringLiteral("update app/org.blender.Blender/x86_64/stable"));
        finish(fp->jobs.last());
        QTRY_VERIFY(fp->calls.contains("update-all"));
        finish(fp->jobs.last());
        QTRY_COMPARE(notifier->titles.last(), QStringLiteral("Your apps are updated"));
        notifier->action();
        QCOMPARE(opened.last().first, QStringLiteral("updates"));
    }

    void library_lists_appimages_and_file_debs()
    {
        files->images = {{"Cool-App", "Cool App", "/home/ronin/Applications/Cool-App.AppImage", "/i/cool.png", "2.1", true}};
        debs->installedList.insert("thirdparty-app", "1.0");
        debs->fileList = {{"thirdparty-app", {}}};
        hub->load();
        QHash<QString, AppListModel::Row> rows;
        for (const auto &r : hub->library()->rows())
            rows.insert(r.appId, r);
        QVERIFY(rows.contains("Cool-App"));
        QCOMPARE(rows["Cool-App"].kind, QStringLiteral("appimage"));
        QCOMPARE(rows["Cool-App"].detail, QStringLiteral("AppImage"));
        QCOMPARE(rows["Cool-App"].name, QStringLiteral("Cool App"));
        QCOMPARE(rows["Cool-App"].version, QStringLiteral("2.1"));
        QVERIFY(rows.contains("thirdparty-app"));
        QCOMPARE(rows["thirdparty-app"].kind, QStringLiteral("deb"));
        QCOMPARE(rows["thirdparty-app"].detail, QStringLiteral(".deb · installed from a file"));
        hub->remove("Cool-App", "appimage");
        QCOMPARE(files->calls, QStringList{"remove Cool-App"});
        finish(files->jobs.first());
        hub->remove("thirdparty-app", "deb");
        QCOMPARE(debs->calls, QStringList{"remove thirdparty-app"});
    }

    // The owner's PC 2026-12-18: Library offered "Remove" on RoninHub itself. A package on the
    // protected list is part of RoninOS: its row can't be removed, and remove() refuses it too
    // (the CLI's path included).
    void library_never_offers_to_remove_part_of_roninos()
    {
        QTemporaryDir dir;
        QFile list(dir.filePath("protected-packages"));
        QVERIFY(list.open(QIODevice::WriteOnly));
        list.write("# kept\nblender\nthirdparty-app\n");
        list.close();
        qputenv("RONINHUB_PROTECTED_PACKAGES", QFile::encodeName(list.fileName()));
        const auto unset = qScopeGuard([] { qunsetenv("RONINHUB_PROTECTED_PACKAGES"); });
        make();
        debs->installedList.insert("blender", "5.0-1");
        debs->installedList.insert("krita", "5.2-1");
        debs->installedList.insert("thirdparty-app", "1.0");
        debs->fileList = {{"thirdparty-app", {}}};
        fp->installedList << InstalledFlatpak{"org.blender.Blender", "app/org.blender.Blender/x86_64/stable", "flathub", "5.1"};
        hub->load();
        QHash<QString, bool> removable;
        for (const auto &r : hub->library()->rows())
            removable.insert(r.appId + ' ' + r.kind, r.removable);
        QCOMPARE(removable.size(), 4);
        QCOMPARE(removable.value("org.blender.Blender deb", true), false);
        QCOMPARE(removable.value("thirdparty-app deb", true), false);
        QCOMPARE(removable.value("org.kde.krita deb", false), true);
        QCOMPARE(removable.value("org.blender.Blender flatpak", false), true);   // the Flatpak is not the system's
        const int row = [&] {
            for (int i = 0; i < hub->library()->rowCount(); ++i)
                if (hub->library()->rows().at(i).appId == "org.blender.Blender" && hub->library()->rows().at(i).kind == "deb")
                    return i;
            return -1;
        }();
        QCOMPARE(hub->library()->data(hub->library()->index(row), AppListModel::RemovableRole).toBool(), false);
        QVERIFY(!hub->removable("org.blender.Blender", "deb"));
        QVERIFY(!hub->removable("thirdparty-app", "deb"));
        QVERIFY(hub->removable("org.kde.krita", "deb"));
        QVERIFY(hub->removable("org.blender.Blender", "flatpak"));
        hub->remove("org.blender.Blender", "deb");
        hub->remove("thirdparty-app", "deb");
        QVERIFY2(debs->calls.isEmpty(), qPrintable(debs->calls.join(", ")));
        hub->remove("org.kde.krita", "deb");
        QCOMPARE(debs->calls, QStringList{"remove krita"});
    }

    // The owner's PC 2026-12-18: the apps RoninOS preinstalls (Firefox, Loupe...) were nowhere in
    // Library, so they could be neither kept knowingly nor removed. Installed ones get a row, named
    // and drawn from their launcher, and remove() takes them out with apt (through the helper).
    void library_lists_the_apps_roninos_preinstalls()
    {
        QTemporaryDir dir;
        auto write = [&](const QString &name, const QByteArray &data) {
            QDir().mkpath(QFileInfo(dir.filePath(name)).path());
            QFile f(dir.filePath(name));
            QVERIFY(f.open(QIODevice::WriteOnly));
            f.write(data);
        };
        write("removable-apps", "# preinstalled\nfirefox\nloupe\nroninhub\n");
        write("protected-packages", "roninhub\n");
        write("info/firefox.list", "/usr/lib/firefox\n/usr/share/applications/firefox.desktop\n");
        write("data/applications/firefox.desktop", "[Desktop Entry]\nType=Application\nName=Firefox\nExec=firefox %u\nIcon=firefox\n");
        write("data/icons/hicolor/scalable/apps/firefox.svg", "<svg xmlns=\"http://www.w3.org/2000/svg\"/>");
        qputenv("RONINHUB_REMOVABLE_APPS", QFile::encodeName(dir.filePath("removable-apps")));
        qputenv("RONINHUB_PROTECTED_PACKAGES", QFile::encodeName(dir.filePath("protected-packages")));
        qputenv("RONINHUB_DPKG_INFO", QFile::encodeName(dir.filePath("info")));
        const QByteArray dataDirs = qgetenv("XDG_DATA_DIRS");
        qputenv("XDG_DATA_DIRS", QFile::encodeName(dir.filePath("data")));
        const auto unset = qScopeGuard([dataDirs] {
            qunsetenv("RONINHUB_REMOVABLE_APPS");
            qunsetenv("RONINHUB_PROTECTED_PACKAGES");
            qunsetenv("RONINHUB_DPKG_INFO");
            qputenv("XDG_DATA_DIRS", dataDirs);
        });
        make();
        debs->installedList.insert("firefox", "146.0-1");
        debs->installedList.insert("roninhub", "0.5");   // on both lists: the protected one wins
        debs->installedList.insert("nautilus", "48.0");  // on neither
        hub->load();
        const auto rows = rowsOf(hub->library());
        QCOMPARE(rows.keys(), QStringList{"firefox"});   // loupe is not installed
        const auto ff = rows.value("firefox");
        QCOMPARE(ff.name, QStringLiteral("Firefox"));
        QCOMPARE(ff.icon, dir.filePath("data/icons/hicolor/scalable/apps/firefox.svg"));
        QCOMPARE(ff.kind, QStringLiteral("deb"));
        QCOMPARE(ff.version, QStringLiteral("146.0-1"));
        QCOMPARE(ff.detail, QStringLiteral(".deb · preinstalled"));
        QVERIFY(ff.removable);
        QVERIFY(hub->removable("firefox", "deb"));
        // the question says Firefox is the default browser
        QVERIFY2(hub->removeInfo("firefox", "deb").value("warning").toString().contains("default web browser"),
                 qPrintable(hub->removeInfo("firefox", "deb").value("warning").toString()));
        QVERIFY(hub->removeInfo("org.kde.krita", "deb").value("warning").toString().isEmpty());
        // another browser made the default (Chrome): nothing to warn about (review 20 Dec)
        commands = new FakeCommands;   // this test's own: the member may be an earlier test's, freed
        hub->setCommands(commands);
        commands->outputs["gio mime x-scheme-handler/https"] =
            QStringLiteral("Default application for \u201cx-scheme-handler/https\u201d: google-chrome.desktop\n"
                           "Registered applications:\n\tfirefox.desktop\n\tgoogle-chrome.desktop\n");
        QCOMPARE(hub->removeInfo("firefox", "deb").value("warning").toString(), QString());
        // Firefox the default, in any language gio speaks: the warning stays
        commands->outputs["gio mime x-scheme-handler/https"] =
            QStringLiteral("Aplicaci\u00f3n predeterminada para \u00abx-scheme-handler/https\u00bb: firefox.desktop\n");
        QVERIFY(hub->removeInfo("firefox", "deb").value("warning").toString().contains("default web browser"));
        hub->remove("roninhub", "deb");
        hub->remove("nautilus", "deb");
        QVERIFY2(debs->calls.isEmpty(), qPrintable(debs->calls.join(", ")));
        hub->remove("firefox", "deb");
        QCOMPARE(debs->calls, QStringList{"remove firefox"});
        debs->installedList.remove("firefox");
        finish(debs->jobs.last());
        QVERIFY(rowsOf(hub->library()).isEmpty());
    }

    // An installed app the store has no icon for (RoninOS's icons not in yet), or a .deb that brought
    // none RoninHub kept: its launcher's icon, as the desktop shows it.
    void an_installed_app_without_a_store_icon_shows_its_launchers()
    {
        QTemporaryDir dir;
        auto write = [&](const QString &name, const QByteArray &data) {
            QDir().mkpath(QFileInfo(dir.filePath(name)).path());
            QFile f(dir.filePath(name));
            QVERIFY(f.open(QIODevice::WriteOnly));
            f.write(data);
        };
        for (const char *p : {"krita", "from-file"}) {
            const QByteArray n(p);
            write("info/" + n + ".list", "/usr/share/applications/" + n + ".desktop\n");
            write("data/applications/" + n + ".desktop", "[Desktop Entry]\nType=Application\nName=N\nExec=x\nIcon=" + n + "\n");
            write("data/icons/hicolor/512x512/apps/" + n + ".png", "png");
        }
        qputenv("RONINHUB_DPKG_INFO", QFile::encodeName(dir.filePath("info")));
        const QByteArray dataDirs = qgetenv("XDG_DATA_DIRS");
        qputenv("XDG_DATA_DIRS", QFile::encodeName(dir.filePath("data")));
        const auto unset = qScopeGuard([dataDirs] {
            qunsetenv("RONINHUB_DPKG_INFO");
            qputenv("XDG_DATA_DIRS", dataDirs);
        });
        make();
        hub->load();
        QCOMPARE(hub->app("org.kde.krita").value("icon").toString(), QString());   // not installed, no icon
        debs->installedList.insert("krita", "5.2");
        debs->installedList.insert("from-file", "1");
        debs->fileList.insert("from-file", {});
        hub->load();
        const auto rows = rowsOf(hub->library());
        const QString png = dir.filePath("data/icons/hicolor/512x512/apps/%1.png");
        QCOMPARE(rows.value("org.kde.krita").icon, png.arg("krita"));
        QCOMPARE(hub->app("org.kde.krita").value("icon").toString(), png.arg("krita"));
        QCOMPARE(rows.value("from-file").icon, png.arg("from-file"));
    }

    // In a VM 2026-12-19: Papers showed as "Print Preview" and Disks as "Disk Image Mounter": both
    // packages install a hidden second launcher (NoDisplay=true), listed first by dpkg.
    void library_names_an_app_from_its_visible_launcher()
    {
        QTemporaryDir dir;
        auto write = [&](const QString &name, const QByteArray &data) {
            QDir().mkpath(QFileInfo(dir.filePath(name)).path());
            QFile f(dir.filePath(name));
            QVERIFY(f.open(QIODevice::WriteOnly));
            f.write(data);
        };
        write("removable-apps", "papers\n");
        write("protected-packages", "roninhub\n");
        write("info/papers.list", "/usr/share/applications/org.gnome.Papers.previewer.desktop\n/usr/share/applications/org.gnome.Papers.desktop\n");
        write("data/applications/org.gnome.Papers.previewer.desktop", "[Desktop Entry]\nType=Application\nName=Print Preview\nNoDisplay=true\nExec=papers-previewer\n");
        write("data/applications/org.gnome.Papers.desktop", "[Desktop Entry]\nType=Application\nName=Papers\nExec=papers %U\n");
        qputenv("RONINHUB_REMOVABLE_APPS", QFile::encodeName(dir.filePath("removable-apps")));
        qputenv("RONINHUB_PROTECTED_PACKAGES", QFile::encodeName(dir.filePath("protected-packages")));
        qputenv("RONINHUB_DPKG_INFO", QFile::encodeName(dir.filePath("info")));
        const QByteArray dataDirs = qgetenv("XDG_DATA_DIRS");
        qputenv("XDG_DATA_DIRS", QFile::encodeName(dir.filePath("data")));
        const auto unset = qScopeGuard([dataDirs] {
            qunsetenv("RONINHUB_REMOVABLE_APPS");
            qunsetenv("RONINHUB_PROTECTED_PACKAGES");
            qunsetenv("RONINHUB_DPKG_INFO");
            qputenv("XDG_DATA_DIRS", dataDirs);
        });
        make();
        debs->installedList.insert("papers", "48.3-1");
        hub->load();
        QCOMPARE(rowsOf(hub->library()).value("papers").name, QStringLiteral("Papers"));
    }

    // --- updates for apps installed from files ---
    QHash<QString, AppListModel::Row> rowsOf(AppListModel *m)
    {
        QHash<QString, AppListModel::Row> rows;
        for (const auto &r : m->rows())
            rows.insert(r.appId, r);
        return rows;
    }
    QHash<QString, AppListModel::Row> rowsByKey(AppListModel *m)
    {
        QHash<QString, AppListModel::Row> rows;
        for (const auto &r : m->rows())
            rows.insert(r.key, r);
        return rows;
    }
    void refreshUpdates()
    {
        QSignalSpy done(hub, &Hub::updatesRefreshed);
        hub->refreshUpdateList();
        QVERIFY(done.wait(5000));
    }
    // a check: the refresh (which works), then the list read
    void checkNow()
    {
        QSignalSpy done(hub, &Hub::updatesRefreshed);
        hub->checkUpdates();
        finish(debs->jobs.last());
        QTRY_VERIFY_WITH_TIMEOUT(done.size() > 0, 5000);
    }

    void external_deb_updates_have_their_own_rows()
    {
        debs->installedList = {{"steam-launcher", "1.0"}, {"app-dummy", "1.0"}};
        debs->fileList = {{"steam-launcher", {"/etc/apt/sources.list.d/steam-stable.list"}}};
        debs->upgradeList = {{"app-dummy", "1.0", "1.1", 10}, {"steam-launcher", "1.0", "1.1", 20}};
        hub->load();
        refreshUpdates();
        const auto rows = rowsOf(hub->updates());
        QCOMPARE(rows.value("app-dummy").kind, QStringLiteral("system"));
        QCOMPARE(rows.value("app-dummy").size, qint64(10));
        QVERIFY(rows.contains("steam-launcher"));
        QCOMPARE(rows.value("steam-launcher").detail, QStringLiteral("From its own source · installs at restart"));
        QCOMPARE(rows.value("steam-launcher").size, qint64(20));
        QCOMPARE(hub->updateSize(), qint64(30));
        QCOMPARE(hub->updatesBring(), QString());
        // what is new to the system is no update to choose: it is named, and its size counted
        debs->upgradeList << UpgradeInfo{"new-a", "", "1", 5} << UpgradeInfo{"new-b", "", "1", 5} << UpgradeInfo{"new-c", "", "1", 5} << UpgradeInfo{"new-d", "", "1", 5};
        refreshUpdates();
        QTRY_COMPARE(hub->updateSize(), qint64(50));
        QCOMPARE(hub->updateCount(), 2);
        QCOMPARE(hub->updatesBring(), QStringLiteral("These also bring what they need or recommend: new-a, new-b, new-c and 1 more."));
    }

    // Updates show in groups: "system" (the RoninOS batch and apps from their own apt sources, at restart)
    // and "apps" (Flatpak and AppImage, right away).
    void update_rows_say_their_group()
    {
        debs->installedList = {{"steam-launcher", "1.0"}, {"app-dummy", "1.0"}};
        debs->fileList = {{"steam-launcher", {"/etc/apt/sources.list.d/steam-stable.list"}}};
        debs->upgradeList = {{"app-dummy", "1.0", "1.1", 10}, {"steam-launcher", "1.0", "1.1", 20}};
        fp->updateList << InstalledFlatpak{"org.kde.krita", "app/org.kde.krita/x86_64/stable", "flathub", "5.3"};
        files->images = {{"Cool-App", "Cool App", "/h/Applications/Cool-App.AppImage", {}, "2.1", true}};
        files->updatable = {"Cool-App"};
        hub->load();
        refreshUpdates();
        const auto rows = rowsOf(hub->updates());
        QCOMPARE(rows.value("app-dummy").group, QStringLiteral("system"));
        QCOMPARE(rows.value("steam-launcher").group, QStringLiteral("system"));
        QCOMPARE(rows.value("Cool-App").group, QStringLiteral("apps"));
        QCOMPARE(rows.value("org.kde.krita").group, QStringLiteral("apps"));
        QCOMPARE(hub->updateRowsIn("system"), 2);
        QCOMPARE(hub->updateRowsIn("apps"), 2);
        QCOMPARE(hub->updateRowsIn("drivers"), 0);
    }

    // The Drivers card: one row per graphics card (spec 2026-12-10-roninhub-gpu-drivers).
    static QString rtx3080(const QString &driver)
    {
        return "01:00.0 VGA compatible controller [0300]: NVIDIA Corporation GA102 [GeForce RTX 3080] [10de:2206] (rev a1)\n"
               "\tKernel driver in use: " + driver + "\n";
    }
    FakeMachine *machine(const QString &lspci, bool secureBoot = false)
    {
        auto *m = new FakeMachine;
        m->lspciText = lspci;
        m->secureBoot = secureBoot;
        hub->setMachine(m);
        return m;
    }
    QVariantMap driverRow(int i = 0) { return hub->drivers().value(i).toMap(); }

    QStringList discoverIds()
    {
        QStringList ids;
        ids << hub->featured();
        for (const auto &r : hub->discover()->rows())
            ids << r.appId;
        return ids;
    }
    void withNvidiaApp()
    {
        delete hub;
        fp = new FakeFlatpak;
        debs = new FakeDebs;
        hub = new Hub(fp, debs, [](Catalog &c) {
            return c.load({FIXTURES "/catalog/flatpak"}, {FIXTURES "/catalog/roninos", FIXTURES "/catalog/nvidia"});
        });
    }
    // NVIDIA's own apps are of no use without an NVIDIA card: Discover leaves them out then.
    void nvidia_apps_show_only_with_an_nvidia_card()
    {
        withNvidiaApp();
        machine("00:02.0 VGA compatible controller [0300]: Intel Corporation UHD Graphics 630 [8086:3e92]\n\tKernel driver in use: i915\n");
        hub->load();
        QVERIFY(discoverIds().contains("org.blender.Blender"));
        QVERIFY(!discoverIds().contains("nvidia-settings"));
        withNvidiaApp();
        machine(rtx3080("nvidia"));
        hub->load();
        QVERIFY(discoverIds().contains("nvidia-settings"));
    }
    // The owner's PC 2026-12-18: the card said "Recommended" but neither which driver ran (nouveau)
    // nor which one Install puts in.
    void drivers_recommend_the_nvidia_driver()
    {
        debs->candidates["roninos-nvidia"] = "620.70.10+4";
        machine(rtx3080("nouveau"));
        hub->load();
        QCOMPARE(hub->drivers().size(), 1);
        QCOMPARE(driverRow().value("state").toString(), QStringLiteral("install"));
        QCOMPARE(driverRow().value("title").toString(), QStringLiteral("NVIDIA driver"));
        QCOMPARE(driverRow().value("detail").toString(), QStringLiteral("For your GeForce RTX 3080 · better games and video"));
        QVERIFY(driverRow().value("recommended").toBool());
        QCOMPARE(driverRow().value("inUse").toString(), QStringLiteral("nouveau (open source, basic)"));
        QCOMPARE(driverRow().value("willInstall").toString(), QStringLiteral("NVIDIA 620.70.10 (open kernel modules)"));
    }
    void the_older_driver_says_its_version_and_modules()
    {
        debs->candidates["roninos-nvidia-legacy"] = "580.196.11+2";
        machine("01:00.0 VGA compatible controller [0300]: NVIDIA Corporation GP106 [GeForce GTX 1060 6GB] [10de:1c03] (rev a1)\n"
                "\tKernel driver in use: nouveau\n");
        hub->load();
        QCOMPARE(driverRow().value("state").toString(), QStringLiteral("install"));
        QCOMPARE(driverRow().value("inUse").toString(), QStringLiteral("nouveau (open source, basic)"));
        QCOMPARE(driverRow().value("willInstall").toString(), QStringLiteral("NVIDIA 580.196.11 (proprietary kernel modules)"));
    }
    // Once the NVIDIA driver runs, the card names its version and offers nothing to install.
    void the_nvidia_driver_in_use_says_its_version()
    {
        machine(rtx3080("nvidia"))->nvidia = "620.70.10";
        hub->load();
        QCOMPARE(driverRow().value("state").toString(), QStringLiteral("in-use"));
        QCOMPARE(driverRow().value("inUse").toString(), QStringLiteral("NVIDIA 620.70.10"));
        QCOMPARE(driverRow().value("willInstall").toString(), QString());
        // installed, waiting for the restart: what runs now, nothing more to install
        debs->installedList.insert("roninos-nvidia", "620.70.10+4");
        machine(rtx3080("nouveau"))->newThisBoot.insert("roninos-nvidia");
        hub->load();
        QCOMPARE(driverRow().value("state").toString(), QStringLiteral("restart"));
        QCOMPARE(driverRow().value("inUse").toString(), QStringLiteral("nouveau (open source, basic)"));
        QCOMPARE(driverRow().value("willInstall").toString(), QString());
    }
    // The owner's PC 2026-12-19: the card said "In use: NVIDIA 620.70.10" but not which modules, and
    // offered no other driver. A Turing, Ampere or Ada card runs either branch.
    static QVariantMap choice(const QVariantMap &row, const QString &key)
    {
        for (const QVariant &c : row.value("choices").toList())
            if (c.toMap().value("key").toString() == key)
                return c.toMap();
        return {};
    }
    void the_driver_in_use_names_its_modules_and_the_other_branch_is_offered()
    {
        debs->candidates["roninos-nvidia"] = "620.70.10+5";
        debs->candidates["roninos-nvidia-legacy"] = "580.196.11+5";
        debs->installedList.insert("roninos-nvidia", "620.70.10+5");
        machine(rtx3080("nvidia"))->nvidia = "620.70.10";
        hub->load();
        QCOMPARE(driverRow().value("state").toString(), QStringLiteral("in-use"));
        QCOMPARE(driverRow().value("inUse").toString(), QStringLiteral("NVIDIA 620.70.10 (open kernel modules)"));
        QCOMPARE(driverRow().value("choices").toList().size(), 2);
        const QVariantMap open = choice(driverRow(), "nvidia"), closed = choice(driverRow(), "nvidia-legacy");
        QCOMPARE(open.value("label").toString(), QStringLiteral("NVIDIA 620.70.10 (open kernel modules)"));
        QVERIFY(open.value("current").toBool());
        QVERIFY(open.value("recommended").toBool());
        QCOMPARE(closed.value("label").toString(), QStringLiteral("NVIDIA 580.196.11 (proprietary kernel modules)"));
        QVERIFY(!closed.value("current").toBool());
        QVERIFY(!closed.value("recommended").toBool());
        QVERIFY(!closed.value("detail").toString().isEmpty());
        hub->switchDriver(0, "nvidia-legacy");
        QVERIFY2(debs->calls.contains("driver nvidia-legacy"), qPrintable(debs->calls.join(", ")));
    }
    void a_switched_driver_asks_for_a_restart_until_it_runs()
    {
        debs->candidates["roninos-nvidia"] = "620.70.10+5";
        debs->candidates["roninos-nvidia-legacy"] = "580.196.11+5";
        debs->installedList.insert("roninos-nvidia-legacy", "580.196.11+5");
        machine(rtx3080("nvidia"))->nvidia = "620.70.10";   // 620 still loaded
        hub->load();
        QCOMPARE(driverRow().value("state").toString(), QStringLiteral("restart"));
        QCOMPARE(driverRow().value("detail").toString(), QStringLiteral("Restart your PC to finish switching drivers"));
        QVERIFY(choice(driverRow(), "nvidia-legacy").value("current").toBool());
        // after the restart: 580 runs, with its modules named, and 620 is offered back
        machine(rtx3080("nvidia"))->nvidia = "580.196.11";
        hub->load();
        QCOMPARE(driverRow().value("state").toString(), QStringLiteral("in-use"));
        QCOMPARE(driverRow().value("inUse").toString(), QStringLiteral("NVIDIA 580.196.11 (proprietary kernel modules)"));
        QVERIFY(!choice(driverRow(), "nvidia").value("current").toBool());
        QVERIFY(choice(driverRow(), "nvidia").value("recommended").toBool());
    }
    void only_the_driver_a_card_can_run_is_offered()
    {
        debs->candidates["roninos-nvidia"] = "620.70.10+5";
        debs->candidates["roninos-nvidia-legacy"] = "580.196.11+5";
        // Blackwell runs only the open modules (choices show once a branch is in)
        debs->installedList.insert("roninos-nvidia", "620.70.10+5");
        machine("01:00.0 VGA compatible controller [0300]: NVIDIA Corporation GB202 [GeForce RTX 5090] [10de:2b85] (rev a1)\n"
                "\tKernel driver in use: nouveau\n");
        hub->load();
        QVERIFY(choice(driverRow(), "nvidia-legacy").isEmpty());
        hub->switchDriver(0, "nvidia-legacy");
        QVERIFY(!debs->calls.contains("driver nvidia-legacy"));
        // a Pascal card runs only 580
        debs->installedList.remove("roninos-nvidia");
        debs->installedList.insert("roninos-nvidia-legacy", "580.196.11+5");
        machine("01:00.0 VGA compatible controller [0300]: NVIDIA Corporation GP106 [GeForce GTX 1060 6GB] [10de:1c03] (rev a1)\n"
                "\tKernel driver in use: nouveau\n");
        hub->load();
        QVERIFY(choice(driverRow(), "nvidia").isEmpty());
        hub->switchDriver(0, "nvidia");
        QVERIFY(!debs->calls.contains("driver nvidia"));
    }
    // The owner 2026-12-19: Open showed nothing while the app started. The app opening says so until
    // its window takes the focus from RoninHub, or for 10 s at most.
    // audit 19 Dec: Open read the launcher with QSettings, which takes an Exec line with quotes or
    // commas apart, and split it itself: such an app never opened, silently. GLib's launcher reads
    // it as the desktop entry rules say (field codes, quoting, Terminal=true).
    void open_starts_a_deb_app_through_its_launcher_with_gio()
    {
        QTemporaryDir dir;
        auto write = [&](const QString &name, const QByteArray &data) {
            QDir().mkpath(QFileInfo(dir.filePath(name)).path());
            QFile f(dir.filePath(name));
            QVERIFY(f.open(QIODevice::WriteOnly));
            f.write(data);
        };
        write("info/tool.list", "/usr/share/applications/tool.desktop\n");
        write("data/applications/tool.desktop", "[Desktop Entry]\nType=Application\nName=Tool\nExec=sh -c \"echo a, b\" %U\n");
        qputenv("RONINHUB_DPKG_INFO", QFile::encodeName(dir.filePath("info")));
        const QByteArray dataDirs = qgetenv("XDG_DATA_DIRS");
        qputenv("XDG_DATA_DIRS", QFile::encodeName(dir.filePath("data")));
        const auto unset = qScopeGuard([dataDirs] {
            qunsetenv("RONINHUB_DPKG_INFO");
            qputenv("XDG_DATA_DIRS", dataDirs);
        });
        wireRestart();
        hub->load();
        QVERIFY(hub->open("tool", "deb"));
        QVERIFY2(commands->calls.contains("gio launch " + dir.filePath("data/applications/tool.desktop")), qPrintable(commands->calls.join(", ")));
        QCOMPARE(hub->opening(), QStringLiteral("tool"));
        // gio could not start it: no "Opening"
        hub->setWindowActive(false);   // its window came
        hub->setWindowActive(true);
        commands->exitCode = 1;
        QVERIFY(!hub->open("tool", "deb"));
        QCOMPARE(hub->opening(), QString());
    }
    // review 20 Dec: Open waited for gio on the window's own thread, for up to 5 s with a slow app
    // (D-Bus activated) or a slow session bus: RoninHub froze. Started now without waiting.
    void a_command_started_does_not_hold_the_window()
    {
        ProcessCommands commands;
        int code = -2;
        QElapsedTimer t;
        t.start();
        commands.start("sh", {"-c", "sleep 1; exit 3"}, [&code](int c) { code = c; });
        QVERIFY2(t.elapsed() < 500, qPrintable(QString::number(t.elapsed())));
        QCOMPARE(code, -2);
        QTRY_COMPARE_WITH_TIMEOUT(code, 3, 5000);
        code = -2;
        commands.start("/nonexistent/program", {}, [&code](int c) { code = c; });
        QTRY_COMPARE_WITH_TIMEOUT(code, -1, 5000);
    }
    // audit 20 Dec: an app opened from RoninHub shared its session and process group: closing RoninHub
    // from a terminal (Ctrl+C) closed the app too. What start() runs gets a session of its own.
    void a_command_started_runs_in_a_session_of_its_own()
    {
        QTemporaryDir dir;
        const QString out = dir.filePath("sid");
        ProcessCommands commands;
        int code = -2;
        commands.start("sh", {"-c", "cut -d' ' -f6 /proc/$$/stat > \"$0\"", out}, [&code](int c) { code = c; });
        QTRY_COMPARE_WITH_TIMEOUT(code, 0, 5000);
        QFile f(out);
        QVERIFY(f.open(QIODevice::ReadOnly));
        const QString sid = QString::fromLatin1(f.readAll()).trimmed();
        QVERIFY(!sid.isEmpty());
        QVERIFY2(sid != QString::number(getsid(0)), qPrintable(sid));
    }
    // gio launch leaves the app it starts with gio's output: a pipe RoninHub closed once gio was done,
    // so an app that wrote a line died of SIGPIPE (seen in a VM, 19 Dec). Output nobody reads goes nowhere.
    void a_program_a_command_starts_outlives_the_command()
    {
        QTemporaryDir dir;
        const QString done = dir.filePath("done");
        ProcessCommands commands;
        QCOMPARE(commands.run("sh", {"-c", "(sleep 0.3; echo talk; echo talk >&2; touch \"$0\") &", done}), 0);
        QTRY_VERIFY_WITH_TIMEOUT(QFile::exists(done), 3000);
        // what a caller reads is still read
        QString out;
        QCOMPARE(commands.run("sh", {"-c", "echo hello"}, &out), 0);
        QCOMPARE(out.trimmed(), QStringLiteral("hello"));
    }
    void open_says_the_app_is_opening_until_its_window_comes()
    {
        files->images << InstalledAppImage{"tool", "Tool", "/bin/true", {}, {}, false};
        hub->load();
        QSignalSpy changed(hub, &Hub::openingChanged);
        QVERIFY(hub->open("tool", "appimage"));
        QCOMPARE(hub->opening(), QStringLiteral("tool"));
        QVERIFY(changed.count() >= 1);
        hub->setWindowActive(false);   // the app's window came and took the focus
        QCOMPARE(hub->opening(), QString());
        // an app that never shows a window: the sign goes after 10 s
        hub->setWindowActive(true);
        QVERIFY(hub->open("tool", "appimage"));
        QCOMPARE(hub->opening(), QStringLiteral("tool"));
        QTRY_COMPARE_WITH_TIMEOUT(hub->opening(), QString(), 11000);
        // a launch that fails shows nothing
        QVERIFY(!hub->open("missing", "appimage"));
        QCOMPARE(hub->opening(), QString());
    }
    void drivers_ask_to_turn_off_secure_boot_first()
    {
        machine(rtx3080("nouveau"), true);
        hub->load();
        QCOMPARE(driverRow().value("state").toString(), QStringLiteral("secure-boot"));
        QCOMPARE(driverRow().value("detail").toString(), QStringLiteral("Turn off Secure Boot in your PC's settings to use it"));
        hub->installDriver(0);
        QVERIFY(!debs->calls.contains("driver nvidia"));
    }
    void installing_the_driver_asks_for_a_restart()
    {
        machine(rtx3080("nouveau"));
        hub->load();
        hub->installDriver(0);
        QVERIFY(debs->calls.contains("driver nvidia"));
        QCOMPARE(driverRow().value("status").toString(), QStringLiteral("running"));
        debs->installedList.insert("roninos-nvidia", "1");
        finish(debs->jobs.last());
        QTRY_COMPARE(driverRow().value("state").toString(), QStringLiteral("restart"));
        QCOMPARE(driverRow().value("detail").toString(), QStringLiteral("Restart your PC to finish installing it"));
        // restarted, and the card still runs on the basic driver: never "restart" again for ever
        // (audit 19 Dec); it can be installed again
        hub->setRestartState(restartFile(), QStringLiteral("a-later-boot"));
        hub->load();
        QCOMPARE(driverRow().value("state").toString(), QStringLiteral("install"));
        QCOMPARE(driverRow().value("detail").toString(), QStringLiteral("It's installed but didn't start. Install it again, then restart."));
        QVERIFY(driverRow().value("failed").toBool());
    }
    // review 20 Dec: a driver that didn't start is put in again as it is, the branch that is
    // installed (580 here, on a card that runs either), never swapped for the other one
    void a_driver_that_did_not_start_is_put_in_again_as_it_is()
    {
        debs->candidates["roninos-nvidia"] = "620.70.10+5";
        debs->candidates["roninos-nvidia-legacy"] = "580.196.11+5";
        debs->installedList.insert("roninos-nvidia-legacy", "580.196.11+5");
        machine(rtx3080("nouveau"));
        hub->load();
        QCOMPARE(driverRow().value("state").toString(), QStringLiteral("install"));
        QCOMPARE(driverRow().value("detail").toString(), QStringLiteral("It's installed but didn't start. Install it again, then restart."));
        QCOMPARE(driverRow().value("willInstall").toString(), QStringLiteral("NVIDIA 580.196.11 (proprietary kernel modules)"));
        hub->installDriver(0);
        QVERIFY2(debs->calls.contains("driver nvidia-legacy"), qPrintable(debs->calls.join(", ")));
        QVERIFY(!debs->calls.contains("driver nvidia"));
    }
    // review 20 Dec: a restart asked for by something else (an app's update) is not the driver's
    void a_restart_for_something_else_is_not_the_drivers()
    {
        {
            QFile f(restartFile());   // as RoninHub left it this boot, after an app's update
            QVERIFY(f.open(QIODevice::WriteOnly));
            f.write("boot-1\nRestart your PC to finish installing Firefox\n");
        }
        wireRestart();
        QCOMPARE(hub->restartReason(), QStringLiteral("Restart your PC to finish installing Firefox"));
        debs->installedList.insert("roninos-nvidia", "1");
        machine(rtx3080("nouveau"));
        hub->load();
        QCOMPARE(driverRow().value("detail").toString(), QStringLiteral("It's installed but didn't start. Install it again, then restart."));
    }
    // review 20 Dec: on the basic driver with none installed, Install is the one way in: no Switch
    // beside it doing the same
    void a_card_with_no_driver_installed_offers_install_alone()
    {
        debs->candidates["roninos-nvidia"] = "620.70.10+5";
        debs->candidates["roninos-nvidia-legacy"] = "580.196.11+5";
        machine(rtx3080("nouveau"));
        hub->load();
        QCOMPARE(driverRow().value("state").toString(), QStringLiteral("install"));
        QVERIFY(driverRow().value("choices").toList().isEmpty());
    }
    // review 20 Dec: a switch to 580 that failed and could not put 620 back leaves neither installed:
    // 620's module still runs until the restart, but nothing shows it as installed, and it is a failure
    void a_failed_switch_shows_no_driver_as_installed()
    {
        debs->candidates["roninos-nvidia"] = "620.70.10+5";
        debs->candidates["roninos-nvidia-legacy"] = "580.196.11+5";
        debs->installedList.insert("roninos-nvidia", "620.70.10+5");
        machine(rtx3080("nvidia"))->nvidia = "620.70.10";
        hub->load();
        hub->switchDriver(0, "nvidia-legacy");
        debs->installedList.remove("roninos-nvidia");
        finish(debs->jobs.last(), false, "Couldn't install the NVIDIA driver.");
        QTRY_COMPARE(driverRow().value("failed").toBool(), true);
        QCOMPARE(driverRow().value("state").toString(), QStringLiteral("install"));
        QCOMPARE(driverRow().value("detail").toString(), QStringLiteral("Couldn't install it. Try again."));
        for (const QVariant &c : driverRow().value("choices").toList())
            QVERIFY(!c.toMap().value("current").toBool());
    }
    // review 20 Dec: an old 620 failure does not mark 580 working fine as failed
    void a_working_driver_clears_the_other_branchs_old_failure()
    {
        const QString failedFile = stateDir.path() + "/driver-failed-other";
        QFile f(failedFile);
        QVERIFY(f.open(QIODevice::WriteOnly));
        f.write("roninos-nvidia\n");
        f.close();
        hub->setDriverFailedFile(failedFile);
        debs->candidates["roninos-nvidia"] = "620.70.10+5";
        debs->candidates["roninos-nvidia-legacy"] = "580.196.11+5";
        debs->installedList.insert("roninos-nvidia-legacy", "580.196.11+5");
        machine(rtx3080("nvidia"))->nvidia = "580.196.11";
        hub->load();
        QCOMPARE(driverRow().value("state").toString(), QStringLiteral("in-use"));
        QCOMPARE(driverRow().value("failed").toBool(), false);
    }
    // The restart notice (spec 2026-12-11-roninhub-desktop-settings).
    void staged_system_update_asks_for_a_restart()
    {
        QFile::remove(restartFile());
        wireRestart();
        debs->upgradeList << UpgradeInfo{"base-files", "13.8", "13.9", 70000};
        hub->load();
        hub->checkUpdates();
        finish(debs->jobs.last());
        QTRY_COMPARE(hub->updateCount(), 1);
        hub->updateAll();
        finish(fp->jobs.last());
        QCOMPARE(debs->calls.last(), QStringLiteral("download"));
        debs->stagedFlag = true;
        finish(debs->jobs.last());
        QTRY_COMPARE(notifier->titles.size(), 1);
        QVERIFY(notifier->titles.first().startsWith("Restart your PC"));
        QCOMPARE(hub->restartReason(), QStringLiteral("Restart your PC to finish updating RoninOS"));
    }
    // Every restart notice also asks in the app, with Restart now and Later.
    void restart_notice_asks_in_the_app()
    {
        QFile::remove(restartFile());
        wireRestart();
        QSignalSpy asked(hub, SIGNAL(restartAsked(QString)));
        debs->upgradeList << UpgradeInfo{"base-files", "13.8", "13.9", 70000};
        hub->load();
        hub->checkUpdates();
        finish(debs->jobs.last());
        QTRY_COMPARE(hub->updateCount(), 1);
        hub->updateAll();
        finish(fp->jobs.last());
        debs->stagedFlag = true;
        finish(debs->jobs.last());
        QTRY_COMPARE(asked.size(), 1);
        QCOMPARE(asked.first().first().toString(), QStringLiteral("Restart your PC to finish updating RoninOS"));
    }
    // The notice keeps its title short enough for the popup: why goes in the text.
    void the_restart_notice_says_why_in_its_text()
    {
        QFile::remove(restartFile());
        wireRestart();
        debs->upgradeList << UpgradeInfo{"base-files", "13.8", "13.9", 70000};
        hub->load();
        hub->checkUpdates();
        finish(debs->jobs.last());
        QTRY_COMPARE(hub->updateCount(), 1);
        hub->updateAll();
        finish(fp->jobs.last());
        debs->stagedFlag = true;
        finish(debs->jobs.last());
        QTRY_VERIFY(notifier->titles.contains(QStringLiteral("Restart your PC")));
        QCOMPARE(notifier->titles.last(), QStringLiteral("Restart your PC"));
        QCOMPARE(notifier->bodies.last(), QStringLiteral("To finish updating RoninOS. Save your work first."));
        QCOMPARE(notifier->labels.last(), QStringLiteral("Restart now"));
    }
    // The update check stays while its notice can still be clicked: a notice just sent counts,
    // before the notification server has answered.
    // The background check runs as a systemd service that kills what it leaves behind when it
    // ends: the RoninHub a click opens must go in a scope of its own.
    void a_page_opened_from_the_check_outlives_it()
    {
        QCOMPARE(pageLaunchCommand(QStringLiteral("updates"), true),
                 (QStringList{"systemd-run", "--user", "--scope", "--quiet", "--collect", "roninhub", "--page", "updates"}));
        QCOMPARE(pageLaunchCommand(QStringLiteral("library"), false), (QStringList{"roninhub", "--page", "library"}));
    }

    void a_notice_just_sent_keeps_the_check_waiting()
    {
        DesktopNotifier n;
        QSignalSpy settled(&n, &DesktopNotifier::settled);
        n.notify(QStringLiteral("Updates available"), QStringLiteral("Blender"), QStringLiteral("Open Updates"), [] {});
        QVERIFY(n.waiting());
        // no notification server in the tests: the call fails, and then nothing is waiting
        QVERIFY(settled.wait(10000));
        QVERIFY(!n.waiting());
    }
    // A notice's text may hold names from outside (an app's own name). A server that reads markup in
    // the body gets them escaped; one that doesn't gets them as they are (audit 2026-12-15).
    void a_notice_body_never_carries_markup()
    {
        const QString body = QStringLiteral("<b>Evil</b> & <img src=\"https://x.example/a.png\">");
        QCOMPARE(DesktopNotifier::bodyText(body, {QStringLiteral("actions"), QStringLiteral("body-markup")}),
                 QStringLiteral("&lt;b&gt;Evil&lt;/b&gt; &amp; &lt;img src=&quot;https://x.example/a.png&quot;&gt;"));
        QCOMPARE(DesktopNotifier::bodyText(body, {QStringLiteral("actions")}), body);
    }
    void notification_has_restart_now_and_later()
    {
        QCOMPARE(DesktopNotifier::actions(QStringLiteral("Restart now")),
                 (QStringList{"restart", "Restart now", "later", "Later"}));
    }
    // audit of main 16d13ae: the helper turns a driver install away while DKMS is set to build
    // nothing; that is no failed install ("Try again" would be turned away again): the row stays as
    // it was and RoninHub shows the helper's reason
    void a_driver_install_turned_away_for_dkms_is_no_failed_install()
    {
        QFile::remove(restartFile());
        wireRestart();
        machine(rtx3080("nouveau"));
        hub->load();
        hub->installDriver(0);
        const QString why = QStringLiteral("DKMS is set not to build drivers by itself (/etc/dkms/no-autoinstall), so the NVIDIA "
                                           "driver wouldn't work. Remove that file to install it.");
        finish(debs->jobs.last(), false, why, QStringLiteral("DkmsAutoinstallOff"));
        QTRY_COMPARE(hub->message(), why);
        QCOMPARE(driverRow().value("state").toString(), QStringLiteral("install"));
        QCOMPARE(driverRow().value("failed").toBool(), false);
        QCOMPARE(driverRow().value("detail").toString(), QStringLiteral("For your GeForce RTX 3080 · better games and video"));
        QCOMPARE(hub->restartReason(), QString());
    }
    // audit 2026-12-15 (fifth): a driver install that failed left its packages in, and the row said
    // "restart" with no button. A failed install says so and can be tried again.
    void a_driver_that_failed_can_be_installed_again()
    {
        QFile::remove(restartFile());
        wireRestart();
        machine(rtx3080("nouveau"));
        hub->load();
        hub->installDriver(0);
        debs->installedList.insert("roninos-nvidia", "1");   // what the helper couldn't take out again
        finish(debs->jobs.last(), false, "The NVIDIA driver couldn't be built for this system's kernel.");
        QTRY_COMPARE(driverRow().value("state").toString(), QStringLiteral("install"));
        QCOMPARE(driverRow().value("failed").toBool(), true);
        QCOMPARE(driverRow().value("detail").toString(), QStringLiteral("Couldn't install it. Try again."));
        QCOMPARE(hub->restartReason(), QString());
        const int jobs = debs->jobs.size();
        hub->installDriver(0);
        QCOMPARE(debs->jobs.size(), jobs + 1);
        finish(debs->jobs.last());
        QTRY_COMPARE(driverRow().value("state").toString(), QStringLiteral("restart"));
        QCOMPARE(driverRow().value("failed").toBool(), false);
    }
    // audit 2026-12-16 (sixth): a driver that failed and couldn't be taken out again keeps its
    // "Try again" after RoninHub is closed and opened again; a later install that works clears it.
    // second audit of main 2026-12-16: the mark is the system's, kept by the helper (root) in
    // /var/lib/roninhub/driver-failed: RoninHub only reads it, so another user who opens RoninHub
    // sees the same "Try again", never "Restart your PC to finish installing it".
    void a_failed_driver_still_offers_try_again_after_reopening()
    {
        const QString failedFile = stateDir.path() + "/driver-failed";
        QFile::remove(failedFile);
        QFile::remove(restartFile());
        wireRestart();
        hub->setDriverFailedFile(failedFile);
        machine(rtx3080("nouveau"));
        hub->load();
        hub->installDriver(0);
        finish(debs->jobs.last(), false, "The NVIDIA driver couldn't be built for this system's kernel, and RoninHub couldn't take it out again.");
        QTRY_COMPARE(driverRow().value("failed").toBool(), true);
        QVERIFY(!QFile::exists(failedFile));   // RoninHub writes nothing there: the helper does
        {
            QFile f(failedFile);   // as the helper leaves it
            QVERIFY(f.open(QIODevice::WriteOnly));
            f.write("roninos-nvidia\n");
        }
        // closed and opened again, or opened by another user: the package the helper couldn't take
        // out is still there
        make();
        wireRestart();
        hub->setDriverFailedFile(failedFile);
        machine(rtx3080("nouveau"));
        debs->installedList.insert("roninos-nvidia", "1");
        hub->load();
        QTRY_COMPARE(driverRow().value("state").toString(), QStringLiteral("install"));
        QCOMPARE(driverRow().value("failed").toBool(), true);
        QCOMPARE(driverRow().value("detail").toString(), QStringLiteral("Couldn't install it. Try again."));
        hub->installDriver(0);
        QFile::remove(failedFile);   // as the helper does once an install works, before it says so
        finish(debs->jobs.last());
        QTRY_COMPARE(driverRow().value("state").toString(), QStringLiteral("restart"));
        // and once it worked, it stays worked
        make();
        wireRestart();
        hub->setDriverFailedFile(failedFile);
        machine(rtx3080("nouveau"));
        hub->load();
        QCOMPARE(driverRow().value("failed").toBool(), false);
    }
    // audit of main 16d13ae: another user's RoninHub, open, kept "Try again" after this user's
    // install worked, because it only added the helper's marks and never took one away
    void a_mark_the_helper_takes_away_goes_from_every_open_roninhub()
    {
        const QString failedFile = stateDir.path() + "/driver-failed";
        {
            QFile f(failedFile);
            QVERIFY(f.open(QIODevice::WriteOnly | QIODevice::Truncate));
            f.write("roninos-nvidia\n");
        }
        QFile::remove(restartFile());
        wireRestart();
        hub->setDriverFailedFile(failedFile);
        machine(rtx3080("nouveau"))->newThisBoot.insert("roninos-nvidia");   // the other user's install, this boot
        debs->installedList.insert("roninos-nvidia", "1");
        hub->load();
        QCOMPARE(driverRow().value("failed").toBool(), true);
        QCOMPARE(driverRow().value("detail").toString(), QStringLiteral("Couldn't install it. Try again."));
        // the other user's install worked: the helper took the mark away
        QFile::remove(failedFile);
        hub->load();
        QCOMPARE(driverRow().value("failed").toBool(), false);
        QCOMPARE(driverRow().value("state").toString(), QStringLiteral("restart"));
    }
    // review of audit 2026-12-16 (sixth): the driver installed some other way and in use: the kept
    // failure goes, and nothing warns any more.
    void a_kept_driver_failure_goes_once_the_driver_is_installed_and_in_use()
    {
        const QString failedFile = stateDir.path() + "/driver-failed";
        QFile f(failedFile);
        QVERIFY(f.open(QIODevice::WriteOnly));
        f.write("roninos-nvidia\n");
        f.close();
        wireRestart();
        hub->setDriverFailedFile(failedFile);
        machine(rtx3080("nvidia"));
        debs->installedList.insert("roninos-nvidia", "1");
        hub->load();
        QCOMPARE(driverRow().value("state").toString(), QStringLiteral("in-use"));
        QCOMPARE(driverRow().value("failed").toBool(), false);
        QVERIFY(QFile::exists(failedFile));   // the helper's file: RoninHub only reads it
    }
    // independent audit of main 2026-12-16: with Secure Boot on, the driver's module can't load, so
    // neither "Try again" (it would install a module that doesn't load) nor "Restart your PC to
    // finish" (forever): Secure Boot is said first.
    void secure_boot_comes_before_a_failed_or_half_installed_driver()
    {
        const QString failedFile = stateDir.path() + "/driver-failed-sb";
        {
            QFile f(failedFile);
            QVERIFY(f.open(QIODevice::WriteOnly));
            f.write("roninos-nvidia\n");
        }
        hub->setDriverFailedFile(failedFile);
        machine(rtx3080("nouveau"), true);
        hub->load();
        QCOMPARE(driverRow().value("state").toString(), QStringLiteral("secure-boot"));
        make();
        machine(rtx3080("nouveau"), true);
        debs->installedList.insert("roninos-nvidia", "1");
        hub->load();
        QCOMPARE(driverRow().value("state").toString(), QStringLiteral("secure-boot"));
        hub->installDriver(0);   // nothing to install from that state
        QVERIFY(!debs->calls.contains("driver nvidia"));
    }
    void driver_install_asks_for_a_restart()
    {
        QFile::remove(restartFile());
        wireRestart();
        machine(rtx3080("nouveau"));
        hub->load();
        hub->installDriver(0);
        finish(debs->jobs.last());
        QTRY_COMPARE(hub->restartReason(), QStringLiteral("Restart your PC to finish installing the NVIDIA driver"));
        QCOMPARE(notifier->titles.size(), 1);
    }
    // second review 20 Dec: a later restart for something else (a staged update) took the reason's
    // place, and the driver just put in showed as one that didn't start
    void a_driver_put_in_this_session_waits_for_the_restart_whatever_asks_for_it_next()
    {
        QFile::remove(restartFile());
        wireRestart();
        machine(rtx3080("nouveau"));
        hub->load();
        hub->installDriver(0);
        debs->installedList.insert("roninos-nvidia", "620.70.10+5");
        finish(debs->jobs.last());
        QTRY_COMPARE(hub->restartReason(), QStringLiteral("Restart your PC to finish installing the NVIDIA driver"));
        {
            QFile f(restartFile());   // the reason a staged update then left, as RoninHub writes it
            QVERIFY(f.open(QIODevice::WriteOnly | QIODevice::Truncate));
            f.write("boot-1\nRestart your PC to finish updating RoninOS\n");
        }
        hub->setRestartState(restartFile(), "boot-1");
        QCOMPARE(hub->restartReason(), QStringLiteral("Restart your PC to finish updating RoninOS"));
        QVERIFY2(!driverRow().value("detail").toString().contains("didn't start"), qPrintable(driverRow().value("detail").toString()));
        QVERIFY(!driverRow().value("failed").toBool());
    }
    // second review 20 Dec: Install goes to the branch already in only when apt still has it
    void install_goes_to_a_branch_apt_still_has()
    {
        debs->candidates["roninos-nvidia"] = "620.70.10+5";   // 580 is in, and gone from apt
        debs->candidates.remove("roninos-nvidia-legacy");
        debs->installedList.insert("roninos-nvidia-legacy", "580.196.11+5");
        machine(rtx3080("nouveau"));
        hub->load();
        hub->installDriver(0);
        QVERIFY2(debs->calls.contains("driver nvidia"), qPrintable(debs->calls.join(", ")));
    }
    void deb_install_asks_only_when_reboot_required_exists()
    {
        QFile::remove(restartFile());
        QFile::remove(rebootRequired());
        wireRestart();
        hub->load();
        hub->install("org.blender.Blender", "deb");
        finish(debs->jobs.last());
        QVERIFY(notifier->titles.isEmpty());
        QCOMPARE(hub->restartReason(), QString());
        QFile f(rebootRequired());
        QVERIFY(f.open(QIODevice::WriteOnly));
        f.close();
        hub->install("org.blender.Blender", "deb");
        finish(debs->jobs.last());
        QTRY_COMPARE(hub->restartReason(), QStringLiteral("Restart your PC to finish installing Blender"));
    }
    void failed_job_never_asks_for_a_restart()
    {
        QFile::remove(restartFile());
        wireRestart();
        machine(rtx3080("nouveau"));
        hub->load();
        hub->installDriver(0);
        finish(debs->jobs.last(), false, "No network");
        QFile f(rebootRequired());
        QVERIFY(f.open(QIODevice::WriteOnly));
        f.close();
        hub->install("org.blender.Blender", "deb");
        finish(debs->jobs.last(), false, "No network");
        QVERIFY(notifier->titles.isEmpty());
        QCOMPARE(hub->restartReason(), QString());
        QFile::remove(rebootRequired());
    }
    void restart_needed_survives_closing_roninhub()
    {
        QFile::remove(restartFile());
        wireRestart("boot-7");
        machine(rtx3080("nouveau"));
        hub->load();
        hub->installDriver(0);
        finish(debs->jobs.last());
        QTRY_VERIFY(!hub->restartReason().isEmpty());
        make();
        wireRestart("boot-7");
        QCOMPARE(hub->restartReason(), QStringLiteral("Restart your PC to finish installing the NVIDIA driver"));
    }
    void restart_needed_clears_after_a_reboot()
    {
        QFile::remove(restartFile());
        wireRestart("boot-7");
        machine(rtx3080("nouveau"));
        hub->load();
        hub->installDriver(0);
        finish(debs->jobs.last());
        QTRY_VERIFY(!hub->restartReason().isEmpty());
        make();
        wireRestart("boot-8");
        QCOMPARE(hub->restartReason(), QString());
    }
    void restart_action_reboots()
    {
        QFile::remove(restartFile());
        wireRestart();
        machine(rtx3080("nouveau"));
        hub->load();
        hub->installDriver(0);
        finish(debs->jobs.last());
        QTRY_VERIFY(bool(notifier->action));
        notifier->action();
        QCOMPARE(commands->calls, (QStringList{"/usr/libexec/roninos/leave reboot --keep org.roninos.Hub", "systemctl reboot"}));
    }
    // With a downloaded RoninOS update, Restart restarts into installing it (the helper reboots).
    void restart_with_a_staged_update_installs_it()
    {
        wireRestart();
        hub->load();
        debs->stagedFlag = true;
        hub->restartNow();
        QTRY_VERIFY(debs->calls.contains("restart-to-update"));
        QCOMPARE(commands->calls, QStringList{"/usr/libexec/roninos/leave reboot --keep org.roninos.Hub"});
    }
    // 24 Dec: a restart closed the open apps with what was unsaved in them. They are asked first, and
    // whoever chooses to stay stays, with a downloaded update or without.
    void restart_is_left_when_the_person_stays()
    {
        wireRestart();
        hub->load();
        commands->exitCode = 1;
        hub->restartNow();
        QCOMPARE(commands->calls, QStringList{"/usr/libexec/roninos/leave reboot --keep org.roninos.Hub"});
        debs->stagedFlag = true;
        hub->restartNow();
        QCOMPARE(commands->calls.size(), 2);
        QVERIFY(!debs->calls.contains("restart-to-update"));
        // the step is not there (-1): the restart is not held up
        debs->stagedFlag = false;
        commands->exitCode = -1;
        hub->restartNow();
        QCOMPARE(commands->calls.last(), QStringLiteral("systemctl reboot"));
    }
    // audit 2026-12-15: Restart now while an install or update runs cut it off. While RoninHub is
    // working it doesn't restart; it says to wait, and restarts when asked again after.
    void restart_waits_for_running_work()
    {
        wireRestart();
        hub->load();
        hub->install("org.blender.Blender", "flatpak");
        QTRY_VERIFY(!fp->jobs.isEmpty());
        QVERIFY(hub->busy());
        QSignalSpy busy(hub, &Hub::busyChanged);
        hub->restartNow();
        QVERIFY(commands->calls.isEmpty());
        QCOMPARE(hub->message(), QStringLiteral("RoninHub is still working. Restart when it's done."));
        fp->jobs.last()->finish(true);
        QTRY_VERIFY(!hub->busy());
        QVERIFY(busy.size() >= 1);
        hub->restartNow();
        QCOMPARE(commands->calls, (QStringList{"/usr/libexec/roninos/leave reboot --keep org.roninos.Hub", "systemctl reboot"}));
    }
    // audit 2026-12-15: another program (the command line, a second window) can have the helper
    // running apt; a restart then cuts dpkg off just the same.
    void restart_waits_for_system_work_of_another_program()
    {
        wireRestart();
        hub->load();
        debs->systemBusyFlag = true;
        hub->restartNow();
        QVERIFY(commands->calls.isEmpty());
        QCOMPARE(hub->message(), QStringLiteral("RoninHub is still working. Restart when it's done."));
        debs->systemBusyFlag = false;
        hub->restartNow();
        QCOMPARE(commands->calls, (QStringList{"/usr/libexec/roninos/leave reboot --keep org.roninos.Hub", "systemctl reboot"}));
    }
    // After that restart RoninHub says once how it went, from the update's result file.
    void offline_update_result_is_said_once()
    {
        const QString result = stateDir.path() + "/offline-result", seen = stateDir.path() + "/offline-seen";
        QFile::remove(seen);
        auto write = [&](const QByteArray &text) {
            QFile f(result);
            QVERIFY(f.open(QIODevice::WriteOnly | QIODevice::Truncate));
            f.write(text);
        };
        write("ok\n");
        hub->setOfflineResult(result, seen);
        QCOMPARE(hub->message(), QStringLiteral("RoninOS was updated."));
        make();
        hub->setOfflineResult(result, seen);
        QCOMPARE(hub->message(), QString());
        QTest::qWait(1100);  // a newer result
        write("ok\nkept-kernel\t6.1.0-1\tYour graphics driver isn't ready for the new system version yet; RoninOS kept the previous one.\n");
        make();
        hub->setOfflineResult(result, seen);
        QCOMPARE(hub->message(), QStringLiteral("Your graphics driver isn't ready for the new system version yet; RoninOS kept the previous one."));
        QTest::qWait(1100);
        write("skipped\tThe battery was low. Plug in your PC and restart to install the update.\n");
        make();
        hub->setOfflineResult(result, seen);
        QCOMPARE(hub->message(), QStringLiteral("The battery was low. Plug in your PC and restart to install the update."));
        QTest::qWait(1100);  // part of an update failed and a kernel was kept: both are said
        write("failed\tPart of the update couldn't be installed.\nkept-kernel\t6.1.0-1\tRoninOS kept the previous one.\n");
        make();
        hub->setOfflineResult(result, seen);
        QCOMPARE(hub->message(), QStringLiteral("Part of the update couldn't be installed. RoninOS kept the previous one."));
    }
    // Audit 2026-12-13: the background check (minutes after boot) took the result as seen, and its
    // message went nowhere: a failed update was never said. It now says it as a notification.
    void the_background_check_says_the_update_result_as_a_notification()
    {
        wireRestart();
        const QString result = stateDir.path() + "/offline-result-bg", seen = stateDir.path() + "/offline-seen-bg";
        QFile::remove(seen);
        QFile f(result);
        QVERIFY(f.open(QIODevice::WriteOnly | QIODevice::Truncate));
        f.write("failed\tPart of the update couldn't be installed.\n");
        f.close();
        QStringList opened;
        hub->setPageOpener([&](const QString &page, const QString &) { opened << page; });
        hub->setOfflineResult(result, seen, true);
        QCOMPARE(notifier->titles, QStringList{"RoninOS update"});
        QCOMPARE(notifier->bodies, QStringList{"Part of the update couldn't be installed."});
        notifier->action();
        QCOMPARE(opened, QStringList{"updates"});
        hub->setOfflineResult(result, seen, true);   // said once
        QCOMPARE(notifier->titles.size(), 1);
    }
    void driver_without_a_package_is_coming()
    {
        debs->candidates.remove("roninos-nvidia");
        machine(rtx3080("nouveau"));
        hub->load();
        QCOMPARE(driverRow().value("state").toString(), QStringLiteral("coming"));
        QCOMPARE(driverRow().value("detail").toString(), QStringLiteral("The NVIDIA driver comes in a RoninOS update soon"));
        hub->installDriver(0);
        QVERIFY(!debs->calls.contains("driver nvidia"));
    }
    void older_nvidia_cards_get_the_older_driver()
    {
        machine("01:00.0 VGA compatible controller [0300]: NVIDIA Corporation GP106 [GeForce GTX 1060 6GB] [10de:1c03] (rev a1)\n"
                "\tKernel driver in use: nouveau\n");
        hub->load();
        hub->installDriver(0);
        QVERIFY2(debs->calls.contains("driver nvidia-legacy"), qPrintable(debs->calls.join(", ")));
    }
    void drivers_in_use_say_so()
    {
        machine(rtx3080("nvidia")
                + "03:00.0 VGA compatible controller [0300]: Advanced Micro Devices, Inc. [AMD/ATI] Navi 21 [Radeon RX 6800/6800 XT / 6900 XT] [1002:73bf] (rev c1)\n"
                  "\tKernel driver in use: amdgpu\n"
                  "04:00.0 VGA compatible controller [0300]: NVIDIA Corporation GK104 [GeForce GTX 680] [10de:1180] (rev a1)\n"
                  "\tKernel driver in use: nouveau\n");
        hub->load();
        QCOMPARE(hub->drivers().size(), 3);
        QCOMPARE(driverRow(0).value("state").toString(), QStringLiteral("in-use"));
        QCOMPARE(driverRow(0).value("detail").toString(), QStringLiteral("For your GeForce RTX 3080"));
        QCOMPARE(driverRow(1).value("state").toString(), QStringLiteral("in-use"));
        QCOMPARE(driverRow(1).value("title").toString(), QStringLiteral("AMD Radeon RX 6800/6800 XT / 6900 XT"));
        QCOMPARE(driverRow(1).value("detail").toString(), QStringLiteral("Built-in driver (amdgpu)"));
        QCOMPARE(driverRow(2).value("title").toString(), QStringLiteral("Basic driver"));
        QCOMPARE(driverRow(2).value("detail").toString(), QStringLiteral("GeForce GTX 680 · no newer driver supports this card"));
        QVERIFY(!driverRow(2).value("recommended").toBool());
    }
    void no_machine_no_drivers()
    {
        hub->load();
        QVERIFY(hub->drivers().isEmpty());
    }

    void apps_without_a_source_update_from_the_website()
    {
        debs->installedList = {{"discord", "0.0.80"}, {"steam-launcher", "1.0"}};
        debs->fileList = {{"discord", {}}, {"steam-launcher", {"/etc/apt/sources.list.d/steam-stable.list"}}};
        InstalledFlatpak bundled{"org.example.Bundled", "app/org.example.Bundled/x86_64/master", "org.example.Bundled-origin", "1.0", true, false};
        fp->installedList = {bundled};
        files->images = {{"Old-App", "Old App", "/h/Applications/Old-App.AppImage", {}, "1.0", false},
                         {"Cool-App", "Cool App", "/h/Applications/Cool-App.AppImage", {}, "2.1", true}};
        hub->load();
        const auto rows = rowsOf(hub->library());
        const QString website = "Updates from the developer's website";
        QCOMPARE(rows.value("discord").summary, website);
        QVERIFY(rows.value("steam-launcher").summary != website);
        QCOMPARE(rows.value("org.example.Bundled").summary, website);
        QCOMPARE(rows.value("Old-App").summary, website);
        QVERIFY(rows.value("Cool-App").summary != website);
    }

    void appimage_updates_are_listed_and_applied()
    {
        files->images = {{"Cool-App", "Cool App", "/h/Applications/Cool-App.AppImage", {}, "2.1", true}};
        files->updatable = {"Cool-App"};
        debs->upgradeList = {{"app-dummy", "1.0", "1.1", 10}};
        hub->load();
        refreshUpdates();
        const auto rows = rowsOf(hub->updates());
        QVERIFY(rows.contains("Cool-App"));
        QCOMPARE(rows.value("Cool-App").kind, QStringLiteral("appimage"));
        QCOMPARE(rows.value("Cool-App").detail, QStringLiteral("App update · AppImage"));
        hub->updateAll();
        finish(fp->jobs.last());  // Flatpak apps first
        QCOMPARE(files->calls, QStringList{"update Cool-App"});
        finish(files->jobs.last());
        QCOMPARE(debs->calls.last(), QStringLiteral("download"));  // then the system batch
    }

    // The notice said "Your apps are updated" with an AppImage left as it was.
    void an_appimage_that_could_not_be_updated_is_not_announced_as_updated()
    {
        wireRestart();
        files->images = {{"Cool-App", "Cool App", "/h/Applications/Cool-App.AppImage", {}, "2.1", true}};
        files->updatable = {"Cool-App"};
        hub->load();
        refreshUpdates();
        hub->setWindowActive(false);
        hub->updateAll();
        finish(fp->jobs.last());   // the runtimes
        QCOMPARE(files->calls, QStringList{"update Cool-App"});
        const QString why = QStringLiteral("Couldn't update Cool App. Check your internet connection.");
        finish(files->jobs.last(), false, why);
        QTRY_VERIFY(!notifier->titles.isEmpty());
        QCOMPARE(notifier->titles.last(), QStringLiteral("Couldn't update all your apps"));
        QCOMPARE(notifier->bodies.last(), why);
    }

    // The CLI exits, and the app quits, right after update-all. The update check it started last
    // must end while the event loop still runs: waiting for it later, in the destructor, hung.
    void settle_waits_for_the_update_check_with_the_event_loop_running()
    {
        files->checkMs = 300;
        hub->load();
        QSignalSpy refreshed(hub, &Hub::updatesRefreshed);
        hub->refreshUpdateList();
        hub->settle();
        QCOMPARE(refreshed.count(), 1);  // its result was delivered, so the event loop ran
    }

    // ...but not for ever: a server that trickles bytes would keep a closed RoninHub running.
    void settle_gives_up_on_a_slow_update_check()
    {
        files->checkMs = 20000;
        hub->load();
        hub->refreshUpdateList();
        QElapsedTimer t;
        t.start();
        hub->settle(200);
        QVERIFY(files->cancelled);
        QVERIFY2(t.elapsed() < 5000, qPrintable(QString::number(t.elapsed())));
    }

    // System Software: one row per package, with the versions it goes between.
    void system_updates_have_one_row_each()
    {
        debs->upgradeList = {{"a", "1", "2", 1}, {"b", "1.0", "1.1", 5}, {"c", "1", "2", 1}};
        hub->load();
        refreshUpdates();
        const auto rows = rowsByKey(hub->updates());
        QCOMPARE(rows.size(), 3);
        QCOMPARE(rows.value("system:b").name, QStringLiteral("b"));
        QCOMPARE(rows.value("system:b").detail, QStringLiteral("1.0 → 1.1"));
        QCOMPARE(rows.value("system:b").size, qint64(5));
        QCOMPARE(rows.value("system:b").group, QStringLiteral("system"));
    }

    // --- choosing which updates to install (Discover-like, 2026-12-14) ---
    void withChoice()
    {
        debs->upgradeList = {{"a", "1", "2", 1}, {"b", "1", "2", 1}, {"c", "1", "2", 1}};
        fp->updateList = {blenderUpdate(), InstalledFlatpak{"org.kde.krita", "app/org.kde.krita/x86_64/stable", "flathub", "5.3"}};
        hub->load();
        refreshUpdates();
    }
    bool selected(const QString &key) { return rowsByKey(hub->updates()).value(key).selected; }

    void every_update_starts_chosen_and_each_can_be_left_out()
    {
        withChoice();
        QCOMPARE(hub->selectedUpdateCount(), 5);
        QVERIFY(selected("system:a") && selected("flatpak:org.blender.Blender"));
        hub->setUpdateSelected("system:b", false);
        QVERIFY(!selected("system:b"));
        QCOMPARE(hub->selectedUpdateCount(), 4);
        AppListModel *u = hub->updates();
        int row = 0;
        while (u->rows().at(row).key != "system:b")
            ++row;
        QCOMPARE(u->data(u->index(row), AppListModel::SelectedRole).toBool(), false);
        hub->selectNoUpdates();
        QCOMPARE(hub->selectedUpdateCount(), 0);
        hub->selectAllUpdates();
        QCOMPARE(hub->selectedUpdateCount(), 5);
    }

    // A refresh after an update keeps what was left out; a new check chooses everything again.
    void a_new_check_chooses_everything_again()
    {
        withChoice();
        hub->setUpdateSelected("system:c", false);
        refreshUpdates();
        QVERIFY(!selected("system:c"));
        hub->checkUpdates();
        finish(debs->jobs.last());
        QTRY_VERIFY(selected("system:c"));
        QCOMPARE(hub->selectedUpdateCount(), 5);
    }

    void nothing_chosen_updates_nothing()
    {
        withChoice();
        hub->selectNoUpdates();
        hub->updateSelected();
        QVERIFY(fp->calls.isEmpty());
        QVERIFY(debs->calls.isEmpty());
        QCOMPARE(hub->updatesState(), QString());
    }

    // Apps: only the chosen ones, one by one; the sweep for runtimes runs only when every app was chosen.
    void only_the_chosen_apps_update()
    {
        withChoice();
        hub->setUpdateSelected("flatpak:org.kde.krita", false);
        for (const char *k : {"system:a", "system:b", "system:c"})
            hub->setUpdateSelected(k, false);
        hub->updateSelected();
        QCOMPARE(fp->calls, QStringList{"update app/org.blender.Blender/x86_64/stable"});
        finish(fp->jobs.last());
        QTRY_COMPARE(hub->updatesState(), QStringLiteral("done"));
        QCOMPARE(fp->calls, QStringList{"update app/org.blender.Blender/x86_64/stable"});
        QVERIFY(debs->calls.isEmpty());
        QVERIFY(debs->planCalls.isEmpty());
    }

    // A chosen system update that needs a newer version of one left out: asked first, nothing runs yet.
    void a_system_update_that_needs_one_left_out_asks_first()
    {
        withChoice();
        hub->setUpdateSelected("system:b", false);
        hub->setUpdateSelected("system:c", false);
        debs->plans.insert("a", {{"a", "1", "2", 1}, {"b", "1", "2", 1}});
        hub->updateSelected();
        QTRY_COMPARE(hub->dependencyPrompt(), QStringList{"b"});
        QCOMPARE(debs->planCalls, QStringList{"a"});
        QVERIFY(fp->calls.isEmpty());
        QVERIFY(!debs->calls.contains("download a b"));
        hub->answerDependencies(true);
        QVERIFY(hub->dependencyPrompt().isEmpty());
        QCOMPARE(rowsByKey(hub->updates()).value("system:b").status, QStringLiteral("waiting"));  // in the system batch now
        QCOMPARE(rowsByKey(hub->updates()).value("system:c").status, QString());
        QVERIFY(!selected("system:c"));
        while (!fp->jobs.isEmpty() && debs->calls.isEmpty())
            finish(fp->jobs.takeFirst());
        QTRY_COMPARE(debs->calls.last(), QStringLiteral("download a b"));
    }

    void saying_no_to_the_needed_updates_runs_nothing()
    {
        withChoice();
        hub->setUpdateSelected("system:b", false);
        hub->setUpdateSelected("system:c", false);
        debs->plans.insert("a", {{"a", "1", "2", 1}, {"b", "1", "2", 1}});
        hub->updateSelected();
        QTRY_COMPARE(hub->dependencyPrompt(), QStringList{"b"});
        hub->answerDependencies(false);
        QVERIFY(hub->dependencyPrompt().isEmpty());
        QVERIFY(!selected("system:b"));
        QVERIFY(fp->calls.isEmpty());
        QVERIFY(debs->calls.isEmpty());
        QCOMPARE(hub->updatesState(), QString());
    }

    // A package new to the system (a new kernel) comes with its update without asking, as with the whole batch.
    void new_packages_a_choice_pulls_in_need_no_question()
    {
        withChoice();
        hub->setUpdateSelected("system:b", false);
        hub->setUpdateSelected("system:c", false);
        debs->plans.insert("a", {{"linux-image-6.18", "", "6.18", 1}, {"a", "1", "2", 1}});
        hub->updateSelected();
        QTRY_VERIFY(!fp->jobs.isEmpty());   // the plan is in: the apps go first
        while (debs->calls.isEmpty() && !fp->jobs.isEmpty())
            finish(fp->jobs.takeFirst());
        QTRY_COMPARE(debs->calls.value(0), QStringLiteral("download a"));
        QVERIFY(hub->dependencyPrompt().isEmpty());
    }

    // A choice apt can't install on its own: said plainly, and nothing at all runs.
    void a_choice_apt_cannot_do_is_refused_with_why()
    {
        withChoice();
        hub->setUpdateSelected("system:b", false);
        debs->planError = "These system updates can't be installed without the others. Choose all system updates, or none.";
        hub->updateSelected();
        QTRY_COMPARE(hub->selectionProblem(), debs->planError);
        QVERIFY(fp->calls.isEmpty());
        QVERIFY(debs->calls.isEmpty());
        QCOMPARE(hub->updatesState(), QString());
        hub->dismissSelectionProblem();
        QVERIFY(hub->selectionProblem().isEmpty());
    }

    // While the system batch downloads, only the chosen rows say so.
    void only_chosen_system_rows_show_the_download()
    {
        withChoice();
        hub->setUpdateSelected("system:c", false);
        hub->setUpdateSelected("flatpak:org.kde.krita", false);
        hub->setUpdateSelected("flatpak:org.blender.Blender", false);
        hub->updateSelected();
        QTRY_COMPARE(debs->calls.value(0), QStringLiteral("download a b"));
        debs->jobs.last()->reportProgress(40, {});
        QCoreApplication::processEvents();
        QCOMPARE(rowsByKey(hub->updates()).value("system:a").status, QStringLiteral("running"));
        QCOMPARE(rowsByKey(hub->updates()).value("system:a").percent, 40);
        QCOMPARE(rowsByKey(hub->updates()).value("system:c").status, QString());
    }

    // Staged rows say "Ready at restart" and can't be chosen; a later choice is staged with them.
    void a_later_choice_is_staged_with_what_already_waits()
    {
        debs->upgradeList = {{"a", "1", "2", 1}, {"b", "1", "2", 1}, {"c", "1", "2", 1}};
        debs->stagedNames = {"a"};
        hub->load();
        refreshUpdates();
        QCOMPARE(rowsByKey(hub->updates()).value("system:a").status, QStringLiteral("staged"));
        QCOMPARE(rowsByKey(hub->updates()).value("system:b").status, QString());
        QCOMPARE(hub->selectedUpdateCount(), 2);
        hub->setUpdateSelected("system:a", false);  // a staged row stays as it is
        QCOMPARE(hub->selectedUpdateCount(), 2);
        hub->setUpdateSelected("system:c", false);
        hub->updateSelected();
        QTRY_COMPARE(debs->planCalls, QStringList{"a b"});
        QTRY_COMPARE(fp->calls.value(0), QStringLiteral("update-all"));  // no app row left out: the sweep
        finish(fp->jobs.last());
        QTRY_COMPARE(debs->calls.value(0), QStringLiteral("download a b"));
        // the rest chosen too: the whole batch again
        debs->calls.clear();
        debs->planCalls.clear();
        debs->stagedNames = {"a", "b"};
        finish(debs->jobs.last());
        QTRY_COMPARE(hub->updatesState(), QStringLiteral("done"));
        QCOMPARE(hub->selectedUpdateCount(), 0);  // c is still left out
        hub->setUpdateSelected("system:c", true);
        const qsizetype before = fp->jobs.size();
        hub->updateSelected();
        QTRY_COMPARE(fp->jobs.size(), before + 1);  // the sweep again
        finish(fp->jobs.last());
        QTRY_COMPARE(debs->calls.value(0), QStringLiteral("download"));
        QVERIFY(debs->planCalls.isEmpty());
    }

    void skipped_sources_are_said_plainly()
    {
        debs->fileList = {{"steam-launcher", {"/etc/apt/sources.list.d/steam-stable.list"}}};
        debs->skipped = {{"/etc/apt/sources.list.d/steam-stable.list", "https://repo.steampowered.com/steam/", "its signature isn't valid"},
                         {"/etc/apt/sources.list.d/dead.list", "http://127.0.0.1:9/dead", "couldn't be reached"}};
        hub->load();
        refreshUpdates();
        QCOMPARE(hub->skippedSources(),
                 (QStringList{"Skipped updates from steam-launcher (repo.steampowered.com): its signature isn't valid.",
                              "Skipped updates from dead (127.0.0.1): its source couldn't be reached."}));
    }

    // Removing an app doesn't remove the app source it added: the dialog says so, and where.
    void removing_a_deb_says_its_app_source_stays()
    {
        debs->fileList = {{"google-chrome-stable", {"/etc/apt/sources.list.d/google-chrome.sources"}}, {"bat", {}}};
        hub->load();
        QVERIFY2(hub->removeInfo("google-chrome-stable", "deb").value("keeps").toString().contains("The app source it added stays. You can remove it in Library, under App sources."),
                 qPrintable(hub->removeInfo("google-chrome-stable", "deb").value("keeps").toString()));
        QVERIFY(!hub->removeInfo("bat", "deb").value("keeps").toString().contains("app source"));
        // one whose key goes with the package goes too
        QTemporaryDir info;
        QFile f(info.filePath("google-chrome-stable.conffiles"));
        QVERIFY(f.open(QIODevice::WriteOnly) && f.write("/etc/apt/sources.list.d/google-chrome.sources\n") > 0);
        f.close();
        QFile list(info.filePath("google-chrome-stable.list"));
        QVERIFY(list.open(QIODevice::WriteOnly) && list.write("/usr/share/keyrings/chrome.gpg\n") > 0);
        list.close();
        QVERIFY(QDir(info.path()).mkpath("etc/apt/sources.list.d"));
        QFile source(info.filePath("etc/apt/sources.list.d/google-chrome.sources"));
        QVERIFY(source.open(QIODevice::WriteOnly)
                && source.write("Types: deb\nURIs: https://dl.example\nSuites: stable\nComponents: main\nSigned-By: /usr/share/keyrings/chrome.gpg\n") > 0);
        source.close();
        qputenv("RONINHUB_ROOT", QFile::encodeName(info.path()));
        const auto unroot = qScopeGuard([] { qunsetenv("RONINHUB_ROOT"); });
        qputenv("RONINHUB_DPKG_INFO", QFile::encodeName(info.path()));
        const QString keeps = hub->removeInfo("google-chrome-stable", "deb").value("keeps").toString();
        qunsetenv("RONINHUB_DPKG_INFO");
        QCOMPARE(keeps, QStringLiteral("Its settings in your home folder stay."));
    }

    void app_sources_are_listed_and_removed()
    {
        debs->fileList = {{"steam-launcher", {"/etc/apt/sources.list.d/steam-stable.list"}}};
        debs->sourcesList = {{"/etc/apt/sources.list.d/steam-stable.list", "https://repo.steampowered.com/steam/", "/usr/share/keyrings/steam.gpg"},
                             {"/etc/apt/sources.list.d/vscode.sources", "https://packages.microsoft.com/repos/code", {}}};
        hub->load();
        const QVariantList s = hub->sources();
        QCOMPARE(s.size(), 2);
        QCOMPARE(s[0].toMap().value("name").toString(), QStringLiteral("steam-launcher"));
        QCOMPARE(s[0].toMap().value("url").toString(), QStringLiteral("https://repo.steampowered.com/steam/"));
        QCOMPARE(s[1].toMap().value("name").toString(), QStringLiteral("vscode"));
        hub->removeSource("/etc/apt/sources.list.d/vscode.sources");
        QCOMPARE(debs->calls, QStringList{"remove-source /etc/apt/sources.list.d/vscode.sources"});
    }

    // The welcome: shown until Continue, per user; a run closed without Continue shows it again.
    void the_welcome_shows_until_continue()
    {
        const QString seen = stateDir.path() + "/welcome/seen";
        QFile::remove(seen);
        QSignalSpy changed(hub, &Hub::welcomeChanged);
        hub->setWelcomeState(seen);
        QVERIFY(!hub->welcomeSeen());
        make();                                  // closed without Continue
        hub->setWelcomeState(seen);
        QVERIFY(!hub->welcomeSeen());
        QSignalSpy changed2(hub, &Hub::welcomeChanged);
        hub->finishWelcome();
        QVERIFY(hub->welcomeSeen());
        QCOMPARE(changed2.size(), 1);
        QVERIFY(QFile::exists(seen));
        make();                                  // every later open goes straight to the hub
        hub->setWelcomeState(seen);
        QVERIFY(hub->welcomeSeen());
    }

    // Without a state file set (tests, screenshots) there is no welcome.
    void no_welcome_without_a_state_file()
    {
        QVERIFY(hub->welcomeSeen());
    }

    // If the flag can't be saved, Continue still lets you in (for this run).
    void continue_works_when_the_flag_cannot_be_saved()
    {
        QFile blocker(stateDir.path() + "/not-a-dir");
        QVERIFY(blocker.open(QIODevice::WriteOnly));
        blocker.close();
        const QString seen = stateDir.path() + "/not-a-dir/roninhub/welcome-seen";
        hub->setWelcomeState(seen);
        QVERIFY(!hub->welcomeSeen());
        hub->finishWelcome();
        QVERIFY(hub->welcomeSeen());
        QVERIFY(!QFile::exists(seen));
    }

};

QTEST_GUILESS_MAIN(TstHub)
#include "tst_hub.moc"
