#include <QDBusConnection>
#include <QDBusConnectionInterface>
#include <QDBusContext>
#include <QDBusMessage>
#include <QDBusPendingCallWatcher>
#include <QTemporaryDir>
#include <QtTest>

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
        if (flags == 0)
            answerWaiting(false);
    }
};

// Runs on a private session bus (dbus-run-session) standing in for the system bus.
class TstHelperService : public QObject
{
    Q_OBJECT
    QTemporaryDir state;
    QDBusConnection pkBus{QStringLiteral("x")};
    QDBusConnection helperBus{QStringLiteral("y")};
    FakePolkit polkit;
    HubService *service = nullptr;

    QDBusMessage callHelper(const QString &method)
    {
        return QDBusMessage::createMethodCall("org.roninos.Hub1", "/org/roninos/Hub1", "org.roninos.Hub1", method);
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
        helperBus = QDBusConnection::connectToBus(QDBusConnection::SessionBus, "helper");
        service = new HubService;
        service->setTrustRoot(false);  // the test runs as root; ask polkit as for anyone else
        QVERIFY(helperBus.registerObject("/org/roninos/Hub1", service, QDBusConnection::ExportAllSlots | QDBusConnection::ExportAllSignals));
        QVERIFY(helperBus.registerService("org.roninos.Hub1"));
    }
    void cleanupTestCase() { delete service; }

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
        QTRY_COMPARE(polkit.asked, QStringList{"org.roninos.hub.install 1"});
        polkit.answerWaiting(false);
        QTRY_VERIFY(asked.isFinished());
        QCOMPARE(asked.error().name(), QStringLiteral("org.roninos.Hub1.Error.NotAllowed"));
    }
};

QTEST_GUILESS_MAIN(TstHelperService)
#include "tst_helperservice.moc"
