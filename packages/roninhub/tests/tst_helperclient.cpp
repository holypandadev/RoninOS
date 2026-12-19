#include <QDBusConnection>
#include <QDBusConnectionInterface>
#include <QScopeGuard>
#include <QTemporaryDir>
#include <QtTest>

#include "helperclient.h"

// A stand-in for the root helper: takes an install, never finishes it.
class FakeHelper : public QObject
{
    Q_OBJECT
    Q_CLASSINFO("D-Bus Interface", "org.roninos.Hub1")
public slots:
    Q_SCRIPTABLE QString InstallDeb(const QString &) { return QStringLiteral("job-7"); }
};

// Runs on a private session bus (dbus-run-session), never the system bus.
class TstHelperClient : public QObject
{
    Q_OBJECT
private slots:
    void a_helper_that_goes_away_fails_its_jobs()
    {
        QDBusConnection service = QDBusConnection::connectToBus(QDBusConnection::SessionBus, "fake-helper");
        QVERIFY(service.isConnected());
        FakeHelper fake;
        QVERIFY(service.registerObject("/org/roninos/Hub1", &fake, QDBusConnection::ExportScriptableSlots));
        QVERIFY(service.registerService("org.roninos.Hub1"));

        HelperClient client(QDBusConnection::sessionBus());
        Job *job = client.install("helium", "Helium");
        QSignalSpy done(job, &Job::finished);
        QTest::qWait(300);  // the helper accepted the job
        QCOMPARE(done.count(), 0);

        // The helper crashes or is restarted mid-job.
        QVERIFY(service.unregisterService("org.roninos.Hub1"));
        QTRY_COMPARE(done.count(), 1);
        QCOMPARE(done.at(0).at(0).toBool(), false);
        QCOMPARE(done.at(0).at(1).toString(), QStringLiteral("RoninHub's helper stopped. Try again."));
        QDBusConnection::disconnectFromBus("fake-helper");
    }
    void a_bus_that_cannot_be_reached_fails_the_job_at_once()
    {
        QDBusConnection bus = QDBusConnection::connectToBus(QStringLiteral("unix:path=/nonexistent/bus"), "no-bus");
        QVERIFY(!bus.isConnected());
        HelperClient client(bus);
        Job *job = client.refresh();
        QSignalSpy done(job, &Job::finished);
        QTRY_COMPARE_WITH_TIMEOUT(done.count(), 1, 2000);
        QCOMPARE(done.at(0).at(0).toBool(), false);
        QCOMPARE(done.at(0).at(1).toString(), QStringLiteral("RoninHub's helper isn't available. Restart your computer and try again."));
        QDBusConnection::disconnectFromBus("no-bus");
    }
    // audit of lab/roninhub-audit8: only RoninHub's own refresh (an administrator's) dated the
    // lists, never apt's daily one, so for anyone else the bar warned after a day and stayed so
    void the_lists_date_from_the_latest_good_refresh_roninhubs_or_apts()
    {
        QTemporaryDir state, periodic;
        qputenv("RONINHUB_STATE_DIR", QFile::encodeName(state.path()));
        qputenv("RONINHUB_APT_SUCCESS_STAMP", QFile::encodeName(periodic.filePath("update-success-stamp")));
        const auto unset = qScopeGuard([] { qunsetenv("RONINHUB_STATE_DIR"); qunsetenv("RONINHUB_APT_SUCCESS_STAMP"); });
        const auto stamp = [](const QString &path, qint64 at) {
            QFile f(path);
            QVERIFY(f.open(QIODevice::WriteOnly));
            QVERIFY(f.setFileTime(QDateTime::fromSecsSinceEpoch(at), QFileDevice::FileModificationTime));
        };
        HelperClient client(QDBusConnection::sessionBus());
        QCOMPARE(client.listsFetchedAt(), 0);
        stamp(state.filePath("refreshed"), 1000000);
        QCOMPARE(client.listsFetchedAt(), 1000000);
        stamp(periodic.filePath("update-success-stamp"), 2000000);   // apt's daily refresh, later
        QCOMPARE(client.listsFetchedAt(), 2000000);
        stamp(state.filePath("refreshed"), 3000000);                 // RoninHub's, later still
        QCOMPARE(client.listsFetchedAt(), 3000000);
        QVERIFY(QFile::remove(state.filePath("refreshed")));         // apt's alone
        QCOMPARE(client.listsFetchedAt(), 2000000);
    }

    // On a PC in Spanish apt says "Candidato:", and the Drivers page lost the versions and the other
    // branch (the owner's RTX 3080 showed neither, 19 Dec)
    void a_package_version_is_read_whatever_the_language()
    {
        QTemporaryDir bin;
        QFile apt(bin.filePath("apt-cache"));
        QVERIFY(apt.open(QIODevice::WriteOnly));
        apt.write("#!/bin/sh\n"
                  "case \"${LC_ALL:-${LC_MESSAGES:-$LANG}}\" in C|C.*|POSIX) c=Candidate i=Installed ;; *) c=Candidato i=Instalados ;; esac\n"
                  "echo \"$4:\"; echo \"  $i: (none)\"; echo \"  $c: 620.70.10+4\"\n");
        apt.close();
        QVERIFY(apt.setPermissions(apt.permissions() | QFileDevice::ExeOwner));
        const QByteArray path = qgetenv("PATH"), lang = qgetenv("LANG");
        qputenv("PATH", QFile::encodeName(bin.path()) + ":" + path);
        qputenv("LANG", "es_ES.UTF-8");
        const auto restore = qScopeGuard([&] { qputenv("PATH", path); qputenv("LANG", lang); });
        HelperClient client(QDBusConnection::sessionBus());
        QCOMPARE(client.candidate("roninos-nvidia"), QStringLiteral("620.70.10+4"));
    }
};

QTEST_GUILESS_MAIN(TstHelperClient)
#include "tst_helperclient.moc"
