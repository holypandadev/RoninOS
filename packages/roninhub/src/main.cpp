#include <QFileInfo>
#include "timing.h"
#include <QGuiApplication>
#include <QQmlApplicationEngine>
#include <QQuickWindow>
#include <QTimer>
#include <optional>
#include <QtQml/qqmlextensionplugin.h>
#include <cstdio>
#include <clocale>
#include <cstring>
#include <langinfo.h>

#include "cli.h"
#include "windowbus.h"
#include "defaultloader.h"
#include "flatpakbackend.h"
#include "appsdisks.h"
#include "hub.h"
#include "imagenetwork.h"
#include <QQmlNetworkAccessManagerFactory>
#include <QStandardPaths>
#include "register.h"
#include "version.h"

Q_IMPORT_QML_PLUGIN(RoninHubPlugin)

namespace {

// --screenshot <page> <file.png> [--app <id>] [--file <path>] [--size WxH]: draw one page (1280x800 unless
// --size says otherwise), save it, exit.
struct Screenshot {
    QString page, file, app, opened;
    QSize size{1280, 800};
};

std::optional<Screenshot> screenshotArgs(const QStringList &args)
{
    const qsizetype i = args.indexOf(QStringLiteral("--screenshot"));
    if (i < 0)
        return std::nullopt;
    Screenshot s{args.value(i + 1), args.value(i + 2), {}};
    const qsizetype a = args.indexOf(QStringLiteral("--app"));
    if (a >= 0)
        s.app = args.value(a + 1);
    const qsizetype f = args.indexOf(QStringLiteral("--file"));
    if (f >= 0)
        s.opened = args.value(f + 1);
    const qsizetype z = args.indexOf(QStringLiteral("--size"));
    if (z >= 0) {
        const QStringList wh = args.value(z + 1).split(QLatin1Char('x'));
        if (wh.size() == 2 && wh[0].toInt() > 0 && wh[1].toInt() > 0)
            s.size = QSize(wh[0].toInt(), wh[1].toInt());
    }
    return s;
}

// dpkg replaces its status file and flatpak touches .changed at every change.
void watchInstalledApps(Hub *hub)
{
    const QString user = QStandardPaths::writableLocation(QStandardPaths::GenericDataLocation) + QStringLiteral("/flatpak");
    QStringList files{qEnvironmentVariable("RONINHUB_DPKG_STATUS", QStringLiteral("/var/lib/dpkg/status")),
                      qEnvironmentVariable("RONINHUB_FLATPAK_INSTALLATION", QStringLiteral("/var/lib/flatpak")) + QStringLiteral("/.changed"),
                      qEnvironmentVariable("RONINHUB_FLATPAK_USER_INSTALLATION", user) + QStringLiteral("/.changed")};
    for (const AppsDisk &disk : appsDisks())
        files << disk.path + QStringLiteral("/.changed");
    hub->watchInstalled(QStringLiteral("/"), files);
}

// roninhub <file>: the downloaded file a double-click passed (Exec=roninhub %f).
// Continue on the welcome writes this; until then the welcome shows (per user).
QString welcomeFile()
{
    return QStandardPaths::writableLocation(QStandardPaths::GenericStateLocation) + QStringLiteral("/roninhub/welcome-seen");
}

QString fileArgument(const QStringList &args)
{
    for (qsizetype i = 1; i < args.size(); ++i)
        if (!args.at(i).startsWith(QLatin1Char('-')) && args.at(i - 1) != QLatin1String("--page") && QFileInfo(args.at(i)).isFile())
            return QFileInfo(args.at(i)).absoluteFilePath();
    return {};
}

// Qt switches a non-UTF-8 locale to C.UTF-8 itself, but says so on stderr, in the middle of the
// CLI's plain messages. Make the switch quietly first.
void ensureUtf8Locale()
{
    std::setlocale(LC_ALL, "");
    const char *codeset = nl_langinfo(CODESET);
    if (codeset && std::strcmp(codeset, "UTF-8") == 0)
        return;
    qputenv(qEnvironmentVariableIsEmpty("LC_ALL") ? "LC_CTYPE" : "LC_ALL", "C.UTF-8");
    std::setlocale(LC_ALL, "");
}

} // namespace

