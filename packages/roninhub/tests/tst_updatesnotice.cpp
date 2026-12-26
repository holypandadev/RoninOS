#include <QDBusConnection>
#include <QDBusConnectionInterface>
#include <QDir>
#include <QEventLoop>
#include <QFile>
#include <QGuiApplication>
#include <QProcess>
#include <QSignalSpy>
#include <QTemporaryDir>
#include <QTest>
#include <QTimer>
#include <QWindow>
#include <memory>

#include "fakes.h"
#include "hub.h"
#include "notifier.h"
#include "windowbus.h"

// Owner, 26 Dec: "Updates available" stays until it is closed, and it covers Update and Cancel. With the
// Updates page in view it doesn't show, and one already there goes. The notice is the timer's: another
// process, which may be long gone. Needs a session bus of its own.

// org.freedesktop.Notifications: what is on screen.
class Server : public QObject
{
    Q_OBJECT
    Q_CLASSINFO("D-Bus Interface", "org.freedesktop.Notifications")
public:
    QMap<uint, QString> shown;
    int came = 0;
    int closeCalls = 0;
    uint last = 0;

public Q_SLOTS:
    QStringList GetCapabilities() { return {QStringLiteral("actions")}; }
    uint Notify(const QString &, uint, const QString &, const QString &title, const QString &, const QStringList &, const QVariantMap &, int)
    {
        ++came;
        shown.insert(++last, title);
        return last;
    }
    void CloseNotification(uint id)
    {
        ++closeCalls;
        if (shown.remove(id))
            emit NotificationClosed(id, 3);
    }

Q_SIGNALS:
    void NotificationClosed(uint id, uint reason);
    void ActionInvoked(uint id, const QString &action);
};

// RoninHub's window, as far as this goes.
class Window : public QWindow
{
    Q_OBJECT
    Q_PROPERTY(bool updatesShown MEMBER m_updatesShown NOTIFY updatesShownChanged)
    bool m_updatesShown = false;
signals:
    void updatesShownChanged();
};

// The timer's check, in its own process: one update, then it stays while its notice is on screen.
static int check(const QString &dir)
{
    auto *flatpak = new FakeFlatpak;
    auto *debs = new FakeDebs;
    Hub hub(flatpak, debs, [](Catalog &c) { return c.load({}, {}); });
    hub.setFiles(new FakeFiles);
    auto *notifier = new DesktopNotifier;
    hub.setNotifier(notifier);
    hub.setStatusFile(dir + "/updates.json");
    flatpak->updateList = {{"org.example.App", "app/org.example.App/x86_64/stable", "flathub", "2"}};
    hub.load();
    QEventLoop loop;
    QObject::connect(&hub, &Hub::checked, &loop, &QEventLoop::quit);
    hub.checkInBackground();
    if (debs->jobs.isEmpty())
        return 3;
    QTimer::singleShot(0, &hub, [&] { debs->jobs.last()->finish(true, {}); });
    loop.exec();
    if (notifier->waiting()) {
        QObject::connect(notifier, &DesktopNotifier::settled, &loop, &QEventLoop::quit);
        loop.exec();
    }
    return 0;
}

class TstUpdatesNotice : public QObject
{
    Q_OBJECT
    std::unique_ptr<QTemporaryDir> dir;
    std::unique_ptr<Server> server;
    QString serverOn;   // its connection
    std::unique_ptr<Window> window;
    std::unique_ptr<WindowBus> bus;
    std::unique_ptr<QProcess> timer;

    void startServer(const QString &connection, uint last = 0)
    {
        server = std::make_unique<Server>();
        server->last = last;
        serverOn = connection;
        QDBusConnection c = QDBusConnection::connectToBus(QDBusConnection::SessionBus, connection);
        QVERIFY(c.registerObject("/org/freedesktop/Notifications", server.get(), QDBusConnection::ExportAllSlots | QDBusConnection::ExportAllSignals));
        QVERIFY(c.registerService("org.freedesktop.Notifications"));
    }
    void stopServer()
    {
        QDBusConnection(serverOn).unregisterService("org.freedesktop.Notifications");
        QDBusConnection::disconnectFromBus(serverOn);
        server.reset();
    }
    void startCheck()
    {
        QFile::remove(dir->filePath("announced"));
        timer = std::make_unique<QProcess>();
        timer->setProcessChannelMode(QProcess::ForwardedChannels);
        timer->start(QCoreApplication::applicationFilePath(), {"--timer-check", dir->path()});
        QVERIFY(timer->waitForStarted());
    }
    void noticeOnScreen()
    {
        startCheck();
        QTRY_COMPARE_WITH_TIMEOUT(server->shown.values(), QStringList{"Updates available"}, 20000);
        QTest::qWait(300);   // and whatever the check does once it is there
        QCOMPARE(server->shown.size(), 1);
    }
    void open(bool updates)
    {
        QVERIFY(QDBusConnection::sessionBus().registerService("org.roninos.Hub"));
        window = std::make_unique<Window>();
        window->setProperty("updatesShown", updates);
        bus = std::make_unique<WindowBus>(window.get());
        window->show();
        QTRY_VERIFY(window->isExposed());
        QVERIFY(bus->listen());
    }

private slots:
    void init()
    {
        dir = std::make_unique<QTemporaryDir>();
        QVERIFY(QDir(dir->path()).mkdir("run"));
        QVERIFY(QFile::setPermissions(dir->filePath("run"), QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner));
        qputenv("XDG_RUNTIME_DIR", dir->filePath("run").toUtf8());
        startServer("server");
    }
    void cleanup()
    {
        if (timer && timer->state() != QProcess::NotRunning) {
            timer->kill();
            timer->waitForFinished();
        }
        timer.reset();
        (void)bus.release();   // the window's child
        window.reset();
        QDBusConnection::sessionBus().unregisterObject("/org/roninos/Hub");
        QDBusConnection::sessionBus().unregisterService("org.roninos.Hub");
        if (server)
            stopServer();
    }

