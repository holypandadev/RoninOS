#include <QDBusConnection>
#include <QDBusConnectionInterface>
#include <QDBusContext>
#include <QDBusArgument>
#include <QDBusMessage>
#include <QDBusMetaType>
#include <QDBusPendingCallWatcher>
#include <QMutex>
#include <QThread>
#include <QRegularExpression>
#include <QTemporaryDir>
#include <QScopeGuard>
#include <QStorageInfo>
#include <QtTest>
#include <csignal>
#include <sys/inotify.h>
#include <sys/resource.h>
#include <unistd.h>

#include "aptsources.h"
#include <QSignalSpy>
#include <QElapsedTimer>

#include "polkitsubject.h"
#include "service.h"

// A stand-in for polkitd: says no at once to a check without user interaction, and leaves a check
// with user interaction waiting, as an authentication agent that never answers does.
class FakePolkit : public QObject, protected QDBusContext
{
    Q_OBJECT
    Q_CLASSINFO("D-Bus Interface", "org.freedesktop.PolicyKit1.Authority")
public:
    QStringList asked;  // "<action> <flags>"
    QStringList allowNow;  // actions allowed at once (polkit's allow_active=yes for the active session)
    QList<QDBusMessage> waiting;
    QDBusConnection *bus = nullptr;
    void answerWaiting(bool yes)
    {
        for (const auto &m : std::as_const(waiting)) {
            QDBusMessage r = m.createReply();
            QDBusArgument result;
            result.beginStructure();
            result << yes << false << QMap<QString, QString>{};
            result.endStructure();
            r << QVariant::fromValue(result);
            bus->send(r);
        }
        waiting.clear();
    }
public slots:
    Q_SCRIPTABLE void CheckAuthorization(PolkitSubject subject, const QString &action, QMap<QString, QString>, uint flags, const QString &)
    {
        asked << action + QLatin1Char(' ') + QString::number(flags);
        QVERIFY(subject.kind == QLatin1String("system-bus-name"));
        setDelayedReply(true);
        waiting << message();
        if (allowNow.contains(action)) {
            waiting.removeLast();
            QDBusMessage r = message().createReply();
            QDBusArgument result;
            result.beginStructure();
            result << true << false << QMap<QString, QString>{};
            result.endStructure();
            r << QVariant::fromValue(result);
            bus->send(r);
        } else if (flags == 0) {
            answerWaiting(false);
        }
    }
};

// A stand-in for logind's ListInhibitors: (what, who, why, mode, uid, pid), as logind answers it
// (busctl call org.freedesktop.login1 /org/freedesktop/login1 org.freedesktop.login1.Manager
// ListInhibitors, systemd 259: a(ssssuu)).
struct FakeInhibitor
{
    QString what, who, why, mode;
    uint uid = 0, pid = 0;
};
Q_DECLARE_METATYPE(FakeInhibitor)
QDBusArgument &operator<<(QDBusArgument &a, const FakeInhibitor &i)
{
    a.beginStructure();
    a << i.what << i.who << i.why << i.mode << i.uid << i.pid;
    a.endStructure();
    return a;
}
const QDBusArgument &operator>>(const QDBusArgument &a, FakeInhibitor &i)
{
    a.beginStructure();
    a >> i.what >> i.who >> i.why >> i.mode >> i.uid >> i.pid;
    a.endStructure();
    return a;
}
class FakeLogind : public QObject, protected QDBusContext
{
    Q_OBJECT
    Q_CLASSINFO("D-Bus Interface", "org.freedesktop.login1.Manager")
public:
    // set from the test's thread, read on this object's own (logind answers from another process:
    // the helper's blocking call is answered while its thread waits)
    void set(const QList<FakeInhibitor> &l) { QMutexLocker lock(&mutex); inhibitors = l; }
    void setFails(bool on) { QMutexLocker lock(&mutex); fails = on; }
public slots:
    Q_SCRIPTABLE QList<FakeInhibitor> ListInhibitors()
    {
        QMutexLocker lock(&mutex);
        if (fails)
            sendErrorReply(QDBusError::NoReply, QStringLiteral("too busy"));
        return inhibitors;
    }
private:
    bool fails = false;
    QMutex mutex;
    QList<FakeInhibitor> inhibitors;
};

// Counts the helper's D-Bus signals one bus connection receives.
class SignalCount : public QObject
{
    Q_OBJECT
public:
    int finished = 0;
public slots:
    void onFinished(const QString &, bool, const QString &) { ++finished; }
};

// Runs on a private session bus (dbus-run-session) standing in for the system bus.
class TstHelperService : public QObject
{
    Q_OBJECT
    QTemporaryDir state;
    QDBusConnection pkBus{QStringLiteral("x")};
    QDBusConnection helperBus{QStringLiteral("y")};
    FakePolkit polkit;
    FakeLogind logind;
    QThread logindThread;
    HubService *service = nullptr;

    QDBusMessage callHelper(const QString &method)
    {
        QDBusMessage m = QDBusMessage::createMethodCall("org.roninos.Hub1", "/org/roninos/Hub1", "org.roninos.Hub1", method);
        if (method == QLatin1String("DownloadUpgrades"))
            m << QStringList{};  // nothing chosen: the whole batch
        return m;
    }
    QDBusMessage callWith(const QString &method, const QStringList &packages)
    {
        QDBusMessage m = QDBusMessage::createMethodCall("org.roninos.Hub1", "/org/roninos/Hub1", "org.roninos.Hub1", method);
        m << packages;
        return m;
    }
private slots:
    void initTestCase()
    {
        registerPolkitSubject();
        qDBusRegisterMetaType<QMap<QString, QString>>();
        qputenv("RONINHUB_STATE_DIR", QFile::encodeName(state.path()));
        pkBus = QDBusConnection::connectToBus(QDBusConnection::SessionBus, "fake-polkit");
        polkit.bus = &pkBus;
        QVERIFY(pkBus.registerObject("/org/freedesktop/PolicyKit1/Authority", &polkit, QDBusConnection::ExportScriptableSlots));
        QVERIFY(pkBus.registerService("org.freedesktop.PolicyKit1"));
        qDBusRegisterMetaType<FakeInhibitor>();
        qDBusRegisterMetaType<QList<FakeInhibitor>>();
        logind.moveToThread(&logindThread);
        logindThread.start();
        QVERIFY(pkBus.registerObject("/org/freedesktop/login1", &logind, QDBusConnection::ExportScriptableSlots));
        QVERIFY(pkBus.registerService("org.freedesktop.login1"));
        helperBus = QDBusConnection::connectToBus(QDBusConnection::SessionBus, "helper");
        service = new HubService;
        service->setTrustRoot(false);  // the test runs as root; ask polkit as for anyone else
        QVERIFY(service->exportOn(helperBus));   // as the helper does on the system bus
        QVERIFY(helperBus.registerService("org.roninos.Hub1"));
    }
    void cleanupTestCase()
    {
        delete service;
        pkBus.unregisterObject("/org/freedesktop/login1");
        logindThread.quit();
        logindThread.wait();
    }

    // Opening the store must never wait on a password prompt.
    void refresh_asks_polkit_without_user_interaction()
    {
        polkit.asked.clear();
        // The helper runs in this process: every call is asynchronous so its event loop keeps going.
        QDBusPendingCallWatcher refresh(QDBusConnection::sessionBus().asyncCall(callHelper("Refresh"), 5000));
        QTRY_VERIFY_WITH_TIMEOUT(refresh.isFinished(), 3000);
        QCOMPARE(polkit.asked, QStringList{"org.roninos.hub.refresh 0"});
        QCOMPARE(refresh.error().name(), QStringLiteral("org.roninos.Hub1.Error.NotAllowed"));
    }

    // second audit of main 2026-12-16: trixie's apt ends `update` with no network with exit code 0 and
    // warnings, which passed for a good refresh (the bar then said "up to date"). A refresh where
    // RoninOS's or Debian's own sources couldn't be fetched fails, and says when it failed for want
    // of a network, so RoninHub can tell it from a real failure. Real apt outputs (fixtures).
    QString refreshWith(const char *fixture, int exitCode, bool *ok)
    {
        const QString apt = state.path() + "/apt-refresh", out = QStringLiteral(FIXTURES "/apt-update/") + fixture + ".txt";
        QFile script(apt);
        if (!script.open(QIODevice::WriteOnly | QIODevice::Truncate))
            return QStringLiteral("no script");
        script.write(QStringLiteral("#!/bin/sh\ncat '%1'\nexit %2\n").arg(out).arg(exitCode).toUtf8());
        script.close();
        script.setPermissions(QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner);
        QDir().mkpath(state.path() + "/sources.list.d");
        QFile deb(state.path() + "/sources.list.d/debian.sources");
        if (deb.open(QIODevice::WriteOnly | QIODevice::Truncate))
            deb.write("Types: deb\nURIs: http://deb.debian.org/debian\nSuites: trixie trixie-updates trixie-backports\nComponents: main\n\n"
                      "Types: deb\nURIs: http://deb.debian.org/debian-security\nSuites: trixie-security\nComponents: main\n");
        deb.close();
        // RoninOS's own source, where the "refused" and "portal" outputs were taken
        QFile ours(state.path() + "/sources.list.d/roninos.list");
        if (ours.open(QIODevice::WriteOnly | QIODevice::Truncate))
            ours.write("deb http://127.0.0.1:9/debian trixie main\ndeb http://127.0.0.1:8080/debian trixie main\n");
        ours.close();
        qputenv("RONINHUB_APT_GET", QFile::encodeName(apt));
        qputenv("RONINHUB_SOURCES_DIR", QFile::encodeName(state.path() + "/sources.list.d"));
        polkit.allowNow = {"org.roninos.hub.refresh"};
        QSignalSpy finished(service, &HubService::Finished);
        QDBusPendingCallWatcher started(QDBusConnection::sessionBus().asyncCall(callHelper("Refresh"), 10000));
        if (!QTest::qWaitFor([&] { return started.isFinished(); }, 10000) || started.isError())
            return QStringLiteral("not started: ") + started.error().message();
        if (!QTest::qWaitFor([&] { return finished.size() == 1; }, 10000))
            return QStringLiteral("not finished");
        polkit.allowNow.clear();
        qunsetenv("RONINHUB_APT_GET");
        qunsetenv("RONINHUB_SOURCES_DIR");
        *ok = finished.first().at(1).toBool();
        return finished.first().at(2).toString();
    }
    void a_refresh_without_a_network_fails_and_says_so()
    {
        bool ok = true;
        QCOMPARE(refreshWith("nonet", 0, &ok), kRefreshNoNetwork);
        QCOMPARE(ok, false);
        ok = true;
        QCOMPARE(refreshWith("refused", 0, &ok), kRefreshNoNetwork);
        QCOMPARE(ok, false);
        ok = true;
        QCOMPARE(refreshWith("portal", 100, &ok), kRefreshNoNetwork);
        QCOMPARE(ok, false);
        // a signature that can't be checked: a real failure, with the usual message
        ok = true;
        const QString bad = refreshWith("badkey", 100, &ok);
        QCOMPARE(ok, false);
        QVERIFY2(bad != kRefreshNoNetwork && !bad.isEmpty(), qPrintable(bad));
    }

    // review 27 Dec: with the disk full apt calls every list not signed. An outside source was noted as left out
    // and the check passed for good, or the connection was blamed.
    void a_refresh_with_the_disk_full_says_so_and_blames_no_source()
    {
        QDir().mkpath(state.path() + "/sources.list.d");
        const QString other = state.path() + "/sources.list.d/maker.list";
        QFile theirs(other);
        QVERIFY(theirs.open(QIODevice::WriteOnly));
        theirs.write("deb http://127.0.0.4:8770 stable main\n");
        theirs.close();
        const auto gone = qScopeGuard([&] { QFile::remove(other); });
        bool ok = true;
        QCOMPARE(refreshWith("full", 0, &ok), kRefreshNoRoom);
        QCOMPARE(ok, false);
        QFile skipped(state.path() + "/skipped");
        QVERIFY(!skipped.open(QIODevice::ReadOnly) || !skipped.readAll().contains("maker.list"));
    }

    // A password prompt nobody answers must not freeze the helper's other calls.
    void the_helper_answers_while_a_password_prompt_waits()
    {
        polkit.asked.clear();
        QDBusPendingCallWatcher download(QDBusConnection::sessionBus().asyncCall(callHelper("DownloadUpgrades"), 20000));
        QTRY_COMPARE(polkit.asked, QStringList{"org.roninos.hub.update 1"});
        QDBusMessage status = callHelper("JobStatus");
        status << QStringLiteral("nothing");
        QDBusPendingCallWatcher answer(QDBusConnection::sessionBus().asyncCall(status, 3000));
        QTRY_VERIFY_WITH_TIMEOUT(answer.isFinished(), 2000);
        QCOMPARE(answer.reply().type(), QDBusMessage::ReplyMessage);
        QVERIFY(!download.isFinished());
        // The prompt is refused: the waiting call gets its answer.
        polkit.answerWaiting(false);
        QTRY_VERIFY(download.isFinished());
        QCOMPARE(download.reply().type(), QDBusMessage::ErrorMessage);
        QCOMPARE(download.error().name(), QStringLiteral("org.roninos.Hub1.Error.NotAllowed"));
    }

    // audit of main 16d13ae: with /etc/dkms/no-autoinstall DKMS builds no module, yet the install
    // counted as done and asked for a restart. Nothing is installed: RoninHub says why, before polkit.
    void no_driver_install_while_dkms_is_set_to_build_nothing()
    {
        QTemporaryDir conf;
        QFile off(conf.path() + "/no-autoinstall");
        QVERIFY(off.open(QIODevice::WriteOnly));
        off.close();
        qputenv("RONINHUB_DKMS_CONF", QFile::encodeName(conf.path()));
        const auto unset = qScopeGuard([] { qunsetenv("RONINHUB_DKMS_CONF"); });   // also when a check fails
        polkit.asked.clear();
        QDBusMessage call = callHelper("InstallDriver");
        call << QStringLiteral("nvidia");
        QDBusPendingCallWatcher refused(QDBusConnection::sessionBus().asyncCall(call, 3000));
        QTRY_VERIFY_WITH_TIMEOUT(refused.isFinished(), 2000);
        QCOMPARE(refused.error().name(), QStringLiteral("org.roninos.Hub1.Error.DkmsAutoinstallOff"));
        QCOMPARE(refused.error().message(),
                 QStringLiteral("DKMS is set not to build drivers by itself (/etc/dkms/no-autoinstall), so the NVIDIA driver "
                                "wouldn't work. Remove that file to install it."));
        QVERIFY(polkit.asked.isEmpty());
    }

    // InstallDriver takes only the fixed driver names; anything else is refused before polkit.
    void install_driver_takes_only_known_drivers()
    {
        polkit.asked.clear();
        QDBusMessage bad = callHelper("InstallDriver");
        bad << QStringLiteral("nvidia; rm -rf /");
        QDBusPendingCallWatcher refused(QDBusConnection::sessionBus().asyncCall(bad, 3000));
        QTRY_VERIFY_WITH_TIMEOUT(refused.isFinished(), 2000);
        QCOMPARE(refused.error().name(), QStringLiteral("org.roninos.Hub1.Error.UnknownDriver"));
        QVERIFY(polkit.asked.isEmpty());
        QDBusMessage good = callHelper("InstallDriver");
        good << QStringLiteral("nvidia");
        QDBusPendingCallWatcher asked(QDBusConnection::sessionBus().asyncCall(good, 20000));
        QTRY_COMPARE(polkit.asked, QStringList{"org.roninos.hub.driver 1"});
        polkit.answerWaiting(false);
        QTRY_VERIFY(asked.isFinished());
        QCOMPARE(asked.error().name(), QStringLiteral("org.roninos.Hub1.Error.NotAllowed"));
        // someone who may do it and pressed Cancel was told they were not allowed (VM, 23 Dec)
        QCOMPARE(asked.error().message(), QStringLiteral("This needs an administrator's password, which wasn't given."));
    }

    // Log in without a password: the admin's permission for settings, then greetd's config.
    void set_autologin_needs_the_settings_action()
    {
        const QString config = state.path() + "/greetd.toml";
        QFile f(config);
        QVERIFY(f.open(QIODevice::WriteOnly));
        f.write("[default_session]\ncommand = \"greeter\"\nuser = \"_greetd\"\n");
        f.close();
        qputenv("RONINHUB_GREETD_CONFIG", QFile::encodeName(config));
        polkit.asked.clear();
        QDBusMessage call = callHelper("SetAutologin");
        call << true;
        QDBusPendingCallWatcher refused(QDBusConnection::sessionBus().asyncCall(call, 20000));
        QTRY_COMPARE(polkit.asked, QStringList{"org.roninos.hub.settings 1"});
        polkit.answerWaiting(false);
        QTRY_VERIFY(refused.isFinished());
        QCOMPARE(refused.error().name(), QStringLiteral("org.roninos.Hub1.Error.NotAllowed"));
        QVERIFY(f.open(QIODevice::ReadOnly));
        QVERIFY(!f.readAll().contains("initial_session"));
        f.close();
        QDBusPendingCallWatcher allowed(QDBusConnection::sessionBus().asyncCall(call, 20000));
        QTRY_COMPARE(polkit.asked.size(), 2);
        polkit.answerWaiting(true);
        QTRY_VERIFY(allowed.isFinished());
        QVERIFY2(!allowed.isError(), qPrintable(allowed.error().message()));
        QVERIFY(f.open(QIODevice::ReadOnly));
        QVERIFY(f.readAll().contains("[initial_session]"));
    }

