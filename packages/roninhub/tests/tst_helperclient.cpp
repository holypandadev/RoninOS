#include <QDBusConnection>
#include <QDBusConnectionInterface>
#include <QDBusContext>
#include <QScopeGuard>
#include <QTemporaryDir>
#include <QtTest>
#include <functional>
#include <utility>

#include "helperclient.h"

// A stand-in for the root helper: takes an install, never finishes it.
class FakeHelper : public QObject, protected QDBusContext
{
    Q_OBJECT
    Q_CLASSINFO("D-Bus Interface", "org.roninos.Hub1")
public slots:
    Q_SCRIPTABLE QString InstallDeb(const QString &)
    {
        ++installs;
        if (busy || std::exchange(taken, false)) {
            sendErrorReply(QStringLiteral("org.roninos.Hub1.Error.Busy"), QStringLiteral("RoninHub is busy with another task."));
            return {};
        }
        if (cancellable)
            emit Cancellable(QStringLiteral("job-7"), true);   // before the answer, as the helper does
        return QStringLiteral("job-7");
    }
    Q_SCRIPTABLE QString Refresh() { return InstallDeb({}); }
    Q_SCRIPTABLE QString RemoveDeb(const QString &) { return InstallDeb({}); }
    Q_SCRIPTABLE QString RemoveSource(const QString &) { return InstallDeb({}); }
    Q_SCRIPTABLE QString InstallDriver(const QString &) { return InstallDeb({}); }
    Q_SCRIPTABLE QString DownloadUpgrades(const QStringList &) { return InstallDeb({}); }
    Q_SCRIPTABLE bool Busy() { ++looks; return busy; }
    Q_SCRIPTABLE bool Cancel(const QString &job) { asked << job; return stops; }
signals:
    Q_SCRIPTABLE void Cancellable(const QString &job, bool can);
    Q_SCRIPTABLE void Finished(const QString &job, bool ok, const QString &message);
public:
    bool cancellable = false, stops = true, busy = false;
    bool taken = false;   // by someone else, between the look and the call
    int installs = 0, looks = 0;
    QStringList asked;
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
    void a_job_is_cancelled_while_the_helper_says_so()
    {
        QDBusConnection service = QDBusConnection::connectToBus(QDBusConnection::SessionBus, "fake-helper-2");
        FakeHelper fake;
        fake.cancellable = true;
        QVERIFY(service.registerObject("/org/roninos/Hub1", &fake, QDBusConnection::ExportScriptableSlots | QDBusConnection::ExportScriptableSignals));
        QVERIFY(service.registerService("org.roninos.Hub1"));
        {
            HelperClient client(QDBusConnection::sessionBus());
            Job *job = client.install("helium", "Helium");
            QSignalSpy refused(job, &Job::cancelRefused);
            QVERIFY(!job->canCancel());
            QTRY_VERIFY(job->canCancel());
            QVERIFY(!job->stopsAtOnce());   // the helper ends it, in its own time
            job->cancel();
            QTRY_COMPARE(fake.asked, QStringList{"job-7"});
            QTest::qWait(200);
            QCOMPARE(refused.size(), 0);
            fake.stops = false;   // dpkg has begun
            job->cancel();
            QTRY_COMPARE(refused.size(), 1);
            emit fake.Cancellable("job-7", false);
            QTRY_VERIFY(!job->canCancel());
        }
        QVERIFY(service.unregisterService("org.roninos.Hub1"));
        QDBusConnection::disconnectFromBus("fake-helper-2");
    }
    // The timer's check had the helper for some seconds: a click on Install then was turned away (VM, 25 Dec).
    void an_install_waits_for_a_busy_helper_and_can_be_taken_back()
    {
        QDBusConnection service = QDBusConnection::connectToBus(QDBusConnection::SessionBus, "fake-helper-3");
        FakeHelper fake;
        fake.busy = true;
        QVERIFY(service.registerObject("/org/roninos/Hub1", &fake, QDBusConnection::ExportScriptableSlots | QDBusConnection::ExportScriptableSignals));
        QVERIFY(service.registerService("org.roninos.Hub1"));
        {
            HelperClient client(QDBusConnection::sessionBus());
            Job *job = client.install("helium", "Helium");
            QSignalSpy done(job, &Job::finished);
            QTRY_VERIFY(fake.looks >= 2);
            QCOMPARE(done.size(), 0);
            QCOMPARE(job->phase(), QStringLiteral("Waiting for another task to finish"));
            QVERIFY(job->canCancel());
            QCOMPARE(fake.installs, 0);   // it asks for the password first, so only once it is free
            fake.busy = false;
            QTRY_COMPARE(fake.installs, 1);
            QTRY_COMPARE(job->phase(), QString());
            QVERIFY(!job->canCancel());
            emit fake.Finished("job-7", true, QString());
            QTRY_COMPARE(done.size(), 1);
            QVERIFY(job->ok());

            fake.busy = true;
            Job *second = client.install("helium", "Helium");
            QSignalSpy taken(second, &Job::finished);
            QTRY_VERIFY(second->canCancel());
            second->cancel();
            QTRY_COMPARE(taken.size(), 1);
            QVERIFY(!second->ok() && second->message().isEmpty());
            fake.busy = false;
            QTest::qWait(1200);
            QCOMPARE(fake.installs, 1);   // never asked for

            // a check has nothing to wait for: the timer's comes back later
            fake.busy = true;
            Job *check = client.refresh();
            QSignalSpy turned(check, &Job::finished);
            QTRY_COMPARE(turned.size(), 1);
            QCOMPARE(check->refusal(), QStringLiteral("Busy"));
        }
        QVERIFY(service.unregisterService("org.roninos.Hub1"));
        QDBusConnection::disconnectFromBus("fake-helper-3");
    }
    // the helper asks for the password before it says that it is busy (review of 392115d)
    void nothing_that_asks_for_a_password_is_asked_of_a_busy_helper()
    {
        QDBusConnection service = QDBusConnection::connectToBus(QDBusConnection::SessionBus, "fake-helper-5");
        FakeHelper fake;
        QVERIFY(service.registerObject("/org/roninos/Hub1", &fake, QDBusConnection::ExportScriptableSlots | QDBusConnection::ExportScriptableSignals));
        QVERIFY(service.registerService("org.roninos.Hub1"));
        {
            HelperClient client(QDBusConnection::sessionBus());
            const QList<std::function<Job *()>> all{[&] { return client.remove("helium", "Helium"); }, [&] { return client.removeSource("/etc/apt/sources.list.d/a.list"); },
                                                    [&] { return client.installDriver("nvidia"); }, [&] { return client.downloadUpgrades({}); }};
            for (const auto &start : all) {
                fake.busy = true;
                fake.installs = fake.looks = 0;
                Job *job = start();
                QSignalSpy done(job, &Job::finished);
                QTRY_VERIFY(fake.looks >= 2);
                QVERIFY(job->isWaiting() && job->canCancel());
                QCOMPARE(fake.installs, 0);
                fake.busy = false;
                QTRY_COMPARE(fake.installs, 1);
                QTRY_VERIFY(!job->isWaiting());
                emit fake.Finished("job-7", true, QString());
                QTRY_COMPARE(done.size(), 1);
                QVERIFY(job->ok());
            }
            // someone else came first after all: it waits, as ever
            fake.taken = true;
            fake.installs = 0;
            Job *job = client.remove("helium", "Helium");
            QSignalSpy done(job, &Job::finished);
            QTRY_VERIFY(job->isWaiting());
            QTRY_COMPARE(fake.installs, 2);
            QTRY_VERIFY(!job->isWaiting());
            emit fake.Finished("job-7", true, QString());
            QTRY_COMPARE(done.size(), 1);
            QVERIFY(job->ok());
        }
        QVERIFY(service.unregisterService("org.roninos.Hub1"));
        QDBusConnection::disconnectFromBus("fake-helper-5");
    }
    // a check that never ends, and a window closed meanwhile
    void a_wait_for_the_helper_always_ends()
    {
        QDBusConnection service = QDBusConnection::connectToBus(QDBusConnection::SessionBus, "fake-helper-4");
        FakeHelper fake;
        fake.busy = true;
        QVERIFY(service.registerObject("/org/roninos/Hub1", &fake, QDBusConnection::ExportScriptableSlots | QDBusConnection::ExportScriptableSignals));
        QVERIFY(service.registerService("org.roninos.Hub1"));
        {
            HelperClient client(QDBusConnection::sessionBus());
            client.setLongestWait(1500);
            Job *job = client.install("helium", "Helium");
            QSignalSpy done(job, &Job::finished);
            QTRY_VERIFY(job->canCancel());
            QTRY_COMPARE(done.size(), 1);
            QVERIFY(!job->ok());
            QCOMPARE(job->message(), QStringLiteral("RoninHub is busy with another task."));
            QCOMPARE(fake.installs, 1);
            client.setLongestWait(60000);
            Job *left = client.install("helium", "Helium");
            QTRY_VERIFY(left->canCancel());
        }
        fake.busy = false;
        QTest::qWait(1200);
        QCOMPARE(fake.installs, 1);   // nothing is installed behind a closed window
        QVERIFY(service.unregisterService("org.roninos.Hub1"));
        QDBusConnection::disconnectFromBus("fake-helper-4");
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
                  // gettext reads LANGUAGE before the locale unless that is exactly C (review 20 Dec)
                  "case \"${LC_ALL:-${LC_MESSAGES:-$LANG}}\" in C|C.*|POSIX) c=Candidate i=Installed ;; *) c=Candidato i=Instalados ;; esac\n"
                  "[ -z \"$LANGUAGE\" ] || [ \"$LC_ALL\" = C ] || { c=Candidato; i=Instalados; }\n"
                  "echo \"$4:\"; echo \"  $i: (none)\"; echo \"  $c: 620.70.10+4\"\n");
        apt.close();
        QVERIFY(apt.setPermissions(apt.permissions() | QFileDevice::ExeOwner));
        const QByteArray path = qgetenv("PATH"), lang = qgetenv("LANG"), language = qgetenv("LANGUAGE"),
                         all = qgetenv("LC_ALL"), messages = qgetenv("LC_MESSAGES");
        qputenv("PATH", QFile::encodeName(bin.path()) + ":" + path);
        // the session's, as on the owner's PC: nothing here may already say C (review 20 Dec)
        qputenv("LANG", "es_ES.UTF-8");
        qputenv("LANGUAGE", "es_ES:es");
        qunsetenv("LC_ALL");
        qunsetenv("LC_MESSAGES");
        const auto restore = qScopeGuard([&] {
            qputenv("PATH", path);
            qputenv("LANG", lang);
            for (const auto &[name, value] : {std::pair{"LANGUAGE", language}, std::pair{"LC_ALL", all}, std::pair{"LC_MESSAGES", messages}})
                value.isNull() ? qunsetenv(name) : qputenv(name, value);
        });
        HelperClient client(QDBusConnection::sessionBus());
        QCOMPARE(client.candidate("roninos-nvidia"), QStringLiteral("620.70.10+4"));
    }
};

QTEST_GUILESS_MAIN(TstHelperClient)
#include "tst_helperclient.moc"