    // No notice, and the page reads its list again: what the check found is there to see.
    void with_updates_in_view_there_is_no_notice()
    {
        open(true);
        QSignalSpy found(bus.get(), SIGNAL(updatesFound()));
        startCheck();
        QTRY_COMPARE_WITH_TIMEOUT(timer->state(), QProcess::NotRunning, 20000);
        QCOMPARE(timer->exitCode(), 0);
        QCOMPARE(server->came, 0);
        QCOMPARE(found.size(), 1);
    }
    void anywhere_else_it_shows_and_stays_data()
    {
        QTest::addColumn<QString>("where");
        for (const char *w : {"another page", "minimized or on another desktop", "RoninHub closed"})
            QTest::newRow(w) << QString::fromLatin1(w);
    }
    void anywhere_else_it_shows_and_stays()
    {
        QFETCH(QString, where);
        if (where != "RoninHub closed")
            open(where != "another page");
        if (where.startsWith("minimized")) {
            window->hide();
            QTRY_VERIFY(!window->isExposed());
        }
        noticeOnScreen();
        QTest::qWait(500);
        QCOMPARE(server->shown.size(), 1);
        QCOMPARE(timer->state(), QProcess::Running);   // a click on it still opens RoninHub
    }
    void one_on_screen_goes_when_updates_shows_data()
    {
        QTest::addColumn<QString>("how");
        QTest::addColumn<bool>("checkGone");
        for (const char *h : {"the page opens", "the window comes back", "RoninHub opens on it"}) {
            QTest::addRow("%s", h) << QString::fromLatin1(h) << false;
            QTest::addRow("%s, the check gone", h) << QString::fromLatin1(h) << true;   // it waits an hour, no more
        }
    }
    void one_on_screen_goes_when_updates_shows()
    {
        QFETCH(QString, how);
        QFETCH(bool, checkGone);
        if (how == "the page opens")
            open(false);
        if (how == "the window comes back") {
            open(true);
            window->hide();
            QTRY_VERIFY(!window->isExposed());
        }
        noticeOnScreen();
        if (checkGone) {
            timer->kill();
            QVERIFY(timer->waitForFinished());
        }
        if (how == "the page opens")
            window->setProperty("updatesShown", true);
        else if (how == "the window comes back")
            window->show();
        else
            open(true);
        QTRY_VERIFY(server->shown.isEmpty());
        if (!checkGone) {
            QTRY_COMPARE(timer->state(), QProcess::NotRunning);
            QCOMPARE(timer->exitCode(), 0);
        }
        QCOMPARE(server->came, 1);   // leaving without updating brings nothing back
        window->setProperty("updatesShown", false);
        QTest::qWait(300);
        QCOMPARE(server->came, 1);
        window->setProperty("updatesShown", true);   // closed once: there is nothing left to close (VM, 26 Dec)
        QTest::qWait(300);
        QCOMPARE(server->closeCalls, 1);
    }
    // Only that one: not RoninHub's others, nor another app's.
    void the_other_notices_stay()
    {
        open(true);
        DesktopNotifier other;
        other.notify(QStringLiteral("Blender is installed"), {}, QStringLiteral("Open RoninHub"), [] {});
        QTRY_COMPARE(server->shown.values(), QStringList{"Blender is installed"});
        server->shown.insert(90, "Someone's message");
        window->setProperty("updatesShown", false);
        startCheck();
        QTRY_COMPARE_WITH_TIMEOUT(server->shown.size(), 3, 20000);
        QTest::qWait(300);
        window->setProperty("updatesShown", true);
        QTRY_COMPARE(server->shown.size(), 2);
        QTest::qWait(300);
        QCOMPARE(server->shown.values(), (QStringList{"Blender is installed", "Someone's message"}));
    }
    // The desktop's shell started again counts its notices from the start: the number is another's now.
    void a_number_from_before_the_shell_started_again_closes_nothing()
    {
        noticeOnScreen();
        timer->kill();
        QVERIFY(timer->waitForFinished());
        stopServer();
        startServer("server-again", 1);
        server->shown.insert(1, "Someone's message");
        open(true);
        QTest::qWait(500);
        QCOMPARE(server->shown.values(), QStringList{"Someone's message"});
    }
};

int main(int argc, char **argv)
{
    QGuiApplication app(argc, argv);
    if (app.arguments().value(1) == QLatin1String("--timer-check"))
        return check(app.arguments().value(2));
    TstUpdatesNotice t;
    return QTest::qExec(&t, argc, argv);
}
#include "tst_updatesnotice.moc"