    // The legacy NVIDIA driver installs in two apt runs (its pin first, so apt picks the older
    // branch), and the job ends only after the second one.
    void legacy_driver_installs_its_pin_first_in_one_job()
    {
        const QString log = state.path() + "/apt.log", apt = state.path() + "/apt-get";
        QFile script(apt);
        QVERIFY(script.open(QIODevice::WriteOnly));
        script.write(QStringLiteral("#!/bin/sh\necho \"$*\" >> %1\n").arg(log).toUtf8());
        script.close();
        script.setPermissions(QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner);
        qputenv("RONINHUB_APT_GET", QFile::encodeName(apt));
        fakeModules(true);
        QSignalSpy finished(service, &HubService::Finished);
        polkit.asked.clear();
        QDBusMessage call = callHelper("InstallDriver");
        call << QStringLiteral("nvidia-legacy");
        QDBusPendingCallWatcher started(QDBusConnection::sessionBus().asyncCall(call, 20000));
        QTRY_COMPARE(polkit.asked.size(), 1);
        polkit.answerWaiting(true);
        QTRY_VERIFY(started.isFinished());
        QVERIFY2(!started.isError(), qPrintable(started.error().message()));
        QTRY_COMPARE_WITH_TIMEOUT(finished.size(), 1, 10000);
        QVERIFY(finished.first().at(1).toBool());
        const QStringList runs = changeRuns(log);
        QCOMPARE(runs.size(), 4);
        QVERIFY2(runs[0].endsWith("install --no-remove -- roninos-nvidia-legacy-pin"), qPrintable(runs[0]));
        // 580 is downloaded while 620 is still in: a download that fails has removed nothing
        QVERIFY2(runs[1].contains(" -d ") && runs[1].endsWith("install --allow-downgrades --reinstall -- roninos-nvidia-legacy nvidia-kernel-dkms"), qPrintable(runs[1]));
        QVERIFY2(runs[2].endsWith("purge --allow-downgrades -- roninos-nvidia nvidia-kernel-open-dkms nvidia-powerd libnvidia-tileiras"), qPrintable(runs[2]));
        QVERIFY2(runs[3].endsWith("install --no-remove --allow-downgrades --reinstall -- roninos-nvidia-legacy nvidia-kernel-dkms"), qPrintable(runs[3]));
        // apt open in a terminal, or a check running: wait for the lock instead of failing
        QVERIFY2(runs[0].contains("DPkg::Lock::Timeout=120"), qPrintable(runs[0]));
        qunsetenv("RONINHUB_APT_GET");
    }

private:
    // The kernel's module folder: DKMS's build of the NVIDIA driver is there, or not.
    void fakeModules(bool built)
    {
        const QString modules = state.path() + "/modules";
        QDir(modules).removeRecursively();
        QDir().mkpath(modules + "/7.3.4+deb13-amd64/build/include");
        QDir().mkpath(modules + "/7.3.4+deb13-amd64/updates/dkms");
        if (built)
            for (const char *m : {"nvidia", "nvidia-modeset", "nvidia-drm", "nvidia-uvm"}) {
                QFile f(modules + "/7.3.4+deb13-amd64/updates/dkms/" + m + ".ko.xz");
                f.open(QIODevice::WriteOnly);
            }
        qputenv("RONINHUB_MODULES", QFile::encodeName(modules));
    }
    // The apt runs that change the system, without the simulations.
    static QStringList changeRuns(const QString &log)
    {
        QFile f(log);
        f.open(QIODevice::ReadOnly);
        QStringList out;
        for (const QString &line : QString::fromUtf8(f.readAll()).split('\n', Qt::SkipEmptyParts))
            if (!line.startsWith("-s "))
                out << line;
        return out;
    }
private slots:

    // Busy answers anyone, with no password: whether apt runs for some program right now (audit
    // 2026-12-15: "Restart now" couldn't see work another program had started).
    void busy_says_whether_apt_is_working_for_anyone()
    {
        const QString apt = state.path() + "/apt-get-slow";
        QFile script(apt);
        QVERIFY(script.open(QIODevice::WriteOnly | QIODevice::Truncate));
        script.write("#!/bin/sh\ncase \"$*\" in -s*) exit 0;; esac\nsleep 2\n");
        script.close();
        script.setPermissions(QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner);
        qputenv("RONINHUB_APT_GET", QFile::encodeName(apt));
        fakeModules(true);
        // -1: no answer
        auto busy = [&] {
            QDBusPendingCallWatcher w(QDBusConnection::sessionBus().asyncCall(callHelper("Busy"), 5000));
            QTest::qWaitFor([&] { return w.isFinished(); }, 6000);
            QDBusPendingReply<bool> r(w);
            return r.isValid() && !r.isError() ? int(r.value()) : -1;
        };
        QCOMPARE(busy(), 0);
        QSignalSpy finished(service, &HubService::Finished);
        polkit.asked.clear();
        QDBusMessage call = callHelper("InstallDriver");
        call << QStringLiteral("nvidia");
        QDBusPendingCallWatcher started(QDBusConnection::sessionBus().asyncCall(call, 20000));
        QTRY_COMPARE(polkit.asked.size(), 1);
        polkit.answerWaiting(true);
        QTRY_VERIFY(started.isFinished());
        QCOMPARE(busy(), 1);
        QTRY_COMPARE_WITH_TIMEOUT(finished.size(), 1, 20000);
        QCOMPARE(busy(), 0);
        qunsetenv("RONINHUB_APT_GET");
    }

    // At shutdown systemd sends SIGTERM to the helper alone (KillMode=mixed): it stops only once the
    // apt work running is done, so a shutdown never cuts dpkg off halfway (audit 18 Dec: it died at
    // once, and the 30 minutes it was given went unused).
    void a_shutdown_waits_for_the_apt_work_running()
    {
        const QString apt = state.path() + "/apt-get-slow2";
        QFile script(apt);
        QVERIFY(script.open(QIODevice::WriteOnly | QIODevice::Truncate));
        script.write("#!/bin/sh\ncase \"$*\" in -s*) exit 0;; esac\nsleep 2\n");
        script.close();
        script.setPermissions(QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner);
        qputenv("RONINHUB_APT_GET", QFile::encodeName(apt));
        fakeModules(true);
        // nothing running: it stops at once
        int stopped = 0;
        service->stopWhenIdle([&] { ++stopped; });
        QCOMPARE(stopped, 1);
        QSignalSpy finished(service, &HubService::Finished);
        polkit.asked.clear();
        QDBusMessage call = callHelper("InstallDriver");
        call << QStringLiteral("nvidia");
        QDBusPendingCallWatcher started(QDBusConnection::sessionBus().asyncCall(call, 20000));
        QTRY_COMPARE(polkit.asked.size(), 1);
        polkit.answerWaiting(true);
        QTRY_VERIFY(started.isFinished());
        stopped = 0;
        service->stopWhenIdle([&] { ++stopped; });
        QTest::qWait(500);
        QCOMPARE(stopped, 0);                       // apt is still working
        // nothing new starts once the PC is shutting down: it would push the stop back
        QDBusMessage more = callHelper("InstallDriver");
        more << QStringLiteral("nvidia");
        QDBusPendingCallWatcher refusedCall(QDBusConnection::sessionBus().asyncCall(more, 5000));
        QTRY_VERIFY(refusedCall.isFinished());
        QVERIFY(refusedCall.isError());
        QVERIFY2(refusedCall.error().name().endsWith(QLatin1String("ShuttingDown")), qPrintable(refusedCall.error().name()));
        QTRY_COMPARE_WITH_TIMEOUT(finished.size(), 1, 20000);
        QTRY_COMPARE_WITH_TIMEOUT(stopped, 1, 3000);   // and then it stops, once
        QTest::qWait(1500);
        QCOMPARE(stopped, 1);
        qunsetenv("RONINHUB_APT_GET");
    }

    // A fake apt-get: simulations print `sim`, --print-uris prints one file, every call is logged.
    QString fakeApt(const QString &sim, const QString &uris = QStringLiteral("'http://x/bash_5.3_amd64.deb' bash_5.3_amd64.deb 1234 SHA256:0"))
    {
        const QString apt = state.path() + "/apt-get";
        QFile script(apt);
        script.open(QIODevice::WriteOnly | QIODevice::Truncate);
        script.write(QStringLiteral("#!/bin/sh\necho \"$*\" >> %1/apt.log\n"
                                    "case \"$*\" in -s*) printf '%2\\n';; *--print-uris*) printf '%3\\n';; esac\n")
                         .arg(state.path(), sim, uris).toUtf8());
        script.close();
        script.setPermissions(QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner);
        QFile::remove(state.path() + "/apt.log");
        qputenv("RONINHUB_APT_GET", QFile::encodeName(apt));
        QDir().mkpath(state.path() + "/lists");
        QFile list(state.path() + "/lists/deb.roninos.org_dists_trixie_InRelease");
        list.open(QIODevice::WriteOnly);
        list.write("x");
        qputenv("RONINHUB_APT_LISTS", QFile::encodeName(state.path() + "/lists"));
        return apt;
    }
    static QString text(const QString &path)
    {
        QFile f(path);
        f.open(QIODevice::ReadOnly);
        return QString::fromUtf8(f.readAll());
    }

    // The download stages what the restart installs: the batch, its size, the apt options and
    // the package lists as they were, so a refresh in between can't change the batch.
    void download_stages_the_batch_for_the_restart()
    {
        fakeApt("Inst bash [5.2] (5.3 Debian:13 [amd64])");
        QSignalSpy finished(service, &HubService::Finished);
        polkit.asked.clear();
        QDBusPendingCallWatcher started(QDBusConnection::sessionBus().asyncCall(callHelper("DownloadUpgrades"), 20000));
        QTRY_COMPARE(polkit.asked.size(), 1);
        polkit.answerWaiting(true);
        QTRY_VERIFY(started.isFinished());
        QVERIFY2(!started.isError(), qPrintable(started.error().message()));
        QTRY_COMPARE_WITH_TIMEOUT(finished.size(), 1, 10000);
        QVERIFY(finished.first().at(1).toBool());
        QCOMPARE(text(state.path() + "/staged"), QStringLiteral("bash 5.3\n"));
        QCOMPARE(text(state.path() + "/staged-size").trimmed(), QStringLiteral("1234"));
        QCOMPARE(text(state.path() + "/staged-command").trimmed(), QStringLiteral("full-upgrade"));
        QVERIFY(text(state.path() + "/staged-options").split('\n').contains("Dir::State::Lists=" + state.path() + "/staged-lists"));
        QVERIFY(QFile::exists(state.path() + "/staged-lists/deb.roninos.org_dists_trixie_InRelease"));
        QVERIFY2(text(state.path() + "/apt.log").contains("--no-remove"), qPrintable(text(state.path() + "/apt.log")));
        qunsetenv("RONINHUB_APT_GET");
        qunsetenv("RONINHUB_APT_LISTS");
    }

    // The download can fill the disk, and then nothing of the update could be written down for the restart: it counted
    // as done, no restart was offered, and nobody said why.
    void an_update_there_is_no_room_to_get_ready_is_no_success()
    {
        QFile script(fakeApt("Inst bash [5.2] (5.3 Debian:13 [amd64])"));
        QVERIFY(script.open(QIODevice::Append));
        script.write("case \"$*\" in *\"-y -d \"*) sleep 1;; esac\n");
        script.close();
        QFile::remove(state.path() + "/staged");
        struct rlimit before {};
        QCOMPARE(::getrlimit(RLIMIT_FSIZE, &before), 0);
        const auto onFull = ::signal(SIGXFSZ, SIG_IGN);
        const auto roomAgain = qScopeGuard([&] {
            ::setrlimit(RLIMIT_FSIZE, &before);
            ::signal(SIGXFSZ, onFull);
        });
        QSignalSpy finished(service, &HubService::Finished);
        polkit.asked.clear();
        QDBusPendingCallWatcher started(QDBusConnection::sessionBus().asyncCall(callHelper("DownloadUpgrades"), 20000));
        QTRY_COMPARE(polkit.asked.size(), 1);
        polkit.answerWaiting(true);
        QTRY_VERIFY(started.isFinished());
        QVERIFY2(!started.isError(), qPrintable(started.error().message()));
        const struct rlimit full{0, before.rlim_max};   // no file takes one byte more
        QCOMPARE(::setrlimit(RLIMIT_FSIZE, &full), 0);
        QTRY_COMPARE_WITH_TIMEOUT(finished.size(), 1, 10000);
        ::setrlimit(RLIMIT_FSIZE, &before);
        QCOMPARE(QFileInfo(state.path() + "/staged").size(), 0);
        QVERIFY(!finished.first().at(1).toBool());
        QCOMPARE(finished.first().at(2).toString(), QStringLiteral("Couldn't get the update ready. Make some space on the disk, then try again."));
        qunsetenv("RONINHUB_APT_GET");
        qunsetenv("RONINHUB_APT_LISTS");
    }

    // review of #52: the sources of the update already staged were deleted before the new ones were
    // moved in place; when that move failed, the staged update stayed without its sources
    void a_download_that_cannot_place_its_sources_keeps_the_staged_ones()
    {
        const QString sources = state.path() + "/staged-sources.d";
        const auto put = [](const QString &path, const QByteArray &data) {
            QFile f(path);
            QVERIFY(f.open(QIODevice::WriteOnly | QIODevice::Truncate));
            f.write(data);
        };
        const QString apt = fakeApt("Inst bash [5.2] (5.3 Debian:13 [amd64])");
        QFile script(apt);
        QVERIFY(script.open(QIODevice::Append));
        // the copy is gone when the download ends: the move fails
        script.write("case \"$*\" in *\"-y -d \"*) rm -rf '" + QFile::encodeName(sources) + ".new';; esac\n");
        script.close();
        QTemporaryDir list;
        qputenv("RONINHUB_SOURCES_DIR", QFile::encodeName(list.path()));
        put(list.filePath("skipped.list"), "deb http://127.0.0.1:9/skipped ./\n");
        put(list.filePath("kept.list"), "deb http://127.0.0.1:9/kept ./\n");
        put(state.path() + "/skipped", QFile::encodeName(list.filePath("skipped.list")) + "\tcouldn't be reached\n");
        QVERIFY(QDir().mkpath(sources));
        put(sources + "/earlier.list", "deb http://127.0.0.1:9/earlier ./\n");
        put(state.path() + "/staged", "earlier 1\n");
        QSignalSpy finished(service, &HubService::Finished);
        polkit.asked.clear();
        QDBusPendingCallWatcher started(QDBusConnection::sessionBus().asyncCall(callHelper("DownloadUpgrades"), 20000));
        QTRY_COMPARE(polkit.asked.size(), 1);
        polkit.answerWaiting(true);
        QTRY_VERIFY(started.isFinished());
        QVERIFY2(!started.isError(), qPrintable(started.error().message()));
        QTRY_COMPARE_WITH_TIMEOUT(finished.size(), 1, 10000);
        QVERIFY(!finished.first().at(1).toBool());
        QCOMPARE(text(state.path() + "/staged"), QStringLiteral("earlier 1\n"));
        QVERIFY(QFile::exists(sources + "/earlier.list"));
        QVERIFY(!QFile::exists(sources + ".old"));
        QVERIFY(!QFile::exists(state.path() + "/staged.old"));
        QDir(sources).removeRecursively();
        QFile::remove(state.path() + "/skipped");
        QFile::remove(state.path() + "/staged");
        qunsetenv("RONINHUB_SOURCES_DIR");
        qunsetenv("RONINHUB_APT_GET");
        qunsetenv("RONINHUB_APT_LISTS");
    }

    // review of #52: "Remove that source to install it here", and once removed the same refusal
    // came back: its downloaded lists were still there until the next refresh
    void removing_a_source_removes_its_lists_and_nobody_elses()
    {
        QTemporaryDir list, lists;
        qputenv("RONINHUB_SOURCES_DIR", QFile::encodeName(list.path()));
        qputenv("RONINHUB_APT_LISTS", QFile::encodeName(lists.path()));
        const auto unset = qScopeGuard([] { qunsetenv("RONINHUB_SOURCES_DIR"); qunsetenv("RONINHUB_APT_LISTS"); });
        const auto put = [](const QString &path, const QByteArray &data) {
            QFile f(path);
            QVERIFY(f.open(QIODevice::WriteOnly | QIODevice::Truncate));
            f.write(data);
        };
        put(list.filePath("gone.list"), "deb http://x.example/apt ./\ndeb http://shared.example/apt stable main\n");
        put(list.filePath("stays.list"), "deb http://x.example/apt/extra ./\ndeb http://shared.example/apt/ testing main\n");
        const QStringList gone{"x.example_apt_._InRelease", "x.example_apt_._Packages"};
        const QStringList stay{"lock", "shared.example_apt_dists_stable_InRelease", "x.example_apt-two_._Packages",
                               "x.example_apt_extra_._Packages"};
        for (const QString &f : gone + stay)
            put(lists.filePath(f), "x");
        polkit.asked.clear();
        QDBusMessage m = callHelper("RemoveSource");
        m << list.filePath("gone.list");
        QDBusPendingCallWatcher w(QDBusConnection::sessionBus().asyncCall(m, 20000));
        QTRY_COMPARE(polkit.asked.size(), 1);
        polkit.answerWaiting(true);
        QTRY_VERIFY(w.isFinished());
        QVERIFY2(!w.isError(), qPrintable(w.error().message()));
        QVERIFY(!QFile::exists(list.filePath("gone.list")));
        QCOMPARE(QDir(lists.path()).entryList(QDir::Files, QDir::Name), stay);
    }