int main(int argc, char *argv[])
{
    ensureUtf8Locale();
    for (int i = 1; i < argc; ++i) {
        if (std::strcmp(argv[i], "--version") == 0) {
            std::printf("roninhub %s\n", qPrintable(roninhubVersion()));
            return 0;
        }
        if (std::strcmp(argv[i], "--cli") == 0)
            return runCli(argc, argv);
        if (std::strcmp(argv[i], "--flatpak-disk") == 0) {
            QCoreApplication app(argc, argv);
            return runFlatpakDiskWorker(app.arguments().mid(i + 1));
        }
    }
    timingStart();
    QGuiApplication app(argc, argv);
    app.setApplicationName(QStringLiteral("RoninHub"));
    app.setDesktopFileName(QStringLiteral("org.roninos.Hub"));
    const auto shot = screenshotArgs(app.arguments());
    const QString page = pageArgument(app.arguments());
    const QString file = shot ? QString() : fileArgument(app.arguments());
    // one window: a page or a file asked for while RoninHub is open goes to it (owner, 23 Dec: a .deb
    // opened a second one)
    if (!shot && !claimWindow(page, file))
        return 0;

    Hub *hub = makeHub(&app);
    if (!shot)
        hub->setWelcomeState(welcomeFile());
    else if (shot->page == QLatin1String("welcome"))
        hub->setWelcomeState(QStringLiteral("/nonexistent/roninhub-welcome"));  // a picture of the welcome
    registerHub(hub);
    QQmlApplicationEngine engine;
    // screenshots and remote icons: from the disk after the first time
    struct ImageNetworkFactory : QQmlNetworkAccessManagerFactory {
        QNetworkAccessManager *create(QObject *parent) override
        {
            return makeImageNetwork(parent, QStandardPaths::writableLocation(QStandardPaths::GenericCacheLocation) + QStringLiteral("/roninhub/images"));
        }
    } imageNetwork;
    engine.setNetworkAccessManagerFactory(&imageNetwork);
    QObject::connect(&engine, &QQmlApplicationEngine::objectCreationFailed, &app, [] { QCoreApplication::exit(1); }, Qt::QueuedConnection);
    engine.loadFromModule("RoninHub", "Main");
    if (engine.rootObjects().isEmpty())
        return 1;
    auto *window = qobject_cast<QQuickWindow *>(engine.rootObjects().constFirst());
    timingMark(QStringLiteral("window: made"));
    QObject::connect(window, &QQuickWindow::frameSwapped, window, [] { timingMark(QStringLiteral("window: frame")); });

    if (!shot) {
        sayOfflineResult(hub, false);
        // what a cancelled install left: only the one window clears it, as only it knows what is being installed.
        // The timer's check is another process and would clear it under an install (review 25 Dec)
        hub->setSweepFile(QStandardPaths::writableLocation(QStandardPaths::GenericStateLocation) + QStringLiteral("/roninhub/sweep"));
        hub->start();  // loads the update lists in the background
        watchInstalledApps(hub);
        auto *bus = new WindowBus(window);
        // RoninHub's notices: only while its window is behind; a click shows the page they are about
        hub->setWindowActive(window->isActive());
        QObject::connect(window, &QWindow::activeChanged, hub, [hub, window] { hub->setWindowActive(window->isActive()); });
        hub->setPageOpener([window](const QString &page, const QString &app) {
            if (!app.isEmpty())
                window->setProperty("currentApp", app);
            window->setProperty("page", page);
            bringForward(window);
        });
        QObject::connect(bus, &WindowBus::fileOpened, hub, &Hub::openFile);
        QObject::connect(bus, &WindowBus::updatesFound, hub, &Hub::updatesFoundElsewhere);
        if (!file.isEmpty()) {
            hub->openFile(file);
            window->setProperty("page", QStringLiteral("file"));
        } else {
            bus->setPage(page);
        }
        bus->listen();  // last: what another launch asks for comes after this one's own
        QObject::connect(&app, &QCoreApplication::aboutToQuit, hub, [hub] {
            releaseWindow();
            hub->settle();
        });
        return app.exec();
    }

    hub->load();
    hub->refreshUpdateList();
    window->resize(shot->size);
    if (shot->page == QLatin1String("app")) {
        window->setProperty("currentApp", shot->app);
        window->setProperty("page", QStringLiteral("app"));
    } else {
        // the welcome covers the window: draw Discover under it, as on a first open
        window->setProperty("page", shot->page == QLatin1String("welcome") ? QStringLiteral("discover") : shot->page);
    }
    if (!shot->opened.isEmpty())
        hub->openFile(QFileInfo(shot->opened).absoluteFilePath());
    // Give asynchronous icon loads (and reading an opened file) a moment, then grab what is on screen.
    QTimer::singleShot(shot->opened.isEmpty() ? 1500 : 4000, &app, [&] {
        const QImage image = window->grabWindow();
        const bool ok = !image.isNull() && image.save(shot->file);
        if (!ok)
            std::fprintf(stderr, "Couldn't save the screenshot to %s\n", qPrintable(shot->file));
        QCoreApplication::exit(ok ? 0 : 1);
    });
    return app.exec();
}
