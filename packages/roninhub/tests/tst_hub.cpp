#include <QElapsedTimer>
#include <QSignalSpy>
#include <QtTest>

#include "applistmodel.h"
#include "backends.h"
#include "hub.h"
#include "fakes.h"

static void finish(Job *j, bool ok = true, const QString &msg = {})
{
    j->finish(ok, msg);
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
private slots:
    void init() { make(); }
    void cleanup()
    {
        delete hub;
        hub = nullptr;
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
        QTRY_COMPARE(hub->updateCount(), 2);  // one system row + one app
        AppListModel *u = hub->updates();
        QCOMPARE(u->data(u->index(0), AppListModel::NameRole).toString(), QStringLiteral("RoninOS system update"));
        QCOMPARE(u->data(u->index(0), AppListModel::SizeRole).toLongLong(), 970000);
        hub->updateAll();
        QCOMPARE(fp->calls.last(), QStringLiteral("update-all"));
        QVERIFY(!debs->calls.contains("download"));
        finish(fp->jobs.last());
        QCOMPARE(debs->calls.last(), QStringLiteral("download"));
        debs->stagedFlag = true;
        finish(debs->jobs.last());
        QTRY_COMPARE(u->data(u->index(0), AppListModel::StatusRole).toString(), QStringLiteral("staged"));
    }
    void start_does_not_wait_for_update_checks()
    {
        fp->updatesDelayMs = 1500;
        fp->updateList << InstalledFlatpak{"org.kde.krita", "app/org.kde.krita/x86_64/stable", "flathub", "5.3"};
        QElapsedTimer t;
        t.start();
        hub->start();
        QVERIFY2(t.elapsed() < 500, qPrintable(QString::number(t.elapsed()) + " ms"));
        QCOMPARE(hub->state(), QStringLiteral("ready"));
        QTRY_COMPARE_WITH_TIMEOUT(hub->updateCount(), 1, 5000);
    }
    void library_actions_work_for_apps_missing_from_the_catalogue()
    {
        fp->installedList << InstalledFlatpak{"org.example.Gone", "app/org.example.Gone/x86_64/stable", "flathub", "1.0"};
        hub->load();
        QCOMPARE(hub->library()->rowCount(), 1);
        hub->remove("org.example.Gone", "flatpak");
        QCOMPARE(fp->calls, QStringList{"remove app/org.example.Gone/x86_64/stable"});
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

    // --- updates for apps installed from files ---
    QHash<QString, AppListModel::Row> rowsOf(AppListModel *m)
    {
        QHash<QString, AppListModel::Row> rows;
        for (const auto &r : m->rows())
            rows.insert(r.appId, r);
        return rows;
    }
    void refreshUpdates()
    {
        QSignalSpy done(hub, &Hub::updatesRefreshed);
        hub->refreshUpdateList();
        QVERIFY(done.wait(5000));
    }

    void external_deb_updates_have_their_own_rows()
    {
        debs->installedList = {{"steam-launcher", "1.0"}, {"app-dummy", "1.0"}};
        debs->fileList = {{"steam-launcher", {"/etc/apt/sources.list.d/steam-stable.list"}}};
        debs->upgradeList = {{"app-dummy", "1.0", "1.1", 10}, {"steam-launcher", "1.0", "1.1", 20}};
        hub->load();
        refreshUpdates();
        const auto rows = rowsOf(hub->updates());
        QCOMPARE(rows.value("system").detail, QStringLiteral("1 system package"));
        QCOMPARE(rows.value("system").size, qint64(10));
        QVERIFY(rows.contains("steam-launcher"));
        QCOMPARE(rows.value("steam-launcher").detail, QStringLiteral("From its own source · installs at restart"));
        QCOMPARE(rows.value("steam-launcher").size, qint64(20));
        QCOMPARE(hub->updateSize(), qint64(30));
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
        QCOMPARE(rows.value("system").group, QStringLiteral("system"));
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

    void drivers_recommend_the_nvidia_driver()
    {
        machine(rtx3080("nouveau"));
        hub->load();
        QCOMPARE(hub->drivers().size(), 1);
        QCOMPARE(driverRow().value("state").toString(), QStringLiteral("install"));
        QCOMPARE(driverRow().value("title").toString(), QStringLiteral("NVIDIA driver"));
        QCOMPARE(driverRow().value("detail").toString(), QStringLiteral("For your GeForce RTX 3080 · better games and video"));
        QVERIFY(driverRow().value("recommended").toBool());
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

    // The system row's detail in Updates: "<N> system packages".
    void the_system_row_says_how_many_packages()
    {
        debs->upgradeList = {{"a", "1", "2", 1}, {"b", "1", "2", 1}, {"c", "1", "2", 1}};
        hub->load();
        refreshUpdates();
        QCOMPARE(rowsOf(hub->updates()).value("system").detail, QStringLiteral("3 system packages"));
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
};

QTEST_GUILESS_MAIN(TstHub)
#include "tst_hub.moc"