    // A power cut while an update was being staged over an earlier one left the earlier one's list with this one's options,
    // and the restart installed that: the list goes first and comes back last, as the kernel saw it.
    void an_update_staged_over_another_takes_its_list_away_first()
    {
        const auto put = [](const QString &path, const QByteArray &data) {
            QFile f(path);
            QVERIFY(f.open(QIODevice::WriteOnly | QIODevice::Truncate));
            f.write(data);
        };
        const QStringList parts{"staged", "staged-lists", "staged-options", "staged-size", "staged-command", "staged-sources.d"};
        fakeApt("Inst bash [5.2] (5.3 Debian:13 [amd64])");
        QTemporaryDir list;
        qputenv("RONINHUB_SOURCES_DIR", QFile::encodeName(list.path()));
        const auto clean = qScopeGuard([&] {
            for (const QString &p : parts) {
                QFile::remove(state.path() + QLatin1Char('/') + p);
                QDir(state.path() + QLatin1Char('/') + p).removeRecursively();
            }
            QFile::remove(state.path() + "/skipped");
            qunsetenv("RONINHUB_SOURCES_DIR");
            qunsetenv("RONINHUB_APT_GET");
            qunsetenv("RONINHUB_APT_LISTS");
        });
        // one source is left out, so the update takes a copy of the others along
        put(list.filePath("skipped.list"), "deb http://127.0.0.1:9/skipped ./\n");
        put(list.filePath("kept.list"), "deb http://127.0.0.1:9/kept ./\n");
        put(state.path() + "/skipped", QFile::encodeName(list.filePath("skipped.list")) + "\tcouldn't be reached\n");
        QVERIFY(QDir().mkpath(state.path() + "/staged-sources.d"));
        QVERIFY(QDir().mkpath(state.path() + "/staged-lists"));
        put(state.path() + "/staged", "earlier 1\n");
        put(state.path() + "/staged-options", "earlier\n");
        put(state.path() + "/staged-size", "1\n");
        put(state.path() + "/staged-command", "install\n");
        const int watch = ::inotify_init1(IN_NONBLOCK | IN_CLOEXEC);
        QVERIFY(watch >= 0);
        const auto unwatch = qScopeGuard([&] { ::close(watch); });
        QVERIFY(::inotify_add_watch(watch, QFile::encodeName(state.path()).constData(), IN_CREATE | IN_DELETE | IN_MODIFY | IN_MOVED_FROM | IN_MOVED_TO) >= 0);
        QSignalSpy finished(service, &HubService::Finished);
        polkit.asked.clear();
        QDBusPendingCallWatcher started(QDBusConnection::sessionBus().asyncCall(callHelper("DownloadUpgrades"), 20000));
        QTRY_COMPARE(polkit.asked.size(), 1);
        polkit.answerWaiting(true);
        QTRY_VERIFY(started.isFinished());
        QVERIFY2(!started.isError(), qPrintable(started.error().message()));
        QTRY_COMPARE_WITH_TIMEOUT(finished.size(), 1, 10000);
        QVERIFY2(finished.first().at(1).toBool(), qPrintable(finished.first().at(2).toString()));
        QStringList seen;   // "-name" gone, "+name" there or written
        alignas(struct inotify_event) char buffer[1 << 16];
        for (ssize_t n; (n = ::read(watch, buffer, sizeof buffer)) > 0;)
            for (const char *at = buffer; at < buffer + n;) {
                const auto *e = reinterpret_cast<const struct inotify_event *>(at);
                const QString name = e->len ? QFile::decodeName(e->name) : QString();
                if (parts.contains(name))
                    seen << QString(QLatin1Char(e->mask & (IN_DELETE | IN_MOVED_FROM) ? '-' : '+') + name);
                at += sizeof(struct inotify_event) + e->len;
            }
        const QByteArray order = seen.join(' ').toUtf8();
        for (const QString &p : parts)
            QVERIFY2(seen.contains(QString(QLatin1Char('+') + p)), order.constData());
        QVERIFY2(seen.first() == QLatin1String("-staged"), order.constData());
        QVERIFY2(seen.indexOf(QStringLiteral("+staged")) == seen.size() - 1, order.constData());
        QCOMPARE(text(state.path() + "/staged"), QStringLiteral("bash 5.3\n"));
        QVERIFY(!QFile::exists(state.path() + "/staged.old"));
    }

    // At shutdown only installs are waited for: a download (an update staged for the restart) is
    // cut off at once, and the next try downloads again (audit 18 Dec)
    void a_shutdown_does_not_wait_for_a_download()
    {
        const QString apt = fakeApt("Inst bash [5.2] (5.3 Debian:13 [amd64])");
        QFile script(apt);
        QVERIFY(script.open(QIODevice::Append));
        script.write("case \"$*\" in *\"-y -d \"*) sleep 15;; esac\n");
        script.close();
        QFile::remove(state.path() + "/staged");   // the one an earlier test staged
        QSignalSpy finished(service, &HubService::Finished);
        polkit.asked.clear();
        QDBusPendingCallWatcher started(QDBusConnection::sessionBus().asyncCall(callHelper("DownloadUpgrades"), 20000));
        QTRY_COMPARE(polkit.asked.size(), 1);
        polkit.answerWaiting(true);
        QTRY_VERIFY(started.isFinished());
        QVERIFY2(!started.isError(), qPrintable(started.error().message()));
        QTRY_VERIFY(text(state.path() + "/apt.log").contains("-y -d"));
        int stopped = 0;
        QElapsedTimer t;
        t.start();
        service->stopWhenIdle([&] { ++stopped; });
        QTRY_COMPARE_WITH_TIMEOUT(stopped, 1, 3000);
        QVERIFY2(t.elapsed() < 3000, "it waited for the download");
        QTRY_COMPARE_WITH_TIMEOUT(finished.size(), 1, 5000);   // the download was cut, not left running
        QVERIFY(!finished.first().at(1).toBool());
        QVERIFY(!QFile::exists(state.path() + "/staged"));
        qunsetenv("RONINHUB_APT_GET");
        qunsetenv("RONINHUB_APT_LISTS");
    }

    // Only someone at the computer may list the updates (polkit, no password): not another
    // user's background program, not a remote session.
    void listing_updates_asks_polkit_without_user_interaction()
    {
        fakeApt("Inst bash [5.2] (5.3 Debian:13 [amd64])");
        polkit.asked.clear();
        polkit.allowNow.clear();
        QDBusPendingCallWatcher refused(QDBusConnection::sessionBus().asyncCall(callHelper("ListUpgrades"), 20000));
        QTRY_VERIFY_WITH_TIMEOUT(refused.isFinished(), 20000);
        QCOMPARE(polkit.asked, QStringList{"org.roninos.hub.list-updates 0"});
        QVERIFY(refused.isError());
        QCOMPARE(refused.error().name(), QStringLiteral("org.roninos.Hub1.Error.NotAllowed"));
        polkit.allowNow = {"org.roninos.hub.list-updates"};
        QDBusPendingCallWatcher allowed(QDBusConnection::sessionBus().asyncCall(callHelper("ListUpgrades"), 20000));
        QTRY_VERIFY_WITH_TIMEOUT(allowed.isFinished(), 20000);
        QVERIFY2(!allowed.isError(), qPrintable(allowed.error().message()));
        QDBusPendingReply<QList<UpgradeInfo>> list(allowed);
        QCOMPARE(list.value().size(), 1);
        QCOMPARE(list.value().first().name, QStringLiteral("bash"));
        qunsetenv("RONINHUB_APT_GET");
        qunsetenv("RONINHUB_APT_LISTS");
    }

    // A check apt could not finish is an error, never "no updates", and it is not kept: the next
    // question asks apt again.
    void a_failed_check_is_an_error_and_is_not_kept()
    {
        polkit.allowNow = {"org.roninos.hub.list-updates"};
        const QString apt = fakeApt("Inst bash [5.2] (5.3 Debian:13 [amd64])");
        QFile broken(apt);
        QVERIFY(broken.open(QIODevice::WriteOnly | QIODevice::Truncate));
        broken.write("#!/bin/sh\necho 'E: Could not get lock /var/lib/dpkg/lock-frontend'\nexit 100\n");
        broken.close();
        QTest::qWait(20);              // a new file in the lists, as apt's refresh adds: a new stamp,
        QFile list(state.path() + "/lists/deb.roninos.org_dists_trixie-backports_InRelease");
        QVERIFY(list.open(QIODevice::WriteOnly));   // so nothing is answered from an earlier cache
        list.write("x");
        list.close();
        // the helper runs in this process: ask without blocking, so it can answer
        QDBusPendingCallWatcher failed(QDBusConnection::sessionBus().asyncCall(callHelper("ListUpgrades"), 20000));
        QTRY_VERIFY_WITH_TIMEOUT(failed.isFinished(), 20000);
        QVERIFY(failed.isError());
        QCOMPARE(failed.error().name(), QStringLiteral("org.roninos.Hub1.Error.CheckFailed"));
        fakeApt("Inst bash [5.2] (5.3 Debian:13 [amd64])");   // same lists (same stamp), apt works again
        QDBusPendingCallWatcher ok(QDBusConnection::sessionBus().asyncCall(callHelper("ListUpgrades"), 20000));
        QTRY_VERIFY_WITH_TIMEOUT(ok.isFinished(), 20000);
        QVERIFY2(!ok.isError(), qPrintable(ok.error().message()));
        QVERIFY2(text(state.path() + "/apt.log").contains("-s"), qPrintable(text(state.path() + "/apt.log")));
        qunsetenv("RONINHUB_APT_GET");
        qunsetenv("RONINHUB_APT_LISTS");
    }

    // Asks the real helper over the bus and says yes when it asks polkit.
    std::unique_ptr<QDBusPendingCallWatcher> askFor(const char *method, const QString &package)
    {
        QDBusMessage call = callHelper(method);
        call << package;
        polkit.asked.clear();
        auto w = std::make_unique<QDBusPendingCallWatcher>(QDBusConnection::sessionBus().asyncCall(call, 20000));
        QTest::qWaitFor([&] { return w->isFinished() || !polkit.asked.isEmpty(); }, 10000);
        polkit.answerWaiting(true);
        QTest::qWaitFor([&] { return w->isFinished(); }, 10000);
        return w;
    }
    // apt's lists: a source RoninOS signed, and one a .deb added that says it is RoninOS
    void extrasReady(const QString &sim, const QByteArray &list = {}, const QByteArray &dpkg = {})
    {
        fakeApt(sim);
        const QString lists = state.path() + "/extra-lists";
        QDir().mkpath(lists);
        QFile::setPermissions(state.path(), QFile::permissions(state.path()) | QFile::ReadGroup | QFile::ExeGroup | QFile::ReadOther | QFile::ExeOther);
        const auto put = [](const QString &path, const QByteArray &data) {
            QFile::remove(path);
            QFile f(path);
            if (f.open(QIODevice::WriteOnly))
                f.write(data);
            f.close();
            f.setPermissions(QFile::ReadOwner | QFile::WriteOwner | QFile::ReadGroup | QFile::ReadOther);
        };
        const auto bytes = [](const QString &path) { QFile f(path); return f.open(QIODevice::ReadOnly) ? f.readAll() : QByteArray(); };
        put(lists + "/ours.example_InRelease", bytes(FIXTURES "/signed/roninos_InRelease"));
        put(lists + "/ours.example_Packages", "x");
        put(lists + "/evil.example_InRelease", bytes(FIXTURES "/signed/other_InRelease"));
        put(lists + "/evil.example_Packages", "x");
        put(state.path() + "/ring.pgp", bytes(FIXTURES "/signed/roninos-test.pgp"));
        put(state.path() + "/extras.json", list.isEmpty() ? bytes(SHIPPED_DATA "/extra-packages.json") : list);
        put(state.path() + "/dpkg-status", dpkg);
        qputenv("RONINHUB_APT_LISTS", QFile::encodeName(lists));
        qputenv("RONINHUB_RONINOS_KEYRING", QFile::encodeName(state.path() + "/ring.pgp"));
        qputenv("RONINHUB_DPKG_STATUS", QFile::encodeName(state.path() + "/dpkg-status"));
        service->setExtraPackagesFile(state.path() + "/extras.json");
    }
    void extrasDone()
    {
        for (const char *v : {"RONINHUB_APT_GET", "RONINHUB_APT_LISTS", "RONINHUB_RONINOS_KEYRING", "RONINHUB_DPKG_STATUS", "RONINHUB_EXTRA_PACKAGES"})
            qunsetenv(v);
        service->setExtraPackagesFile(QLatin1String(kExtraPackagesFile));
    }
    static QByteArray dpkgHas(const QStringList &packages)
    {
        QByteArray out;
        for (const QString &p : packages)
            out += "Package: " + p.section(':', 0, 0).toUtf8() + "\nStatus: install ok installed\nArchitecture: "
                 + (p.contains(':') ? p.section(':', 1).toUtf8() : QByteArray("amd64")) + "\nVersion: 1\n\n";
        return out;
    }
    QString aptLog() { return text(state.path() + "/apt.log"); }

    // With no room RoninOS's lists can't be checked, so its apps aren't in the catalogue: it's the disk, not the app
    void an_unknown_app_on_a_full_disk_says_so()
    {
        extrasReady("Inst wtype [] (0.4 Debian:13 [amd64])");
        for (const char *method : {"InstallDeb", "RemoveDeb"})
            QCOMPARE(askFor(method, "cowsay")->error().message(), QStringLiteral("cowsay isn't a RoninOS app."));
        const QByteArray lists = qgetenv("RONINHUB_APT_LISTS");
        const auto back = qScopeGuard([&] { lists.isNull() ? qunsetenv("RONINHUB_APT_LISTS") : qputenv("RONINHUB_APT_LISTS", lists); });
        qputenv("RONINHUB_APT_LISTS", "/proc/sys/fs");   // a file system with no room, ever
        QCOMPARE(QStorageInfo("/proc/sys/fs").bytesAvailable(), qint64(0));
        for (const char *method : {"InstallDeb", "RemoveDeb"}) {
            const auto refused = askFor(method, "cowsay");
            QCOMPARE(refused->error().message(), QStringLiteral("There isn't enough free space. Free up some space and try again."));
            QCOMPARE(refused->error().name(), QStringLiteral("org.roninos.Hub1.Error.NoRoom"));
            QVERIFY(polkit.asked.isEmpty());
        }
        extrasDone();
    }

    // What a plugin needs: a package of the shipped list, named exactly, and never at the cost of another.
    void a_plugins_program_is_only_one_on_the_list()
    {
        extrasReady("Inst wtype [] (0.4 Debian:13 [amd64])");
        // the environment says nothing here
        QFile mine(state.path() + "/mine.json");
        QVERIFY(mine.open(QIODevice::WriteOnly));
        mine.write("{\"plugins\":[{\"package\":\"cowsay\",\"names\":[\"x\"],\"why\":\"x\"}],\"apps\":[]}");
        mine.close();
        qputenv("RONINHUB_EXTRA_PACKAGES", QFile::encodeName(mine.fileName()));
        QCOMPARE(askFor("InstallDeb", "cowsay")->error().name(), QStringLiteral("org.roninos.Hub1.Error.NotAnApp"));
        QVERIFY(polkit.asked.isEmpty());
        for (const char *bad : {"wtype:i386", "wtype=1", "wtype/trixie", "wtype+", "wtype-", "-wtype", "wtyp*", "wtype ", "vkbasalt:i386", ""}) {
            const auto refused = askFor("InstallDeb", QString::fromLatin1(bad));
            QVERIFY2(refused->isError(), bad);
            QVERIFY2(polkit.asked.isEmpty(), bad);
        }
        QVERIFY2(aptLog().isEmpty(), qPrintable(aptLog()));
        QSignalSpy finished(service, &HubService::Finished);
        const auto ok = askFor("InstallDeb", "wtype");
        QVERIFY2(!ok->isError(), qPrintable(ok->error().message()));
        QCOMPARE(polkit.asked.size(), 1);
        QTRY_COMPARE_WITH_TIMEOUT(finished.size(), 1, 10000);
        QVERIFY2(aptLog().contains("-y install --no-remove --install-recommends -- wtype\n"), qPrintable(aptLog()));
        // on the list, but something would go for it
        extrasReady("Inst wtype [] (0.4 Debian:13 [amd64])\\nRemv firefox [140]");
        const auto removes = askFor("InstallDeb", "wtype");
        QCOMPARE(removes->error().name(), QStringLiteral("org.roninos.Hub1.Error.WouldRemove"));
        QVERIFY2(removes->error().message().contains("would remove firefox"), qPrintable(removes->error().message()));
        QVERIFY2(!aptLog().contains("-y install"), qPrintable(aptLog()));
        // on the list, but the system has it: nothing to install, and nobody gets to upgrade it by itself
        extrasReady("Inst coreutils [1] (2 Debian:13 [amd64])", {}, dpkgHas({"coreutils", "gamescope", "vkbasalt"}));
        const auto here = askFor("InstallDeb", "coreutils");
        QCOMPARE(here->error().name(), QStringLiteral("org.roninos.Hub1.Error.NotAnApp"));
        QCOMPARE(askFor("InstallDeb", "gamescope")->error().message(), QStringLiteral("gamescope is already installed."));
        QVERIFY(polkit.asked.isEmpty());
        QVERIFY2(aptLog().isEmpty(), qPrintable(aptLog()));
        extrasDone();
    }

