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
    Hub *hub = nullptr;

    void make(bool emptyCatalogue = false)
    {
        delete hub;
        fp = new FakeFlatpak;
        debs = new FakeDebs;
        hub = new Hub(fp, debs, [emptyCatalogue](Catalog &c) {
            return emptyCatalogue ? c.load({}, {}) : c.load({FIXTURES "/catalog/flatpak"}, {FIXTURES "/catalog/roninos"});
        });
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
};

QTEST_GUILESS_MAIN(TstHub)
#include "tst_hub.moc"
