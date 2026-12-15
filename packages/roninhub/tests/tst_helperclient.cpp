#include <QDBusConnection>
#include <QDBusConnectionInterface>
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
        Job *job = client.install("helium", "Helium");
        QSignalSpy done(job, &Job::finished);
        QTRY_COMPARE_WITH_TIMEOUT(done.count(), 1, 2000);
        QCOMPARE(done.at(0).at(0).toBool(), false);
        QCOMPARE(done.at(0).at(1).toString(), QStringLiteral("RoninHub's helper isn't available. Restart your computer and try again."));
        // no system bus at all is no RoninOS system (a container): like the list, nothing to refresh,
        // so a check there is not written as failed (audit 2026-12-15)
        Job *refresh = client.refresh();
        QSignalSpy refreshed(refresh, &Job::finished);
        QTRY_COMPARE_WITH_TIMEOUT(refreshed.count(), 1, 2000);
        QCOMPARE(refreshed.at(0).at(0).toBool(), true);
        QDBusConnection::disconnectFromBus("no-bus");
    }
};

QTEST_GUILESS_MAIN(TstHelperClient)
#include "tst_helperclient.moc"