    // As on Debian, an app comes with what it recommends (owner 25 Dec); but that never stops it: neither when
    // it can't live with what is there, nor when it can't be downloaded.
    void what_an_app_recommends_never_stops_it()
    {
        const auto apt = [this](const QByteArray &cases) {
            extrasReady("Inst wtype [] (0.4 Debian:13 [amd64])");
            QFile script(state.path() + "/apt-get");
            QVERIFY(script.open(QIODevice::WriteOnly | QIODevice::Truncate));
            script.write("#!/bin/sh\necho \"$*\" >> " + QFile::encodeName(state.path() + "/apt.log") + "\ncase \"$*\" in\n" + cases + "esac\nexit 0\n");
            script.close();
            QVERIFY(script.setPermissions(QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner));
            qputenv("RONINHUB_APT_GET", QFile::encodeName(script.fileName()));
        };
        const auto install = [this](QString *message) {
            QSignalSpy finished(service, &HubService::Finished);
            const auto w = askFor("InstallDeb", "wtype");
            if (w->isError())
                return *message = w->error().name(), false;
            QTest::qWaitFor([&] { return finished.size() == 1; }, 10000);
            return finished.size() == 1 && (*message = finished.first().at(2).toString(), finished.first().at(1).toBool());
        };
        QString message;
        const QString with = "-y install --no-remove --install-recommends -- wtype\n", alone = "-y install --no-remove --no-install-recommends -- wtype\n";
        // with it something would go, or apt can't work it out: the app alone, and the person knows
        for (const char *problem : {"echo 'Remv firefox [140]'", "exit 100"}) {
            apt("-s*--install-recommends*) " + QByteArray(problem) + ";;\n");
            QVERIFY2(install(&message), qPrintable(message));
            QVERIFY2(message.contains("wtype is installed, without some extra software it recommends"), qPrintable(message));
            QVERIFY2(aptLog().contains(alone) && !aptLog().contains(with), qPrintable(aptLog()));
        }
        // it can't be downloaded: the app alone after it, in the same job, and the person knows
        apt("-s*) ;;\n*--install-recommends*) echo 'E: Failed to fetch http://x/extra.deb  404  Not Found'; exit 100;;\n");
        QVERIFY2(install(&message), qPrintable(message));
        QVERIFY2(aptLog().contains(with) && aptLog().indexOf(alone) > aptLog().indexOf(with), qPrintable(aptLog()));
        QVERIFY2(message.contains("wtype is installed, but some extra software it recommends"), qPrintable(message));
        // the app itself can't: it fails, having tried both
        apt("-s*) ;;\n*) echo 'E: Failed to fetch http://x/wtype.deb  404  Not Found'; exit 100;;\n");
        QVERIFY(!install(&message));
        QVERIFY2(message.contains("Couldn't install wtype"), qPrintable(message));
        QCOMPARE(aptLog().count(" install --no-remove "), 2);
        extrasDone();
    }

private:
    bool cancelFrom(const QDBusConnection &bus, const QString &job)
    {
        QDBusMessage call = callHelper("Cancel");
        call << job;
        QDBusPendingReply<bool> reply = bus.asyncCall(call, 5000);
        QDBusPendingCallWatcher w(reply);
        QTest::qWaitFor([&] { return w.isFinished(); }, 5000);
        return !reply.isError() && reply.value();
    }
    void aptScript(const QByteArray &cases)
    {
        QFile script(state.path() + "/apt-get");
        QVERIFY(script.open(QIODevice::WriteOnly | QIODevice::Truncate));
        script.write("#!/bin/sh\necho \"$*\" >> " + QFile::encodeName(state.path() + "/apt.log") + "\ncase \"$*\" in\n" + cases + "esac\nexit 0\n");
        script.close();
        QVERIFY(script.setPermissions(QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner));
        qputenv("RONINHUB_APT_GET", QFile::encodeName(script.fileName()));
    }
private slots:
    // apt can say what would go with the disk full, and dpkg then has no room to do it: waiting doesn't help. For an app
    // and for a program RoninHub added, which goes another way.
    void a_removal_with_no_room_says_so()
    {
        const auto done = qScopeGuard([this] { QFile::remove(state.path() + "/added/wtype"); extrasDone(); });
        const auto remove = [this](const QString &name, const QByteArray &problem) {
            extrasReady({}, {}, dpkgHas({"firefox", "wtype"}));
            QDir().mkpath(state.path() + "/added");
            QFile added(state.path() + "/added/wtype");
            if (added.open(QIODevice::WriteOnly))
                added.write("wtype\n");
            added.close();
            aptScript("-s*) echo 'Remv " + name.toUtf8() + " [1]';;\n*remove*) echo '" + problem + "'; exit 100;;\n");
            QSignalSpy finished(service, &HubService::Finished);
            const auto w = askFor("RemoveDeb", name);
            if (w->isError())
                return "refused: " + w->error().message();
            QTest::qWaitFor([&] { return finished.size() == 1; }, 10000);
            return finished.size() == 1 && !finished.first().at(1).toBool() ? finished.first().at(2).toString() : QStringLiteral("no failure");
        };
        const QByteArray full = "unable to fill /var/lib/dpkg/updates/tmp.i with padding: No space left on device";
        for (const char *name : {"firefox", "wtype"}) {
            const QString said = remove(name, full), other = remove(name, "dpkg: error processing package");
            QVERIFY2(aptLog().contains("-y remove -- " + QLatin1String(name)), qPrintable(aptLog()));
            QVERIFY2(said.startsWith("Couldn't remove ") && said.endsWith(". There isn't enough free space. Free up some space and try again."), qPrintable(said));
            QVERIFY2(other.startsWith("Couldn't remove ") && other.endsWith(". Try again later."), qPrintable(other));
        }
    }

    // Review 25 Dec: a .deb can be cancelled while it downloads, by whoever asked for it; never once dpkg may be at work.
    void a_deb_is_cancelled_only_while_it_downloads()
    {
        const QDBusConnection mine = QDBusConnection::sessionBus(), other = QDBusConnection::connectToBus(QDBusConnection::SessionBus, "someone-else");
        const auto forget = qScopeGuard([this] { QDBusConnection::disconnectFromBus("someone-else"); extrasDone(); });
        const auto installs = [this] { return aptLog().count(" -y install ") - aptLog().count(" --download-only -y install "); };
        QString job;
        const auto start = [&](const QByteArray &cases) {
            extrasReady("Inst wtype [] (0.4 Debian:13 [amd64])");
            aptScript("-s*) ;;\n" + cases);
            const auto w = askFor("InstallDeb", "wtype");
            job = w->isError() ? QString() : QDBusPendingReply<QString>(*w).value();
            return !job.isEmpty();
        };
        {
            QSignalSpy finished(service, &HubService::Finished), can(service, &HubService::Cancellable);
            QVERIFY(start("*--download-only*) exec sleep 30;;\n"));
            QCOMPARE(can.size(), 1);
            QTRY_VERIFY(aptLog().contains(" --download-only -y install --no-remove --install-recommends -- wtype\n"));
            QVERIFY(!cancelFrom(other, job));
            QVERIFY(!cancelFrom(mine, job + "0"));
            QVERIFY(finished.isEmpty());
            QVERIFY(cancelFrom(mine, job));
            QTRY_COMPARE_WITH_TIMEOUT(finished.size(), 1, 5000);
            QCOMPARE(finished.first().at(1).toBool(), false);
            QCOMPARE(finished.first().at(2).toString(), QString());   // no failure to tell of
            QVERIFY(!cancelFrom(mine, job));
            QCOMPARE(installs(), 0);
        }
        {   // asked for as the download ends well: it isn't installed either
            QSignalSpy finished(service, &HubService::Finished);
            QVERIFY(start("*--download-only*) trap '' TERM; sleep 1;;\n"));
            QTRY_VERIFY(aptLog().contains("--download-only"));
            QTest::qWait(300);
            QVERIFY(cancelFrom(mine, job));
            QTRY_COMPARE_WITH_TIMEOUT(finished.size(), 1, 5000);
            QCOMPARE(finished.first().at(1).toBool(), false);
            QCOMPARE(installs(), 0);
        }
        {   // it is being installed: refused, and it ends as it would have
            QSignalSpy finished(service, &HubService::Finished), can(service, &HubService::Cancellable);
            QVERIFY(start("*--download-only*) ;;\n*) sleep 1; echo went on >> " + QFile::encodeName(state.path() + "/apt.log") + ";;\n"));
            QTRY_COMPARE(installs(), 1);
            QCOMPARE(can.last().at(1).toBool(), false);
            QVERIFY(!cancelFrom(mine, job));
            QTRY_COMPARE_WITH_TIMEOUT(finished.size(), 1, 5000);
            QCOMPARE(finished.first().at(1).toBool(), true);
            QVERIFY2(aptLog().contains("went on"), qPrintable(aptLog()));
        }
    }

    // The list is read on every request, and one that isn't right has nobody on it.
    void a_list_that_isnt_right_refuses_everything()
    {
        const QByteArray good = R"({"plugins":[{"package":"wtype","names":["wtype"],"why":"x"}],"apps":[]})";
        const auto refused = [this] { return askFor("InstallDeb", "wtype")->error().name() == QLatin1String("org.roninos.Hub1.Error.NotAnApp") && polkit.asked.isEmpty(); };
        const QString file = state.path() + "/extras.json";
        extrasReady("Remv firefox [140]", good);
        QCOMPARE(askFor("InstallDeb", "wtype")->error().name(), QStringLiteral("org.roninos.Hub1.Error.WouldRemove"));   // taken from the list
        for (const char *bad : {"", "[]", "{", R"({"plugins":[]})", R"({"plugins":[{"package":"wtype","names":["wtype"]}],"apps":[]})",
                                R"({"plugins":[{"package":"wtype","names":["wtype"],"why":"x"},{"package":"jq=1","names":["jq"],"why":"x"}],"apps":[]})",
                                R"({"plugins":[{"package":"wtype","names":["wtype"],"why":"x"},{"package":"jq-","names":["jq"],"why":"x"}],"apps":[]})",
                                R"({"plugins":[{"package":"wtype","names":["wtype"],"why":"x"},{"package":"wtype","names":["w"],"why":"x"}],"apps":[]})",
                                R"({"plugins":[{"package":"wtype","names":["wtype"],"why":"x"}],"apps":[{"package":"a1","also":["b1:i386"],"app":"x","name":"A","why":"x"}]})"}) {
            QFile f(file);
            QVERIFY(f.open(QIODevice::WriteOnly | QIODevice::Truncate));
            f.write(bad);
            f.close();
            QVERIFY2(refused(), bad);
        }
        extrasReady("Remv firefox [140]", good);
        QVERIFY(!refused());
        QVERIFY(QFile::setPermissions(file, QFile::permissions(file) | QFile::WriteOther));
        QVERIFY(refused());
        QVERIFY(QFile::rename(file, state.path() + "/real.json"));
        QVERIFY(QFile::setPermissions(state.path() + "/real.json", QFile::ReadOwner | QFile::WriteOwner));
        QVERIFY(QFile::link(state.path() + "/real.json", file));
        QVERIFY(refused());
        QFile::remove(file);
        QVERIFY(refused());
        if (geteuid() == 0) {
            extrasReady("Remv firefox [140]", good);
            QCOMPARE(chown(QFile::encodeName(file).constData(), 1000, 1000), 0);
            QVERIFY(refused());
        }
        extrasDone();
    }

    // With Steam's .deb: the 64 and 32-bit ones go in together, from Debian's and RoninOS's lists alone, and
    // what the person had before is never taken out.
    void an_apps_addon_goes_in_and_out_in_one_go()
    {
        extrasReady("Inst vkbasalt (1 Debian:13 [amd64])");
        const QString trusted = state.path() + "/trusted-lists";
        const auto run = [this](const char *method, const QString &package) {
            QSignalSpy finished(service, &HubService::Finished);
            const auto w = askFor(method, package);
            if (w->isError())
                return w->error().name().section('.', -1);
            QTest::qWaitFor([&] { return finished.size() == 1; }, 10000);
            return finished.size() == 1 && finished.first().at(1).toBool() ? QStringLiteral("done") : QStringLiteral("failed");
        };
        QCOMPARE(run("InstallDeb", "vkbasalt"), QStringLiteral("done"));
        QVERIFY2(aptLog().contains("-y install --no-remove --install-recommends -- vkbasalt vkbasalt:i386\n"), qPrintable(aptLog()));
        for (const QString &line : aptLog().split('\n', Qt::SkipEmptyParts))
            QVERIFY2(line.contains("Dir::State::lists=" + trusted + "/"), qPrintable(line));
        QCOMPARE(QDir(trusted).entryList(QDir::Files), QStringList({"ours.example_InRelease", "ours.example_Packages"}));
        QCOMPARE(text(state.path() + "/added/vkbasalt"), QStringLiteral("vkbasalt\nvkbasalt:i386\n"));
        // out again, both
        extrasReady("Remv vkbasalt [1]\\nRemv vkbasalt:i386 [1]", {}, dpkgHas({"vkbasalt", "vkbasalt:i386"}));
        QCOMPARE(run("RemoveDeb", "vkbasalt"), QStringLiteral("done"));
        QVERIFY2(aptLog().contains("-y remove -- vkbasalt vkbasalt:i386\n"), qPrintable(aptLog()));
        QVERIFY(!QFile::exists(state.path() + "/added/vkbasalt"));
        // the person's own: RoninHub leaves it, and with half of it theirs takes only the half it brought
        QCOMPARE(run("RemoveDeb", "vkbasalt"), QStringLiteral("NotAnApp"));
        extrasReady("Inst vkbasalt:i386 (1 Debian:13 [i386])", {}, dpkgHas({"vkbasalt"}));
        QCOMPARE(run("InstallDeb", "vkbasalt"), QStringLiteral("done"));
        QCOMPARE(text(state.path() + "/added/vkbasalt"), QStringLiteral("vkbasalt:i386\n"));
        extrasReady("Remv vkbasalt:i386 [1]", {}, dpkgHas({"vkbasalt", "vkbasalt:i386"}));
        QCOMPARE(run("RemoveDeb", "vkbasalt"), QStringLiteral("done"));
        QVERIFY2(aptLog().contains("-y remove -- vkbasalt:i386\n"), qPrintable(aptLog()));
        // something else needs it now
        extrasReady("Inst gamescope (3 Debian:13 [amd64])");
        QCOMPARE(run("InstallDeb", "gamescope"), QStringLiteral("done"));
        extrasReady("Remv gamescope [3]\\nRemv their-game [1]", {}, dpkgHas({"gamescope", "their-game"}));
        QCOMPARE(run("RemoveDeb", "gamescope"), QStringLiteral("WouldRemove"));
        // a plugin's program: only one RoninHub brought, never the person's own, nor one something else needs
        QFile::remove(state.path() + "/added/wtype");   // an earlier test's
        extrasReady("Remv wtype [1]", {}, dpkgHas({"wtype"}));
        QCOMPARE(run("RemoveDeb", "wtype"), QStringLiteral("NotAnApp"));
        QVERIFY2(!aptLog().contains("remove"), qPrintable(aptLog()));
        extrasReady("Inst wtype (1 Debian:13 [amd64])");
        QCOMPARE(run("InstallDeb", "wtype"), QStringLiteral("done"));
        QCOMPARE(text(state.path() + "/added/wtype"), QStringLiteral("wtype\n"));
        extrasReady("Remv wtype [1]\\nRemv their-tool [1]", {}, dpkgHas({"wtype", "their-tool"}));
        QCOMPARE(run("RemoveDeb", "wtype"), QStringLiteral("WouldRemove"));
        extrasReady("Remv wtype [1]", {}, dpkgHas({"wtype"}));
        polkit.asked.clear();
        QCOMPARE(run("RemoveDeb", "wtype"), QStringLiteral("done"));
        QCOMPARE(polkit.asked, QStringList{"org.roninos.hub.remove-extra 1"});
        QVERIFY2(aptLog().contains("-y remove -- wtype\n"), qPrintable(aptLog()));
        QVERIFY(!QFile::exists(state.path() + "/added/wtype"));
        // no list of Debian or RoninOS: nothing to install from
        extrasReady("Inst gamescope (3 Debian:13 [amd64])");
        QFile::remove(state.path() + "/extra-lists/ours.example_InRelease");
        QCOMPARE(run("InstallDeb", "gamescope"), QStringLiteral("NotAvailable"));
        QVERIFY2(aptLog().isEmpty(), qPrintable(aptLog()));
        QFile::remove(state.path() + "/added/gamescope");
        extrasDone();
    }

    // An update that would remove a program is never staged: the restart installs only upgrades.
    void download_refuses_a_batch_that_removes_packages()
    {
        fakeApt("Inst bash [5.2] (5.3 Debian:13 [amd64])\\nRemv firefox [140]");
        polkit.asked.clear();
        QDBusPendingCallWatcher started(QDBusConnection::sessionBus().asyncCall(callHelper("DownloadUpgrades"), 20000));
        QTRY_COMPARE(polkit.asked.size(), 1);
        polkit.answerWaiting(true);
        QTRY_VERIFY(started.isFinished());
        QCOMPARE(started.error().name(), QStringLiteral("org.roninos.Hub1.Error.WouldRemove"));
        // it says what would go, and that leaving that update out lets the rest through
        QVERIFY2(started.error().message().contains("would remove firefox"), qPrintable(started.error().message()));
        QVERIFY2(started.error().message().contains("Leave out"), qPrintable(started.error().message()));
        qunsetenv("RONINHUB_APT_GET");
        qunsetenv("RONINHUB_APT_LISTS");
    }

    // RoninHub itself is never removed, even recorded as installed from a file: apt's simulation
    // shows it would go, and it is on the protected list.
    void remove_deb_refuses_roninhub()
    {
        fakeApt("Remv roninhub [1.0]");
        QDir().mkpath(state.path() + "/files");
        QFile record(state.path() + "/files/roninhub");
        QVERIFY(record.open(QIODevice::WriteOnly));
        record.close();
        polkit.allowNow = {"org.roninos.hub.remove"};
        QDBusMessage call = callHelper("RemoveDeb");
        call << QStringLiteral("roninhub");
        QDBusPendingCallWatcher w(QDBusConnection::sessionBus().asyncCall(call, 20000));
        QTRY_VERIFY_WITH_TIMEOUT(w.isFinished(), 20000);
        polkit.allowNow.clear();
        QFile::remove(record.fileName());
        QCOMPARE(w.error().name(), QStringLiteral("org.roninos.Hub1.Error.WouldRemoveSystem"));
        QVERIFY2(!text(state.path() + "/apt.log").contains("-y remove"), qPrintable(text(state.path() + "/apt.log")));
        qunsetenv("RONINHUB_APT_GET");
        qunsetenv("RONINHUB_APT_LISTS");
    }

    // An app RoninOS preinstalls (data/removable-apps, the helper's own copy) can be removed when
    // apt removes only it; the file manager, not on that list and no store app, is refused.
    void remove_deb_takes_a_preinstalled_app_and_refuses_the_rest()
    {
        fakeApt("Remv firefox [146.0]");
        polkit.allowNow = {"org.roninos.hub.remove"};
        QSignalSpy finished(service, &HubService::Finished);
        QDBusMessage call = callHelper("RemoveDeb");
        call << QStringLiteral("firefox");
        QDBusPendingCallWatcher w(QDBusConnection::sessionBus().asyncCall(call, 20000));
        QTRY_VERIFY_WITH_TIMEOUT(w.isFinished(), 20000);
        QVERIFY2(!w.isError(), qPrintable(w.error().name() + ": " + w.error().message()));
        QTRY_COMPARE_WITH_TIMEOUT(finished.size(), 1, 10000);
        const QString log = text(state.path() + "/apt.log");
        QVERIFY2(log.contains(QRegularExpression("^-q -o .* -y remove -- firefox$", QRegularExpression::MultilineOption)), qPrintable(log));
        QVERIFY2(!log.contains("purge") && !log.contains("autoremove"), qPrintable(log));
        fakeApt("Remv nautilus [48.0]");
        QDBusMessage other = callHelper("RemoveDeb");
        other << QStringLiteral("nautilus");
        QDBusPendingCallWatcher refused(QDBusConnection::sessionBus().asyncCall(other, 20000));
        QTRY_VERIFY_WITH_TIMEOUT(refused.isFinished(), 20000);
        polkit.allowNow.clear();
        QCOMPARE(refused.error().name(), QStringLiteral("org.roninos.Hub1.Error.NotAnApp"));
        QVERIFY2(!text(state.path() + "/apt.log").contains("remove"), qPrintable(text(state.path() + "/apt.log")));
        qunsetenv("RONINHUB_APT_GET");
        qunsetenv("RONINHUB_APT_LISTS");
    }

    // Some updates chosen: apt says what they really need, with nothing installed or removed.
    void plan_lists_what_a_selection_really_installs()
    {
        fakeApt("Inst libfoo1 [1.0] (2.0 Debian:13 [amd64])\\nInst foo [1.0] (2.0 Debian:13 [amd64])");
        polkit.allowNow = {"org.roninos.hub.list-updates"};
        QDBusPendingCallWatcher w(QDBusConnection::sessionBus().asyncCall(callWith("PlanUpgrades", {"foo"}), 20000));
        QTRY_VERIFY_WITH_TIMEOUT(w.isFinished(), 20000);
        QVERIFY2(!w.isError(), qPrintable(w.error().message()));
        QDBusPendingReply<QList<UpgradeInfo>> plan(w);
        QCOMPARE(plan.value().size(), 2);
        QCOMPARE(plan.value().at(0).name, QStringLiteral("libfoo1"));
        QCOMPARE(plan.value().at(0).to, QStringLiteral("2.0"));
        const QString log = text(state.path() + "/apt.log");
        QVERIFY2(log.contains(QRegularExpression("^-s -q .*install --only-upgrade foo$", QRegularExpression::MultilineOption)), qPrintable(log));
        qunsetenv("RONINHUB_APT_GET");
        qunsetenv("RONINHUB_APT_LISTS");
    }

    // A new package a chosen update pulls in (a new kernel) is in the plan, with no old version.
    void plan_includes_new_packages_a_selection_pulls_in()
    {
        fakeApt("Inst linux-image-6.12.9-amd64 (6.12.9-1 Debian:13 [amd64])\\nInst linux-image-amd64 [6.12.8-1] (6.12.9-1 Debian:13 [amd64])");
        polkit.allowNow = {"org.roninos.hub.list-updates"};
        QDBusPendingCallWatcher w(QDBusConnection::sessionBus().asyncCall(callWith("PlanUpgrades", {"linux-image-amd64"}), 20000));
        QTRY_VERIFY_WITH_TIMEOUT(w.isFinished(), 20000);
        QVERIFY2(!w.isError(), qPrintable(w.error().message()));
        QDBusPendingReply<QList<UpgradeInfo>> plan(w);
        QCOMPARE(plan.value().size(), 2);
        QCOMPARE(plan.value().at(0).name, QStringLiteral("linux-image-6.12.9-amd64"));
        QVERIFY(plan.value().at(0).from.isEmpty());
        qunsetenv("RONINHUB_APT_GET");
        qunsetenv("RONINHUB_APT_LISTS");
    }

    // Names come from another process: only package names, never options; an empty choice is no plan.
    void plan_refuses_anything_but_package_names()
    {
        fakeApt("Inst foo [1.0] (2.0 Debian:13 [amd64])");
        polkit.allowNow = {"org.roninos.hub.list-updates"};
        for (const QStringList &bad : {QStringList{"-oAPT::x=1"}, QStringList{"foo bar"}, QStringList{}}) {
            QDBusPendingCallWatcher w(QDBusConnection::sessionBus().asyncCall(callWith("PlanUpgrades", bad), 20000));
            QTRY_VERIFY_WITH_TIMEOUT(w.isFinished(), 20000);
            QVERIFY2(w.isError(), qPrintable(bad.join(',')));
            QCOMPARE(w.error().name(), QStringLiteral("org.roninos.Hub1.Error.InvalidName"));
        }
        QVERIFY(!text(state.path() + "/apt.log").contains("install"));
        qunsetenv("RONINHUB_APT_GET");
        qunsetenv("RONINHUB_APT_LISTS");
    }

    // A 32-bit package on a 64-bit PC is "name:i386" to apt; choosing it works like any other (audit 2026-12-15).
    void plan_takes_an_update_of_the_other_architecture()
    {
        fakeApt("Inst libfoo1:i386 [1.0] (2.0 Debian:13 [i386])");
        polkit.allowNow = {"org.roninos.hub.list-updates"};
        QDBusPendingCallWatcher w(QDBusConnection::sessionBus().asyncCall(callWith("PlanUpgrades", {"libfoo1:i386"}), 20000));
        QTRY_VERIFY_WITH_TIMEOUT(w.isFinished(), 20000);
        QVERIFY2(!w.isError(), qPrintable(w.error().message()));
        QDBusPendingReply<QList<UpgradeInfo>> plan(w);
        QCOMPARE(plan.value().size(), 1);
        QCOMPARE(plan.value().at(0).name, QStringLiteral("libfoo1:i386"));
        const QString log = text(state.path() + "/apt.log");
        QVERIFY2(log.contains(QRegularExpression("install --only-upgrade libfoo1:i386$", QRegularExpression::MultilineOption)), qPrintable(log));
        qunsetenv("RONINHUB_APT_GET");
        qunsetenv("RONINHUB_APT_LISTS");
    }

    // apt names a 32-bit package's file name_version_i386.deb: its size goes to "name:i386", never to
    // the 64-bit package of the same name, nor is it lost (audit 2026-12-15: sizes showed 0).
    void an_update_of_the_other_architecture_has_its_size()
    {
        fakeApt("Inst libfoo1 [1.0] (2.0 Debian:13 [amd64])\\nInst libfoo1:i386 [1.0] (2.0 Debian:13 [i386])",
                "http://x/libfoo1_2.0_i386.deb libfoo1_2.0_i386.deb 200 SHA256:0\\nhttp://x/libfoo1_2.0_amd64.deb libfoo1_2.0_amd64.deb 100 SHA256:0");
        {
            // new lists (apt renames them in, which changes the folder): no answer kept from before
            QTest::qWait(5);
            QFile list(state.path() + "/lists/deb.debian.org_dists_trixie_i386_Packages");
            QVERIFY(list.open(QIODevice::WriteOnly | QIODevice::Truncate));
        }
        polkit.allowNow = {"org.roninos.hub.list-updates"};
        QDBusPendingCallWatcher w(QDBusConnection::sessionBus().asyncCall(callHelper("ListUpgrades"), 20000));
        QTRY_VERIFY_WITH_TIMEOUT(w.isFinished(), 20000);
        QVERIFY2(!w.isError(), qPrintable(w.error().message()));
        QDBusPendingReply<QList<UpgradeInfo>> plan(w);
        QHash<QString, qint64> sizes;
        for (const UpgradeInfo &u : plan.value())
            sizes.insert(u.name, u.size);
        QCOMPARE(sizes.value("libfoo1"), qint64(100));
        QCOMPARE(sizes.value("libfoo1:i386"), qint64(200));
        qunsetenv("RONINHUB_APT_GET");
        qunsetenv("RONINHUB_APT_LISTS");
    }

    // A choice is a list from another process: more names than a system has packages is refused before
    // apt is asked, by the plan and by the download alike (audit 2026-12-15).
    void a_choice_with_too_many_names_is_refused()
    {
        fakeApt("Inst foo [1.0] (2.0 Debian:13 [amd64])");
        polkit.allowNow = {"org.roninos.hub.list-updates"};
        QStringList many;
        for (int i = 0; i < 20001; ++i)
            many << QStringLiteral("pkg%1").arg(i);
        for (const char *method : {"PlanUpgrades", "DownloadUpgrades"}) {
            polkit.asked.clear();
            QDBusPendingCallWatcher w(QDBusConnection::sessionBus().asyncCall(callWith(method, many), 20000));
            QTRY_VERIFY_WITH_TIMEOUT(w.isFinished(), 20000);
            QVERIFY2(w.isError(), method);
            QCOMPARE(w.error().name(), QStringLiteral("org.roninos.Hub1.Error.InvalidName"));
            QCOMPARE(w.error().message(), QStringLiteral("Too many updates were chosen."));
            QVERIFY(polkit.asked.isEmpty());
        }
        QVERIFY(!text(state.path() + "/apt.log").contains("install"));
        qunsetenv("RONINHUB_APT_GET");
        qunsetenv("RONINHUB_APT_LISTS");
    }

    // A choice apt can't install on its own (it needs a removal, or apt fails) is refused with why.
    void plan_refuses_a_choice_that_removes_or_that_apt_cannot_do()
    {
        polkit.allowNow = {"org.roninos.hub.list-updates"};
        fakeApt("Inst foo [1.0] (2.0 Debian:13 [amd64])\\nRemv bar [1.0]");
        QDBusPendingCallWatcher removes(QDBusConnection::sessionBus().asyncCall(callWith("PlanUpgrades", {"foo"}), 20000));
        QTRY_VERIFY_WITH_TIMEOUT(removes.isFinished(), 20000);
        QCOMPARE(removes.error().name(), QStringLiteral("org.roninos.Hub1.Error.WouldRemove"));
        QVERIFY2(removes.error().message().contains("would remove bar"), qPrintable(removes.error().message()));
        QVERIFY2(!removes.error().message().contains("Choose all"), qPrintable(removes.error().message()));
        const QString apt = fakeApt("x");
        QFile broken(apt);
        QVERIFY(broken.open(QIODevice::WriteOnly | QIODevice::Truncate));
        broken.write("#!/bin/sh\necho 'E: Unable to correct problems, you have held broken packages.'\nexit 100\n");
        broken.close();
        QDBusPendingCallWatcher fails(QDBusConnection::sessionBus().asyncCall(callWith("PlanUpgrades", {"foo"}), 20000));
        QTRY_VERIFY_WITH_TIMEOUT(fails.isFinished(), 20000);
        QCOMPARE(fails.error().name(), QStringLiteral("org.roninos.Hub1.Error.CantSplit"));
        qunsetenv("RONINHUB_APT_GET");
        qunsetenv("RONINHUB_APT_LISTS");
    }

    // With --no-remove apt only says it can't; asked without it, apt shows what the choice would
    // remove. That is said by name, never "choose all" (the whole batch would remove it too).
    void plan_names_what_a_choice_would_remove()
    {
        polkit.allowNow = {"org.roninos.hub.list-updates"};
        const QString apt = fakeApt("x");
        QFile script(apt);
        QVERIFY(script.open(QIODevice::WriteOnly | QIODevice::Truncate));
        script.write("#!/bin/sh\n"
                     "case \"$*\" in *--no-remove*) echo 'E: Packages need to be removed but remove is disabled.'; exit 100;; esac\n"
                     "printf 'Inst breaker [1.0] (1.1 Debian:13 [all])\\nRemv solo-tool [1.0]\\nRemv other-tool [2.0]\\n'\n");
        script.close();
        QDBusPendingCallWatcher w(QDBusConnection::sessionBus().asyncCall(callWith("PlanUpgrades", {"breaker"}), 20000));
        QTRY_VERIFY_WITH_TIMEOUT(w.isFinished(), 20000);
        QCOMPARE(w.error().name(), QStringLiteral("org.roninos.Hub1.Error.WouldRemove"));
        QVERIFY2(w.error().message().contains("would remove solo-tool and other-tool"), qPrintable(w.error().message()));
        QVERIFY2(!w.error().message().contains("Choose all"), qPrintable(w.error().message()));
        qunsetenv("RONINHUB_APT_GET");
        qunsetenv("RONINHUB_APT_LISTS");
    }

    // One update has to take old-tool away and another only recommends what would take solo-tool: only old-tool is named.
    void plan_names_only_what_has_to_go()
    {
        polkit.allowNow = {"org.roninos.hub.list-updates"};
        const QString apt = fakeApt("x");
        QFile script(apt);
        QVERIFY(script.open(QIODevice::WriteOnly | QIODevice::Truncate));
        script.write("#!/bin/sh\n"
                     "printf 'Inst needs-it [1.0] (1.1 Debian:13 [all])\\nRemv old-tool [1.0]\\n'\n"
                     "case \"$*\" in *APT::Install-Recommends=false*) ;; *) printf 'Remv solo-tool [1.0]\\n';; esac\n");
        script.close();
        QDBusPendingCallWatcher w(QDBusConnection::sessionBus().asyncCall(callWith("PlanUpgrades", {"needs-it"}), 20000));
        QTRY_VERIFY_WITH_TIMEOUT(w.isFinished(), 20000);
        QCOMPARE(w.error().name(), QStringLiteral("org.roninos.Hub1.Error.WouldRemove"));
        QVERIFY2(w.error().message().contains("would remove old-tool"), qPrintable(w.error().message()));
        QVERIFY2(!w.error().message().contains("solo-tool"), qPrintable(w.error().message()));
        qunsetenv("RONINHUB_APT_GET");
        qunsetenv("RONINHUB_APT_LISTS");
    }

    // Downloading a choice stages exactly what apt said it needs, and how the restart installs it.
    void download_of_a_choice_stages_only_what_it_needs()
    {
        fakeApt("Inst libfoo1 [1.0] (2.0 Debian:13 [amd64])\\nInst foo [1.0] (2.0 Debian:13 [amd64])");
        QSignalSpy finished(service, &HubService::Finished);
        polkit.asked.clear();
        QDBusPendingCallWatcher started(QDBusConnection::sessionBus().asyncCall(callWith("DownloadUpgrades", {"foo"}), 20000));
        QTRY_COMPARE(polkit.asked.size(), 1);
        polkit.answerWaiting(true);
        QTRY_VERIFY(started.isFinished());
        QVERIFY2(!started.isError(), qPrintable(started.error().message()));
        QTRY_COMPARE_WITH_TIMEOUT(finished.size(), 1, 10000);
        QVERIFY(finished.first().at(1).toBool());
        QCOMPARE(text(state.path() + "/staged"), QStringLiteral("libfoo1 2.0\nfoo 2.0\n"));
        QCOMPARE(text(state.path() + "/staged-command").trimmed(), QStringLiteral("install"));
        const QString log = text(state.path() + "/apt.log");
        QVERIFY2(log.contains(QRegularExpression(" -y -d --no-remove install --only-upgrade foo$", QRegularExpression::MultilineOption)), qPrintable(log));
        QVERIFY2(!log.contains(QRegularExpression(" -y -d .*full-upgrade", QRegularExpression::MultilineOption)), qPrintable(log));
        qunsetenv("RONINHUB_APT_GET");
        qunsetenv("RONINHUB_APT_LISTS");
    }

    // Restart to update: /system-update points at the staged batch, then the PC restarts.
    // Started after a power cut or a kill mid-install, the helper first finishes what dpkg left
    // half done; until then a job is told plainly to wait, not sent into a broken apt.
    void a_cut_off_install_is_repaired_before_any_job()
    {
        const QString done = state.path() + "/repaired", repair = state.path() + "/repair";
        QFile script(repair);
        QVERIFY(script.open(QIODevice::WriteOnly | QIODevice::Truncate));
        script.write(QStringLiteral("#!/bin/sh\nsleep 2\ntouch %1\n").arg(done).toUtf8());
        script.close();
        script.setPermissions(QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner);
        qputenv("RONINHUB_REPAIR", QFile::encodeName(repair));
        // a clean dpkg: nothing to repair, and the call that started the helper isn't refused
        const QString dpkg = state.path() + "/dpkg";
        QFile fake(dpkg);
        QVERIFY(fake.open(QIODevice::WriteOnly | QIODevice::Truncate));
        fake.write("#!/bin/sh\n[ -e \"$0.half\" ] && echo 'The following packages are only half configured'\nexit 0\n");
        fake.close();
        fake.setPermissions(QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner);
        qputenv("RONINHUB_DPKG", QFile::encodeName(dpkg));
        service->startRepair();
        QVERIFY(!service->repairing());
        // dpkg was cut off: the repair runs first
        QFile(dpkg + ".half").open(QIODevice::WriteOnly);
        service->startRepair();
        QVERIFY(service->repairing());
        QDBusMessage call = callHelper("InstallDriver");
        call << QStringLiteral("nvidia-legacy");
        QDBusPendingCallWatcher reply(QDBusConnection::sessionBus().asyncCall(call, 20000));
        QTRY_VERIFY(reply.isFinished());
        QVERIFY(reply.isError());
        QCOMPARE(reply.error().message(), QStringLiteral("RoninHub is finishing an install that was cut off. Try again in a minute."));
        QTRY_VERIFY_WITH_TIMEOUT(QFile::exists(done), 10000);
        QTRY_VERIFY_WITH_TIMEOUT(!service->repairing(), 5000);
        qunsetenv("RONINHUB_REPAIR");
        qunsetenv("RONINHUB_DPKG");
    }

    // Moving between NVIDIA branches removes the working driver first. If the new one then fails,
    // the old one is put back, and the message says so (audit 2026-12-13).
private:
    QStringList lastAsked;  // what polkit was asked during the last driverRuns()
    QString statusBefore;   // more of dpkg's status before the next driverRuns()
private slots:
    QStringList driverRuns(const QString &failOn, const QString &target, bool *ok, QString *message, const QString &had = {},
                           bool modulesBuild = true, const QStringList &installs = {}, const QStringList &halfConfigured = {},
                           const QString &failOutput = {}, const QStringList &userInstalls = {})
    {
        fakeModules(modulesBuild);
        const QString log = state.path() + "/apt-rb.log", apt = state.path() + "/apt-get-rb";
        const QString status = state.path() + "/status-rb";
        QFile st(status);
        st.open(QIODevice::WriteOnly | QIODevice::Truncate);
        if (!had.isEmpty())
            st.write(QStringLiteral("Package: %1\nStatus: install ok installed\nVersion: 1\n\n").arg(had).toUtf8());
        st.write(statusBefore.toUtf8());
        statusBefore.clear();
        st.close();
        qputenv("RONINHUB_DPKG_STATUS", QFile::encodeName(status));
        QFile::remove(log);
        QFile script(apt);
        script.open(QIODevice::WriteOnly | QIODevice::Truncate);
        // the install run adds `installs` to dpkg's status, also when it then fails (half done)
        QString added;
        for (const QString &p : installs)
            added += QStringLiteral("Package: %1\\nStatus: install ok installed\\nVersion: 1\\n\\n").arg(p);
        // a package dpkg stopped on: unpacked, its configure (DKMS's build) failed
        for (const QString &p : halfConfigured)
            added += QStringLiteral("Package: %1\\nStatus: install ok half-configured\\nVersion: 1\\n\\n").arg(p);
        // what apt prints when the failing run fails
        const QString out = state.path() + "/apt-rb.out";
        QFile o(out);
        o.open(QIODevice::WriteOnly | QIODevice::Truncate);
        o.write(failOutput.toUtf8());
        o.close();
        // apt -s, as apt answers it (real format, see ~ "Inst cowsay (3.03+dfsg2-8 Debian:13.8/stable
        // [all])"): the install run brings `installs` and `halfConfigured`, a purge removes what it names
        QString inst;
        for (const QString &p : installs + halfConfigured)
            inst += QStringLiteral("Inst %1 (1 Debian:13.8/stable [amd64])\\n").arg(p);
        // someone else's install while the change runs (a `sudo apt install` between two runs)
        QString theirs;
        for (const QString &p : userInstalls)
            theirs += QStringLiteral("Package: %1\\nStatus: install ok installed\\nVersion: 1\\n\\n").arg(p);
        script.write(QStringLiteral("#!/bin/sh\necho \"$*\" >> %1\n"
                                    "case \"$*\" in -s*purge*) shift; while [ \"$1\" != -- ]; do shift; done; shift;"
                                    " for p in \"$@\"; do echo \"Purg $p [1]\"; done; exit 0;;"
                                    " -s*install\\ --no-remove*) printf '%6'; exit 0;; -s*) exit 0;; esac\n"
                                    "case \"$*\" in *\\ -d\\ *) printf '%7' >> %4;; esac\n"
                                    "case \"$*\" in *install\\ --no-remove*) printf '%3' >> %4;; esac\n"
                                    "case \"$*\" in %2) cat %5; exit 100;; esac\nexit 0\n")
                         .arg(log, failOn, added, status, out, inst, theirs).toUtf8());
        script.close();
        script.setPermissions(QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner);
        qputenv("RONINHUB_APT_GET", QFile::encodeName(apt));
        QSignalSpy finished(service, &HubService::Finished);
        QDBusMessage call = callHelper("InstallDriver");
        call << target;
        QDBusPendingCallWatcher started(QDBusConnection::sessionBus().asyncCall(call, 20000));
        if (!QTest::qWaitFor([&] { return !polkit.asked.isEmpty() || started.isFinished(); }, 5000))
            return {};
        polkit.answerWaiting(true);
        QTest::qWaitFor([&] { return finished.size() == 1; }, 10000);
        qunsetenv("RONINHUB_APT_GET");
        qunsetenv("RONINHUB_DPKG_STATUS");
        qunsetenv("RONINHUB_MODULES");
        lastAsked = polkit.asked;
        polkit.asked.clear();
        if (finished.size() != 1)
            return {};
        *ok = finished.first().at(1).toBool();
        *message = finished.first().at(2).toString();
        return changeRuns(log);
    }

    void a_failed_branch_change_puts_the_old_driver_back()
    {
        bool ok = true;
        QString message;
        polkit.asked.clear();
        const QStringList runs = driverRuns(QStringLiteral("*install\\ --no-remove\\ --allow-downgrades*"), QStringLiteral("nvidia-legacy"), &ok,
                                           &message, QStringLiteral("roninos-nvidia"));
        QCOMPARE(runs.size(), 7);   // pin, download, purge, install (fails); then 620's download, purge, install
        QVERIFY2(runs[5].endsWith("purge -- roninos-nvidia-legacy roninos-nvidia-legacy-pin nvidia-kernel-dkms"), qPrintable(runs[5]));
        QVERIFY2(runs[6].endsWith("install --no-remove --reinstall -- roninos-nvidia nvidia-kernel-open-dkms"), qPrintable(runs[6]));
        QVERIFY(!ok);
        QCOMPARE(message, QStringLiteral("Couldn't install the NVIDIA driver, so the one you had was put back. "
                                         "Check your internet connection and try again."));
    }

    void a_branch_change_that_cannot_be_undone_says_how_to_get_the_driver_back()
    {
        bool ok = true;
        QString message;
        polkit.asked.clear();
        // fails 620's install and the put back's first run, 580's pin
        const QStringList runs = driverRuns(QStringLiteral("*install\\ --no-remove\\ *--\\ roninos-nvidia*"), QStringLiteral("nvidia"), &ok,
                                           &message, QStringLiteral("roninos-nvidia-legacy"));
        QCOMPARE(runs.size(), 4);   // download, purge, install (fails), then putting 580 back: its pin (fails)
        QVERIFY(!ok);
        QCOMPARE(message, QStringLiteral("Couldn't install the NVIDIA driver, nor put back the one you had. "
                                         "To get it back, restart and choose the version from before this change "
                                         "in the boot menu."));
    }

    // second audit of main 2026-12-16: the driver is the system's, so its failed mark is too: the
    // helper keeps it in its state folder (/var/lib/roninhub/driver-failed), where every user's
    // RoninHub reads it; an install that works clears it.
    void a_failed_driver_is_marked_for_every_user_until_an_install_works()
    {
        const QString mark = state.path() + "/driver-failed";
        QFile::remove(mark);
        bool ok = true;
        QString message;
        driverRuns(QStringLiteral("*install\\ --no-remove\\ --reinstall\\ --\\ roninos-nvidia*"), QStringLiteral("nvidia"), &ok, &message);
        QVERIFY(!ok);
        QFile f(mark);
        QVERIFY(f.open(QIODevice::ReadOnly));
        QCOMPARE(QString::fromUtf8(f.readAll()), QStringLiteral("roninos-nvidia\n"));
        f.close();
        QCOMPARE(QFileInfo(mark).permissions() & QFileDevice::ReadOther, QFileDevice::ReadOther);   // every user reads it
        driverRuns(QStringLiteral("*never*"), QStringLiteral("nvidia"), &ok, &message);
        QVERIFY(ok);
        QVERIFY(!QFile::exists(mark));
    }

    // audit 2026-12-15: the old driver was purged before the new one was even downloaded. Now the new
    // branch is downloaded first; a download that fails has removed nothing.
    void a_failed_download_removes_nothing()
    {
        bool ok = true;
        QString message;
        polkit.asked.clear();
        const QStringList runs = driverRuns(QStringLiteral("*\\ -d\\ *"), QStringLiteral("nvidia"), &ok, &message,
                                           QStringLiteral("roninos-nvidia-legacy"));
        QCOMPARE(runs.size(), 1);
        // the 580 pin would keep apt off 620: this one run plans without it
        QVERIFY2(runs[0].contains(" -d ") && runs[0].contains("Dir::Etc::PreferencesParts=") && runs[0].endsWith("install --reinstall -- roninos-nvidia nvidia-kernel-open-dkms"),
                 qPrintable(runs[0]));
        QVERIFY(!ok);
        QCOMPARE(message, QStringLiteral("Couldn't install the NVIDIA driver. Check your internet connection and try again."));
    }

    // the download a 404 (a batch published since the list was read, 21 Dec): the packages changed, so
    // RoninHub says to check for updates, never the internet connection
    void a_driver_download_its_server_no_longer_has_says_to_check_for_updates()
    {
        bool ok = true;
        QString message;
        polkit.asked.clear();
        driverRuns(QStringLiteral("*\\ -d\\ *"), QStringLiteral("nvidia"), &ok, &message, QStringLiteral("roninos-nvidia-legacy"), true, {}, {},
                   QStringLiteral("E: Failed to fetch https://github.com/holypandadev/RoninOS/releases/download/batch-20261221-002654/"
                                  "roninos-nvidia_620.70.10+5_all.deb  404  Not Found [IP: 140.82.114.3 443]\n"));
        QVERIFY(!ok);
        QCOMPARE(message, QStringLiteral("Couldn't install the NVIDIA driver. ") + kPackagesChanged);
        // 580's: its pin taken back out, the same words
        driverRuns(QStringLiteral("*\\ -d\\ *"), QStringLiteral("nvidia-legacy"), &ok, &message, QStringLiteral("roninos-nvidia"), true, {}, {},
                   QStringLiteral("E: Failed to fetch https://x/roninos-nvidia-legacy_580.196.11+6_all.deb  404  Not Found [IP: 1.2.3.4 443]\n"));
        QVERIFY(!ok);
        QCOMPARE(message, QStringLiteral("Couldn't install the NVIDIA driver. ") + kPackagesChanged);
        // and the next change, offline, says the connection again
        driverRuns(QStringLiteral("*\\ -d\\ *"), QStringLiteral("nvidia"), &ok, &message, QStringLiteral("roninos-nvidia-legacy"));
        QCOMPARE(message, QStringLiteral("Couldn't install the NVIDIA driver. Check your internet connection and try again."));
    }

    // review 27 Dec: nor the connection when it is the disk that is full, also said once the driver is back
    void a_driver_the_disk_has_no_room_for_says_so()
    {
        const QString full = QStringLiteral("E: Write error - write (28: No space left on device)\n");
        const QString noRoom = QStringLiteral("There isn't enough free space. Free up some space and try again.");
        bool ok = true;
        QString message;
        polkit.asked.clear();
        driverRuns(QStringLiteral("*\\ -d\\ *"), QStringLiteral("nvidia"), &ok, &message, QStringLiteral("roninos-nvidia-legacy"), true, {}, {}, full);
        QVERIFY(!ok);
        QCOMPARE(message, QStringLiteral("Couldn't install the NVIDIA driver. ") + noRoom);
        driverRuns(QStringLiteral("*install\\ --no-remove\\ --allow-downgrades*"), QStringLiteral("nvidia-legacy"), &ok, &message,
                   QStringLiteral("roninos-nvidia"), true, {}, {}, full);
        QVERIFY(!ok);
        QCOMPARE(message, QStringLiteral("Couldn't install the NVIDIA driver, so the one you had was put back. ") + noRoom);
        driverRuns(QStringLiteral("*\\ -d\\ *"), QStringLiteral("nvidia"), &ok, &message, QStringLiteral("roninos-nvidia-legacy"));
        QCOMPARE(message, QStringLiteral("Couldn't install the NVIDIA driver. Check your internet connection and try again."));
    }

    // 580's download fails after its pin went in: the pin comes out again, 620 untouched. Offline
    // (every download fails), 620 was put back by downloading it again, which failed too: RoninHub
    // said it couldn't put it back and left the pin in (audit 20 Dec). Nothing of 620 changed by then.
    void a_failed_580_download_takes_its_pin_back_out()
    {
        bool ok = true;
        QString message;
        polkit.asked.clear();
        const QStringList runs = driverRuns(QStringLiteral("*\\ -d\\ *"), QStringLiteral("nvidia-legacy"), &ok, &message,
                                           QStringLiteral("roninos-nvidia"));
        QCOMPARE(runs.size(), 3);   // pin, download (fails); then the pin alone comes out
        for (int i = 0; i < 2; ++i)
            QVERIFY2(!runs[i].contains("purge"), qPrintable(runs[i]));
        QVERIFY2(runs[2].endsWith("purge -- roninos-nvidia-legacy-pin"), qPrintable(runs[2]));
        for (const QString &r : runs)
            QVERIFY2(!r.contains("roninos-nvidia nvidia-kernel-open-dkms"), qPrintable(r));   // 620 never touched
        QVERIFY(!ok);
        QCOMPARE(message, QStringLiteral("Couldn't install the NVIDIA driver. Check your internet connection and try again."));
    }

    // "Install it again" on a PC with 580 in, offline: its pin was there before and stays, or apt takes
    // roninos-nvidia-legacy with it and the next update moves the card to 620 (review 20 Dec)
    void installing_580_again_offline_keeps_its_pin()
    {
        bool ok = true;
        QString message;
        polkit.asked.clear();
        statusBefore = QStringLiteral("Package: roninos-nvidia-legacy-pin\nStatus: install ok installed\nVersion: 1\n\n");
        const QStringList runs = driverRuns(QStringLiteral("*\\ -d\\ *"), QStringLiteral("nvidia-legacy"), &ok, &message,
                                           QStringLiteral("roninos-nvidia-legacy"));
        for (const QString &r : runs)
            QVERIFY2(!r.contains("purge"), qPrintable(runs.join('|')));
        QVERIFY(!ok);
        QCOMPARE(message, QStringLiteral("Couldn't install the NVIDIA driver. Check your internet connection and try again."));
    }

    void a_driver_change_asks_its_own_polkit_action()
    {
        bool ok = true;
        QString message;
        polkit.asked.clear();
        driverRuns(QStringLiteral("nothing"), QStringLiteral("nvidia"), &ok, &message);
        QCOMPARE(lastAsked, QStringList{"org.roninos.hub.driver 1"});
    }

    void a_first_driver_that_fails_puts_back_nothing_it_never_had()
    {
        bool ok = true;
        QString message;
        polkit.asked.clear();
        const QStringList runs = driverRuns(QStringLiteral("*install\\ --no-remove*"), QStringLiteral("nvidia"), &ok, &message);
        QCOMPARE(runs.size(), 3);   // download, purge, install (fails): nothing to put back
        QVERIFY(!ok);
        QCOMPARE(message, QStringLiteral("Couldn't install the NVIDIA driver. Check your internet connection and try again."));
    }

    // audit 2026-12-15: apt finished, but DKMS built no module for the kernel that boots next. That
    // is no driver: never "restart to finish", and the one the PC had is put back.
    void a_driver_whose_modules_did_not_build_is_a_failure()
    {
        bool ok = true;
        QString message;
        polkit.asked.clear();
        QStringList runs = driverRuns(QStringLiteral("nothing"), QStringLiteral("nvidia"), &ok, &message, {}, false);
        QCOMPARE(runs.size(), 3);   // download, purge, install: apt said yes to each
        QVERIFY(!ok);
        QCOMPARE(message, QStringLiteral("The NVIDIA driver couldn't be built for this system's kernel. Try again after the next update."));
        // from 580: 580 goes back in
        runs = driverRuns(QStringLiteral("nothing"), QStringLiteral("nvidia"), &ok, &message, QStringLiteral("roninos-nvidia-legacy"), false);
        QVERIFY2(runs.size() == 7 && runs[6].endsWith("-- roninos-nvidia-legacy nvidia-kernel-dkms"), qPrintable(runs.join('|')));
        QVERIFY(!ok);
    }

    // audit 2026-12-15 (fifth): a first driver whose modules didn't build stayed installed, and the
    // page asked for a restart with no way to try again. What the change installed comes out again.
    void a_first_driver_that_did_not_build_is_taken_out_again()
    {
        bool ok = true;
        QString message;
        polkit.asked.clear();
        const QStringList runs = driverRuns(QStringLiteral("nothing"), QStringLiteral("nvidia"), &ok, &message, {}, false,
                                            {"roninos-nvidia", "nvidia-driver"});
        QCOMPARE(runs.size(), 4);   // download, purge, install; then what it installed comes out
        QVERIFY2(runs[3].endsWith("purge -- nvidia-driver roninos-nvidia"), qPrintable(runs[3]));
        QVERIFY(!ok);
        QCOMPARE(message, QStringLiteral("The NVIDIA driver couldn't be built for this system's kernel, so it was taken out again. "
                                         "Try again after the next update."));
    }
    void a_first_driver_that_stopped_halfway_is_taken_out_again()
    {
        bool ok = true;
        QString message;
        polkit.asked.clear();
        const QStringList runs = driverRuns(QStringLiteral("*install\\ --no-remove*"), QStringLiteral("nvidia"), &ok, &message, {}, true,
                                            {"roninos-nvidia"});
        QCOMPARE(runs.size(), 4);
        QVERIFY2(runs[3].endsWith("purge -- roninos-nvidia"), qPrintable(runs[3]));
        QVERIFY(!ok);
        QCOMPARE(message, QStringLiteral("Couldn't install the NVIDIA driver, so what it had installed was taken out again. "
                                         "Check your internet connection and try again."));
    }
    // independent audit of main 2026-12-16: a first driver that failed purged everything that had
    // appeared since the change began, also a `sudo apt install foo` done between two of its runs.
    // Only what apt said the change's runs bring comes out, and never a protected package.
    void a_first_driver_that_fails_takes_out_only_what_it_brought()
    {
        bool ok = true;
        QString message;
        polkit.asked.clear();
        QStringList runs = driverRuns(QStringLiteral("*install\\ --no-remove*"), QStringLiteral("nvidia"), &ok, &message, {}, true,
                                      {"roninos-nvidia", "nvidia-driver"}, {}, {}, {"foo"});
        QCOMPARE(runs.size(), 4);
        QVERIFY2(runs[3].endsWith("purge -- nvidia-driver roninos-nvidia"), qPrintable(runs[3]));
        QVERIFY(!ok);
        // a protected package the change brought (polkitd was missing) stays
        runs = driverRuns(QStringLiteral("*install\\ --no-remove*"), QStringLiteral("nvidia"), &ok, &message, {}, true,
                          {"roninos-nvidia", "polkitd"});
        QCOMPARE(runs.size(), 4);
        QVERIFY2(runs[3].endsWith("purge -- roninos-nvidia"), qPrintable(runs[3]));
    }

    // audit 2026-12-16 (sixth): DKMS's build fails with an error, so dpkg stops with the DKMS package
    // half configured. The message says the build failed (not the internet), and that package comes
    // out with the rest.
    void a_first_driver_whose_dkms_build_fails_says_so_and_takes_out_the_half_configured_package()
    {
        bool ok = true;
        QString message;
        polkit.asked.clear();
        const QStringList runs = driverRuns(QStringLiteral("*install\\ --no-remove*"), QStringLiteral("nvidia"), &ok, &message, {}, false,
                                            {"roninos-nvidia", "nvidia-driver"}, {"nvidia-kernel-open-dkms"},
                                            QStringLiteral("Building initial module nvidia-current-open/620.1 for 6.12.57+deb13-amd64\n"
                                                           "Error! Bad return status for module build on kernel: 6.12.57+deb13-amd64 (x86_64)\n"
                                                           "dpkg: error processing package nvidia-kernel-open-dkms (--configure):\n"
                                                           " installed nvidia-kernel-open-dkms package post-installation script subprocess "
                                                           "returned error exit status 10\n"
                                                           "E: Sub-process /usr/bin/dpkg returned an error code (1)\n"));
        QCOMPARE(runs.size(), 4);
        QVERIFY2(runs[3].endsWith("purge -- nvidia-driver nvidia-kernel-open-dkms roninos-nvidia"), qPrintable(runs[3]));
        QVERIFY(!ok);
        QCOMPARE(message, QStringLiteral("The NVIDIA driver couldn't be built for this system's kernel, so it was taken out again. "
                                         "Try again after the next update."));
    }
    // review of audit 2026-12-16 (sixth): a DKMS package left with only its configuration files (rc)
    // from an earlier removal counts as not there before the change: when its build fails, it is
    // half configured and comes out too. Another package left in rc stays as it is.
    void a_driver_package_left_in_config_files_before_comes_out_when_its_build_fails()
    {
        bool ok = true;
        QString message;
        polkit.asked.clear();
        statusBefore = QStringLiteral("Package: nvidia-kernel-open-dkms\nStatus: deinstall ok config-files\nVersion: 1\n\n"
                                      "Package: old-tool\nStatus: deinstall ok config-files\nVersion: 1\n\n");
        const QStringList runs = driverRuns(QStringLiteral("*install\\ --no-remove*"), QStringLiteral("nvidia"), &ok, &message, {}, false,
                                            {"roninos-nvidia"}, {"nvidia-kernel-open-dkms"},
                                            QStringLiteral("dpkg: error processing package nvidia-kernel-open-dkms (--configure):\n"));
        QCOMPARE(runs.size(), 4);
        QVERIFY2(runs[3].endsWith("purge -- nvidia-kernel-open-dkms roninos-nvidia"), qPrintable(runs[3]));
    }
    void a_first_driver_that_cannot_be_taken_out_says_so()
    {
        bool ok = true;
        QString message;
        polkit.asked.clear();
        const QStringList runs = driverRuns(QStringLiteral("*purge\\ --\\ roninos-nvidia"), QStringLiteral("nvidia"), &ok, &message, {}, false,
                                            {"roninos-nvidia"});
        QCOMPARE(runs.size(), 4);
        QVERIFY(!ok);
        QCOMPARE(message, QStringLiteral("The NVIDIA driver couldn't be built for this system's kernel, and RoninHub couldn't take it out "
                                         "again. Try installing it again after the next update."));
    }

    // The removal fails (apt or dpkg stops): nothing is installed after it, and the person is told
    // (restored after audit 2026-12-15 found it gone).
    void a_failed_removal_changes_nothing()
    {
        bool ok = true;
        QString message;
        polkit.asked.clear();
        const QStringList runs = driverRuns(QStringLiteral("*purge*"), QStringLiteral("nvidia"), &ok, &message);
        QCOMPARE(runs.size(), 2);   // download, purge (fails): no install after it
        QVERIFY2(runs[1].contains(" purge "), qPrintable(runs[1]));
        QVERIFY(!ok);
        QCOMPARE(message, QStringLiteral("Couldn't install the NVIDIA driver. Check your internet connection and try again."));
    }

    // Steam from Discover (owner, 23 Dec): the caller gives only the name. The lists and the .deb come
    // with an apt of their own, then it is installed as a downloaded file, all in one job.
private:
    QByteArray keyFetcher;   // what fetches a maker's key in vendorRuns
    QStringList vendorRuns(const QString &failOn, const QByteArray &output, bool *ok, QString *message, QString *error = nullptr,
                           const QString &package = QStringLiteral("steam-launcher"), const QString &brings = QStringLiteral("steam-launcher"))
    {
        const QString log = state.path() + "/apt-v.log", apt = state.path() + "/apt-get-v", deb = state.path() + "/brought.deb";
        const QString tree = state.path() + "/tree";
        QDir(tree).removeRecursively();
        QDir().mkpath(tree + "/DEBIAN");
        const auto write = [](const QString &file, const QByteArray &text) {
            QFile f(file);
            f.open(QIODevice::WriteOnly | QIODevice::Truncate);
            f.write(text);
        };
        write(tree + "/DEBIAN/control", "Package: " + brings.toUtf8() + "\nVersion: 1\nArchitecture: all\nMaintainer: V <v@example.org>\nDescription: t\n t\n");
        QProcess::execute("dpkg-deb", {"--build", "--root-owner-group", tree, deb});
        // what Steam needs from Valve comes with it
        const QString need = package == QLatin1String("steam-launcher") ? QStringLiteral("steam-libs-amd64") : QString();
        if (!need.isEmpty()) {
            write(tree + "/DEBIAN/control", "Package: " + need.toUtf8() + "\nVersion: 1\nArchitecture: all\nMaintainer: V <v@example.org>\nDescription: t\n t\n");
            QProcess::execute("dpkg-deb", {"--build", "--root-owner-group", tree, state.path() + "/need.deb"});
        }
        write(state.path() + "/apt-v.out", output);
        write(state.path() + "/status-v", "");
        QFile::remove(log);
        write(apt, QStringLiteral("#!/bin/sh\necho \"$*\" >> %1\ncase \"$*\" in -s*) exit 0;; esac\n"
                                  "case \"$*\" in *' update') cp %4/vendor/apt.conf %4/seen.conf; cp %4/vendor/source.list %4/seen.list;; esac\n"
                                  "case \"$*\" in %2) cat %4/apt-v.out; exit 100;; esac\n"
                                  "case \"$*\" in *' download '*) cp %3 ./got.deb; %5;; esac\nexit 0\n")
                       .arg(log, failOn, deb, state.path(), need.isEmpty() ? QStringLiteral(":") : "cp " + state.path() + "/need.deb ./" + need + "_1_all.deb").toUtf8());
        QFile::setPermissions(apt, QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner);
        qputenv("RONINHUB_APT_GET", QFile::encodeName(apt));
        qputenv("RONINHUB_DPKG_STATUS", QFile::encodeName(state.path() + "/status-v"));
        qputenv("RONINHUB_VENDOR_APPS", SHIPPED_DATA "/vendor-apps.json");
        qputenv("RONINHUB_APT_HELPER", keyFetcher.isEmpty() ? QByteArray("/bin/false") : keyFetcher);   // never the maker's real site
        const auto unset = qScopeGuard([] {
            for (const char *v : {"RONINHUB_APT_GET", "RONINHUB_DPKG_STATUS", "RONINHUB_VENDOR_APPS", "RONINHUB_APT_HELPER"})
                qunsetenv(v);
        });
        QSignalSpy finished(service, &HubService::Finished);
        polkit.asked.clear();
        QDBusMessage call = callHelper("InstallDeb");
        call << package;
        QDBusPendingCallWatcher started(QDBusConnection::sessionBus().asyncCall(call, 20000));
        const bool answered = QTest::qWaitFor([&] { return !polkit.asked.isEmpty() || started.isFinished(); }, 5000);
        polkit.answerWaiting(true);
        if (answered && QTest::qWaitFor([&] { return started.isFinished(); }, 5000) && started.isError()) {
            if (error)
                *error = started.error().name();
            return {};
        }
        if (!QTest::qWaitFor([&] { return finished.size() == 1; }, 10000))
            return {};
        *ok = finished.first().at(1).toBool();
        *message = finished.first().at(2).toString();
        QFile f(log);
        return f.open(QIODevice::ReadOnly) ? QString::fromUtf8(f.readAll()).split('\n', Qt::SkipEmptyParts) : QStringList{};
    }
private slots:
    void a_makers_own_deb_is_fetched_apart_checked_and_installed_in_one_job()
    {
        bool ok = false;
        QString message;
        const QStringList runs = vendorRuns("never", {}, &ok, &message);
        QCOMPARE(polkit.asked, QStringList{"org.roninos.hub.install 1"});   // the store's password, once
        QVERIFY2(ok, qPrintable(message));
        QVERIFY2(runs.size() == 7, qPrintable(runs.join('\n')));
        const QString conf = "-c " + state.path() + "/vendor/apt.conf ";
        QVERIFY2(runs[0].endsWith(conf + "update"), qPrintable(runs[0]));
        QVERIFY2(runs[1].endsWith(conf + "download steam-launcher steam-libs-amd64"), qPrintable(runs[1]));
        // each is looked at first, what it needs and then itself
        QVERIFY2(runs[2].startsWith("-s ") && runs[2].contains(state.path() + "/spool/"), qPrintable(runs[2]));
        QVERIFY2(runs[3].startsWith("-s ") && runs[3].contains(state.path() + "/spool/"), qPrintable(runs[3]));
        QVERIFY2(runs[4].contains("-y -o Dpkg::Options::=--force-confmiss install --no-remove --install-recommends -- " + state.path() + "/spool/"), qPrintable(runs[4]));
        QCOMPARE(runs[4].count(state.path() + "/spool/"), 2);   // what it needs goes in with it, in one go
        // this .deb brings no source, so RoninHub leaves it one: what its maker recommends may be only there
        QVERIFY2(runs[5].contains(" -c " + state.path() + "/own-sources/apt.conf ") && runs[5].endsWith(" update"), qPrintable(runs[5]));
        QVERIFY2(runs[6].startsWith("-s ") && runs[6].contains(" install --install-recommends -- " + state.path() + "/spool/"), qPrintable(runs[6]));
        QFile seen(state.path() + "/seen.list");
        QVERIFY(seen.open(QIODevice::ReadOnly));
        QCOMPARE(QString::fromUtf8(seen.readAll()),
                 QStringLiteral("deb [arch=amd64 signed-by=" SHIPPED_DATA "/keys/steam.gpg] https://repo.steampowered.com/steam stable steam\n"));
        QVERIFY(QFile::exists(state.path() + "/files/steam-launcher"));   // Library, Updates and removing it know it
        QVERIFY(!QFile::exists(state.path() + "/vendor"));
        QVERIFY(QDir(state.path() + "/spool").isEmpty());
        QFile::remove(state.path() + "/files/steam-launcher");
    }
    // Signal's .deb brings no source: without RoninHub's it would never be updated.
    void an_app_whose_deb_brings_no_source_gets_its_makers()
    {
        QTemporaryDir list, prefs;
        qputenv("RONINHUB_APT_PREFERENCES", QFile::encodeName(prefs.path()));
        const auto unset = qScopeGuard([] { qunsetenv("RONINHUB_APT_PREFERENCES"); });
        const QByteArray before = qgetenv("RONINHUB_SOURCES_DIR");
        qputenv("RONINHUB_SOURCES_DIR", QFile::encodeName(list.path()));
        const auto back = qScopeGuard([&] { before.isEmpty() ? qunsetenv("RONINHUB_SOURCES_DIR") : qputenv("RONINHUB_SOURCES_DIR", before); });
        const QString record = state.path() + "/files/signal-desktop";
        const auto contents = [](const QString &file) {
            QFile f(file);
            return f.open(QIODevice::ReadOnly) ? QString::fromUtf8(f.readAll()) : QString();
        };
        bool ok = false;
        QString message;
        vendorRuns("never", {}, &ok, &message, nullptr, "signal-desktop", "signal-desktop");
        QVERIFY2(ok, qPrintable(message));
        const QString own = list.filePath("roninhub-signal-desktop.sources");
        QVERIFY(contents(own).endsWith("Types: deb\nURIs: https://updates.signal.org/desktop/apt\nSuites: xenial\nComponents: main\n"
                                       "Architectures: amd64\nSigned-By: " + state.path() + "/keys/signal-desktop.gpg\n"));
        QVERIFY(QFile::permissions(own) & QFile::ReadOther);   // apt reads it as its own user
        QCOMPARE(contents(record), own + "\n");
        QVERIFY(contents(prefs.filePath("roninhub-signal-desktop.pref")).contains("Pin: origin \"updates.signal.org\""));
        QFile ourKey(state.path() + "/keys/signal-desktop.gpg"), shipped(SHIPPED_DATA "/keys/signal.gpg");
        QVERIFY(ourKey.open(QIODevice::ReadOnly) && shipped.open(QIODevice::ReadOnly) && ourKey.readAll() == shipped.readAll());
        QVERIFY(!QFile::exists(state.path() + "/sources-from-before/signal-desktop"));
        // the person has Signal's source already: a second one with another key would stop apt
        QVERIFY(QFile::remove(own));
        QFile mine(list.filePath("signal.list"));
        QVERIFY(mine.open(QIODevice::WriteOnly) && mine.write("deb [signed-by=/k.gpg] https://updates.signal.org/desktop/apt/ xenial main\n") > 0);
        mine.close();
        vendorRuns("never", {}, &ok, &message, nullptr, "signal-desktop", "signal-desktop");
        QVERIFY2(ok, qPrintable(message));
        QVERIFY(!QFile::exists(own));
        QCOMPARE(contents(record), mine.fileName() + "\n");
        QCOMPARE(contents(state.path() + "/sources-from-before/signal-desktop"), mine.fileName() + "\n");
        QFile::remove(state.path() + "/sources-from-before/signal-desktop");
        QFile::remove(record);
    }
    // Owner, 26 Dec: nobody renews a key by hand. The maker's new one is kept only if it signs its source.
    void a_makers_new_key_is_fetched_when_its_source_is_no_longer_signed_with_the_old()
    {
        const QString helper = state.path() + "/apt-helper", kept = state.path() + "/keys/steam-launcher.gpg", asked = state.path() + "/key-asked";
        const auto fetcher = [&](const QByteArray &gives) {
            QFile f(helper);
            QVERIFY(f.open(QIODevice::WriteOnly | QIODevice::Truncate));
            f.write("#!/bin/sh\nfor last; do :; done\necho \"$*\" > " + QFile::encodeName(asked) + "\nprintf '" + gives + "' > \"$last\"\n");
            f.close();
            QVERIFY(QFile::setPermissions(helper, QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner));
            keyFetcher = QFile::encodeName(helper);
        };
        const auto back = qScopeGuard([&] { keyFetcher.clear(); QFile::remove(kept); QFile::remove(state.path() + "/files/steam-launcher"); });
        const QByteArray refused = "E: The repository 'https://repo.steampowered.com/steam stable InRelease' is not signed.\n";
        bool ok = false;
        QString message;
        // refused with the key it has, taken with the new one: apt's double looks at which one the source names
        fetcher("\\231new key");
        QStringList runs = vendorRuns(QStringLiteral("*' update') grep -q /vendor/key.gpg %1/vendor/source.list && exit 0; cat %1/apt-v.out; exit 100;; never").arg(state.path()), refused, &ok, &message);
        QVERIFY2(ok, qPrintable(message));
        QCOMPARE(runs.filter("/vendor/apt.conf update").size(), 2);   // refused, then taken
        QFile now(kept);
        QVERIFY(now.open(QIODevice::ReadOnly));
        QCOMPARE(now.readAll(), QByteArray("\x99new key"));
        QFile how(asked);
        QVERIFY(how.open(QIODevice::ReadOnly) && how.readAll().contains("download-file https://repo.steampowered.com/steam/archive/stable/steam.gpg "));
        QVERIFY(!QFile::exists(state.path() + "/vendor"));
        // one that doesn't sign it, or no key at all: not kept, and nothing goes in
        QVERIFY(QFile::remove(kept));
        for (const QByteArray &gives : {QByteArray("\\231wrong"), QByteArray("<html>")}) {
            fetcher(gives);
            ok = true;
            runs = vendorRuns("*' update'", refused, &ok, &message);
            QVERIFY(!ok);
            QVERIFY2(message.contains("isn't signed by Valve"), qPrintable(message));
            QVERIFY(!QFile::exists(kept));
            QVERIFY(!QFile::exists(state.path() + "/vendor"));
            QVERIFY(std::none_of(runs.begin(), runs.end(), [](const QString &r) { return r.contains(" download ") || r.contains("-y install"); }));
        }
    }
    // Review 26 Dec: while a key is fetched apt doesn't run, but the job does.
    void while_a_key_is_fetched_data()
    {
        QTest::addColumn<bool>("shutdown");
        QTest::newRow("the helper stays") << false;
        QTest::newRow("a shutdown isn't held back") << true;
    }
    void while_a_key_is_fetched()
    {
        QFETCH(bool, shutdown);
        const QString helper = state.path() + "/apt-helper-slow", fetching = state.path() + "/fetching";
        const auto put = [](const QString &path, const QByteArray &text) {
            QFile f(path);
            QVERIFY(f.open(QIODevice::WriteOnly | QIODevice::Truncate) && f.write(text) == text.size());
        };
        put(helper, "#!/bin/sh\n: > " + QFile::encodeName(fetching) + "\nexec sleep 30\n");
        QVERIFY(QFile::setPermissions(helper, QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner));
        put(state.path() + "/status-v", "");
        aptScript("*' update') echo \"E: The repository 'https://repo.steampowered.com/steam stable InRelease' is not signed.\"; exit 100;;\n");
        qputenv("RONINHUB_DPKG_STATUS", QFile::encodeName(state.path() + "/status-v"));
        qputenv("RONINHUB_VENDOR_APPS", SHIPPED_DATA "/vendor-apps.json");
        qputenv("RONINHUB_APT_HELPER", QFile::encodeName(helper));
        auto *idle = service->findChild<QTimer *>("idle");
        QVERIFY(idle);
        const int minute = idle->interval();
        const auto back = qScopeGuard([&] {
            idle->setInterval(minute);
            for (const char *v : {"RONINHUB_APT_GET", "RONINHUB_DPKG_STATUS", "RONINHUB_VENDOR_APPS", "RONINHUB_APT_HELPER"})
                qunsetenv(v);
        });
        QSignalSpy finished(service, &HubService::Finished);
        const auto w = askFor("InstallDeb", "steam-launcher");
        QVERIFY2(!w->isError(), qPrintable(w->error().message()));
        QTRY_VERIFY(QFile::exists(fetching));
        QVERIFY(QFile::remove(fetching));
        int stopped = 0;
        if (shutdown) {
            service->stopWhenIdle([&] { ++stopped; });
            QTRY_COMPARE_WITH_TIMEOUT(stopped, 1, 5000);
        } else {
            idle->setInterval(50);
            QVERIFY(service->Busy());   // any program's question starts the minute again
            QTest::qWait(400);
            const bool stays = idle->isActive();   // it looked, and looks again: one that goes stops it for good
            idle->setInterval(minute);
            QVERIFY(cancelFrom(QDBusConnection::sessionBus(), QDBusPendingReply<QString>(*w).value()));
            QTRY_COMPARE_WITH_TIMEOUT(finished.size(), 1, 5000);
            QVERIFY(stays);
        }
        QCOMPARE(finished.size(), 1);
        QCOMPARE(finished.first().at(1).toBool(), false);
        QVERIFY(!QFile::exists(state.path() + "/vendor"));
        QVERIFY(!QFile::exists(state.path() + "/keys/steam-launcher.gpg"));
    }
    // Brave's needs a package only Brave has: it is asked for with it, and without it nothing goes in.
    void what_only_the_maker_has_is_fetched_with_the_app()
    {
        bool ok = true;
        QString message;
        const QStringList runs = vendorRuns("never", {}, &ok, &message, nullptr, "brave-browser", "brave-browser");
        QCOMPARE(runs.size(), 2);
        QVERIFY2(runs[1].endsWith(" download brave-browser brave-keyring"), qPrintable(runs[1]));
        QVERIFY(!ok);
        QVERIFY(QDir(state.path() + "/spool").isEmpty());
        QVERIFY(!QFile::exists(state.path() + "/files/brave-browser"));
    }
    void a_makers_own_deb_is_cancelled_while_it_is_fetched()
    {
        QFile::remove(state.path() + "/apt.log");
        aptScript("*' download '*) exec sleep 30;;\n");
        QFile empty(state.path() + "/status-v");
        QVERIFY(empty.open(QIODevice::WriteOnly | QIODevice::Truncate));
        empty.close();
        qputenv("RONINHUB_DPKG_STATUS", QFile::encodeName(empty.fileName()));
        qputenv("RONINHUB_VENDOR_APPS", SHIPPED_DATA "/vendor-apps.json");
        const auto unset = qScopeGuard([] {
            for (const char *v : {"RONINHUB_APT_GET", "RONINHUB_DPKG_STATUS", "RONINHUB_VENDOR_APPS"})
                qunsetenv(v);
        });
        QSignalSpy finished(service, &HubService::Finished);
        const auto w = askFor("InstallDeb", "steam-launcher");
        QVERIFY2(!w->isError(), qPrintable(w->error().message()));
        QTRY_VERIFY(aptLog().contains(" download steam-launcher"));
        QVERIFY(cancelFrom(QDBusConnection::sessionBus(), QDBusPendingReply<QString>(*w).value()));
        QTRY_COMPARE_WITH_TIMEOUT(finished.size(), 1, 5000);
        QCOMPARE(finished.first().at(1).toBool(), false);
        QCOMPARE(finished.first().at(2).toString(), QString());
        QVERIFY(!QFile::exists(state.path() + "/vendor"));
        QVERIFY(!aptLog().contains(" -y "));   // the folder of the test may be called "...-y..." too
    }
    void a_makers_deb_that_isnt_right_is_never_installed()
    {
        bool ok = true;
        QString message;
        QStringList runs = vendorRuns("*' update'", "E: The repository 'https://repo.steampowered.com/steam stable InRelease' is not signed.\n", &ok, &message);
        QCOMPARE(runs.size(), 1);
        QVERIFY(!ok);
        QCOMPARE(message, QStringLiteral("Couldn't install Steam: what Valve's server sent isn't signed by Valve, so nothing was installed. Try again later."));
        ok = true;
        runs = vendorRuns("*' download '*", "E: Failed to fetch https://x/y.deb  Hash Sum mismatch\n", &ok, &message);
        QCOMPARE(runs.size(), 2);
        QVERIFY(!ok);
        QVERIFY2(message.contains("isn't signed by Valve"), qPrintable(message));
        // another package under that name
        ok = true;
        runs = vendorRuns("never", {}, &ok, &message, nullptr, "steam-launcher", "other-thing");
        QVERIFY(!ok);
        QVERIFY(std::none_of(runs.begin(), runs.end(), [](const QString &r) { return r.contains("-y install"); }));
        QVERIFY(!QFile::exists(state.path() + "/files/steam-launcher"));
        QVERIFY(!QFile::exists(state.path() + "/vendor"));
        QVERIFY(QDir(state.path() + "/spool").isEmpty());
        // only what the list names
        QString error;
        QVERIFY(vendorRuns("never", {}, &ok, &message, &error, "steam-installer").isEmpty());
        QCOMPARE(error, QStringLiteral("org.roninos.Hub1.Error.NotAnApp"));
        QVERIFY(polkit.asked.isEmpty());
    }

    // A file approved while another job runs is refused as busy: it must not reach apt, nor
    // replace the spool copy the running job reads (audit 2026-12-13).
    void a_file_approved_while_a_job_runs_is_refused_as_busy()
    {
        const QString apt = state.path() + "/apt-get";
        QFile script(apt);
        QVERIFY(script.open(QIODevice::WriteOnly | QIODevice::Truncate));
        script.write("#!/bin/sh\nsleep 3\n");
        script.close();
        script.setPermissions(QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner);
        qputenv("RONINHUB_APT_GET", QFile::encodeName(apt));
        const QString deb = state.path() + "/app.deb";
        QFile f(deb);
        QVERIFY(f.open(QIODevice::WriteOnly | QIODevice::Truncate));
        f.write("!<arch>\n");
        f.close();
        QSignalSpy finished(service, &HubService::Finished);
        polkit.asked.clear();
        QDBusMessage driver = callHelper("InstallDriver");
        driver << QStringLiteral("nvidia");
        QDBusPendingCallWatcher first(QDBusConnection::sessionBus().asyncCall(driver, 20000));
        QTRY_COMPARE(polkit.asked.size(), 1);
        QDBusMessage file = callHelper("InstallFile");
        file << deb;
        QDBusPendingCallWatcher second(QDBusConnection::sessionBus().asyncCall(file, 20000));
        QTRY_COMPARE(polkit.asked.size(), 2);
        polkit.answerWaiting(true);  // both at once: the driver's job starts first
        QTRY_VERIFY(first.isFinished() && second.isFinished());
        QVERIFY2(!first.isError(), qPrintable(first.error().message()));
        QCOMPARE(second.error().name(), QStringLiteral("org.roninos.Hub1.Error.Busy"));
        QTRY_COMPARE_WITH_TIMEOUT(finished.size(), 1, 15000);
        qunsetenv("RONINHUB_APT_GET");
    }

    // independent audit of main 2026-12-16: Progress and Finished went out on the system bus to
    // everyone, so each user's RoninHub saw (and kept for ever) the jobs of the others. They go only
    // to the connection that asked for the job.
    void finished_goes_only_to_whoever_asked()
    {
        SignalCount mine, theirs;
        QDBusConnection other = QDBusConnection::connectToBus(QDBusConnection::SessionBus, "bystander");
        QVERIFY(QDBusConnection::sessionBus().connect("org.roninos.Hub1", "/org/roninos/Hub1", "org.roninos.Hub1", "Finished", &mine,
                                                      SLOT(onFinished(QString, bool, QString))));
        QVERIFY(other.connect("org.roninos.Hub1", "/org/roninos/Hub1", "org.roninos.Hub1", "Finished", &theirs,
                              SLOT(onFinished(QString, bool, QString))));
        bool ok = false;
        refreshWith("nonet", 0, &ok);   // asked on this test's own connection
        QTRY_COMPARE(mine.finished, 1);
        QTest::qWait(500);
        QCOMPARE(theirs.finished, 0);
        QDBusConnection::disconnectFromBus("bystander");
    }

    // independent audit of main 2026-12-16: "Restart to update" ran systemctl reboot as root, past
    // every inhibitor (a backup, a burn) and the sessions of other people signed in, and an admin
    // does it without a password. It is turned away while something blocks shutting down, or while
    // someone else is signed in, saying who. Real outputs of systemd 259's systemd-inhibit --list
    // and loginctl list-sessions -j (names changed), see fixtures/restart.
    void restart_to_update_waits_for_inhibitors_and_other_people()
    {
        const QString link = state.path() + "/system-update-inh", ctl = state.path() + "/systemctl-inh";
        const QString log = state.path() + "/systemctl-inh.log";
        qputenv("RONINHUB_SYSTEM_UPDATE", QFile::encodeName(link));
        auto tool = [&](const QString &path, const QString &body) {
            QFile f(path);
            QVERIFY(f.open(QIODevice::WriteOnly | QIODevice::Truncate));
            f.write(body.toUtf8());
            f.close();
            f.setPermissions(QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner);
        };
        tool(ctl, QStringLiteral("#!/bin/sh\necho \"$*\" >> %1\n").arg(log));
        qputenv("RONINHUB_SYSTEMCTL", QFile::encodeName(ctl));
        // the sessions as logind lists them, with this caller as "ana"
        const QString me = QString::number(getuid());
        // show-session answers each session's state as logind does ("active", or `closing` for that one)
        auto sessions = [&](const QString &fixture, const QString &closing = QStringLiteral("none")) {
            QString json = text(QStringLiteral(FIXTURES "/restart/") + fixture);
            json.replace(QStringLiteral("\"uid\":1000"), QStringLiteral("\"uid\":") + me);
            tool(state.path() + "/loginctl",
                 QStringLiteral("#!/bin/sh\ncase \"$*\" in\n\"list-sessions -j\") cat <<'EOF'\n%1EOF\n;;\n"
                                "\"show-session %2 -p State --value\") echo closing ;;\n"
                                "show-session*) echo active ;;\nesac\n").arg(json, closing));
        };
        // logind's inhibitors, read over D-Bus (audit of lab/roninhub-audit8: systemd-inhibit --list
        // was cut by columns, and a name or reason in Chinese or Japanese shifted them, so the block
        // went unseen). The ones every PC has, as systemd 259 lists them (delays and handle-* blocks):
        const QList<FakeInhibitor> everyPc{
            {"sleep", "UPower", "Pause device polling", "delay", 0, 1508},
            {"sleep", "NetworkManager", "NetworkManager needs to turn off networks", "delay", 0, 1236},
            {"shutdown", "Unattended Upgrades Shutdown", "Stop ongoing upgrades or perform upgrades before shutdown", "delay", 0, 1342},
            {"handle-power-key:handle-suspend-key:handle-hibernate-key:handle-lid-switch", "PowerDevil", "KDE handles power events", "block", 1000, 1979},
            {"sleep", "Screen Locker", "Ensuring that the screen gets locked before going to sleep", "delay", 1000, 1792}};
        auto inhibitors = [&](const QList<FakeInhibitor> &more) { logind.set(everyPc + more); };
        qputenv("RONINHUB_LOGINCTL", QFile::encodeName(state.path() + "/loginctl"));
        QFile staged(state.path() + "/staged");
        QVERIFY(staged.open(QIODevice::WriteOnly));
        staged.write("bash 5.3\n");
        staged.close();
        auto restart = [&](QDBusError *e) {
            polkit.asked.clear();
            QDBusPendingCallWatcher w(QDBusConnection::sessionBus().asyncCall(callHelper("RestartToUpdate"), 20000));
            QTRY_COMPARE(polkit.asked, QStringList{"org.roninos.hub.update 1"});
            polkit.answerWaiting(true);
            QTRY_VERIFY(w.isFinished());
            *e = w.error();
        };
        QFile::remove(log);
        QDBusError e;
        // a backup holds off shutting down
        sessions("sessions-alone.json");
        inhibitors({{"shutdown", "Backup", "Copying your files", "block", 1000, 3619}});
        restart(&e);
        QCOMPARE(e.name(), QStringLiteral("org.roninos.Hub1.Error.Inhibited"));
        QVERIFY2(e.message().contains("Backup") && e.message().contains("Copying your files"), qPrintable(e.message()));
        QVERIFY(!QFile::exists(log));
        QVERIFY(!QFileInfo(link).isSymLink());
        // someone else is signed in (the login screen's own session doesn't count)
        inhibitors({});
        sessions("sessions-two.json");
        restart(&e);
        QCOMPARE(e.name(), QStringLiteral("org.roninos.Hub1.Error.OthersSignedIn"));
        QVERIFY2(e.message().contains("luis") && !e.message().contains("_greetd"), qPrintable(e.message()));
        QVERIFY(!QFile::exists(log));
        QVERIFY(!QFileInfo(link).isSymLink());
        // review of lab/roninhub-audit8: a block-weak inhibitor holds off a restart too (real
        // systemd 259 output)
        sessions("sessions-alone.json");
        inhibitors({{"shutdown", "Backup", "Copying your files", "block-weak", 1000, 3619366}});
        restart(&e);
        QCOMPARE(e.name(), QStringLiteral("org.roninos.Hub1.Error.Inhibited"));
        QVERIFY2(e.message().contains("Backup: Copying your files") && !e.message().contains("Screen Locker"), qPrintable(e.message()));
        QVERIFY(!QFile::exists(log));
        // a name and a reason in Chinese, one of several things it holds off
        inhibitors({{"shutdown:sleep", QStringLiteral("备份"), QStringLiteral("正在复制您的文件"), "block", 1000, 4242}});
        restart(&e);
        QCOMPARE(e.name(), QStringLiteral("org.roninos.Hub1.Error.Inhibited"));
        QVERIFY2(e.message().contains(QStringLiteral("备份: 正在复制您的文件")), qPrintable(e.message()));
        QVERIFY(!QFile::exists(log));
        // ...and someone who signed out, leaving a process behind ("closing"), isn't signed in
        inhibitors({});
        sessions("sessions-two.json", QStringLiteral("7"));
        restart(&e);
        QVERIFY2(!e.isValid(), qPrintable(e.message()));
        QCOMPARE(text(log), QStringLiteral("reboot\n"));
        QFile::remove(log);
        QFile::remove(link);
        // review of #52: logind that doesn't answer isn't "nothing in the way": no restart
        sessions("sessions-alone.json");
        logind.setFails(true);
        restart(&e);
        logind.setFails(false);
        QCOMPARE(e.name(), QStringLiteral("org.roninos.Hub1.Error.Failed"));
        QVERIFY2(e.message().contains("Try again"), qPrintable(e.message()));
        QVERIFY(!QFile::exists(log));
        QVERIFY(!QFileInfo(link).isSymLink());
        // ...nor is a loginctl that fails, or says something that is no list
        for (const char *broken : {"#!/bin/sh\nexit 1\n", "#!/bin/sh\necho 'Failed to list sessions'\n"}) {
            tool(state.path() + "/loginctl", QString::fromLatin1(broken));
            restart(&e);
            QCOMPARE(e.name(), QStringLiteral("org.roninos.Hub1.Error.Failed"));
            QVERIFY(!QFile::exists(log));
            QVERIFY(!QFileInfo(link).isSymLink());
        }
        // nothing in the way (delay inhibitors and handle-* blocks don't hold a restart)
        sessions("sessions-alone.json");
        restart(&e);
        QVERIFY2(!e.isValid(), qPrintable(e.message()));
        QCOMPARE(text(log), QStringLiteral("reboot\n"));
        QFile::remove(link);
        qunsetenv("RONINHUB_SYSTEM_UPDATE");
        qunsetenv("RONINHUB_SYSTEMCTL");
        qunsetenv("RONINHUB_LOGINCTL");
        logind.set({});
    }

    void restart_to_update_links_system_update_and_reboots()
    {
        const QString link = state.path() + "/system-update", ctl = state.path() + "/systemctl";
        qputenv("RONINHUB_SYSTEM_UPDATE", QFile::encodeName(link));
        QFile login(state.path() + "/loginctl-none");   // nobody else signed in
        QVERIFY(login.open(QIODevice::WriteOnly | QIODevice::Truncate));
        login.write("#!/bin/sh\necho '[]'\n");
        login.close();
        login.setPermissions(QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner);
        qputenv("RONINHUB_LOGINCTL", QFile::encodeName(login.fileName()));
        const auto unsetLogin = qScopeGuard([] { qunsetenv("RONINHUB_LOGINCTL"); });
        QFile script(ctl);
        QVERIFY(script.open(QIODevice::WriteOnly | QIODevice::Truncate));
        script.write(QStringLiteral("#!/bin/sh\necho \"$*\" >> %1/systemctl.log\n").arg(state.path()).toUtf8());
        script.close();
        script.setPermissions(QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner);
        qputenv("RONINHUB_SYSTEMCTL", QFile::encodeName(ctl));
        QFile::remove(state.path() + "/staged");
        polkit.asked.clear();
        QDBusPendingCallWatcher none(QDBusConnection::sessionBus().asyncCall(callHelper("RestartToUpdate"), 5000));
        QTRY_VERIFY(none.isFinished());
        QCOMPARE(none.error().name(), QStringLiteral("org.roninos.Hub1.Error.NothingStaged"));
        QVERIFY(!QFileInfo(link).isSymLink());
        QFile staged(state.path() + "/staged");
        QVERIFY(staged.open(QIODevice::WriteOnly));
        staged.write("bash 5.3\n");
        staged.close();
        // A firmware update (fwupd) already waits on /system-update: left alone, no restart.
        QVERIFY(QDir().mkpath(state.path() + "/fwupd"));
        QVERIFY(QFile::link(state.path() + "/fwupd", link));
        QDBusPendingCallWatcher theirs(QDBusConnection::sessionBus().asyncCall(callHelper("RestartToUpdate"), 20000));
        QTRY_COMPARE(polkit.asked, QStringList{"org.roninos.hub.update 1"});
        polkit.answerWaiting(true);
        QTRY_VERIFY(theirs.isFinished());
        QCOMPARE(theirs.error().name(), QStringLiteral("org.roninos.Hub1.Error.Busy"));
        QCOMPARE(QFileInfo(link).symLinkTarget(), QFileInfo(state.path() + "/fwupd").canonicalFilePath());
        QVERIFY(!QFile::exists(state.path() + "/systemctl.log"));
        QFile::remove(link);
        polkit.asked.clear();
        QDBusPendingCallWatcher go(QDBusConnection::sessionBus().asyncCall(callHelper("RestartToUpdate"), 20000));
        QTRY_COMPARE(polkit.asked, QStringList{"org.roninos.hub.update 1"});
        polkit.answerWaiting(true);
        QTRY_VERIFY(go.isFinished());
        QVERIFY2(!go.isError(), qPrintable(go.error().message()));
        QCOMPARE(QFileInfo(link).symLinkTarget(), QFileInfo(state.path()).canonicalFilePath());
        QCOMPARE(text(state.path() + "/systemctl.log"), QStringLiteral("reboot\n"));
        QFile::remove(link);
        // The restart can't be asked for: said, and the update is not left to start some later
        // restart unannounced (audit 2026-12-13).
        QVERIFY(script.open(QIODevice::WriteOnly | QIODevice::Truncate));
        script.write("#!/bin/sh\nexit 1\n");
        script.close();
        polkit.asked.clear();
        QDBusPendingCallWatcher refused(QDBusConnection::sessionBus().asyncCall(callHelper("RestartToUpdate"), 20000));
        QTRY_COMPARE(polkit.asked, QStringList{"org.roninos.hub.update 1"});
        polkit.answerWaiting(true);
        QTRY_VERIFY(refused.isFinished());
        QCOMPARE(refused.error().name(), QStringLiteral("org.roninos.Hub1.Error.Failed"));
        QVERIFY(!QFileInfo(link).isSymLink());
        qunsetenv("RONINHUB_SYSTEM_UPDATE");
        qunsetenv("RONINHUB_SYSTEMCTL");
    }
};

QTEST_GUILESS_MAIN(TstHelperService)
#include "tst_helperservice.moc"
