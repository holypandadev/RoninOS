#include <QGuiApplication>
#include <QQmlApplicationEngine>
#include <QQuickWindow>
#include <QTimer>
#include <optional>
#include <QtQml/qqmlextensionplugin.h>
#include <cstdio>
#include <cstring>

#include "cli.h"
#include "defaultloader.h"
#include "hub.h"
#include "register.h"
#include "version.h"

Q_IMPORT_QML_PLUGIN(RoninHubPlugin)

namespace {

// --screenshot <page> <file.png> [--app <id>]: draw one page at 1280x800, save it, exit.
struct Screenshot {
    QString page, file, app;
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
    return s;
}

} // namespace

int main(int argc, char *argv[])
{
    for (int i = 1; i < argc; ++i) {
        if (std::strcmp(argv[i], "--version") == 0) {
            std::printf("roninhub %s\n", qPrintable(roninhubVersion()));
            return 0;
        }
        if (std::strcmp(argv[i], "--cli") == 0)
            return runCli(argc, argv);
    }
    QGuiApplication app(argc, argv);
    app.setApplicationName(QStringLiteral("RoninHub"));
    app.setDesktopFileName(QStringLiteral("org.roninos.Hub"));
    const auto shot = screenshotArgs(app.arguments());

    Hub *hub = makeHub(&app);
    registerHub(hub);
    QQmlApplicationEngine engine;
    QObject::connect(&engine, &QQmlApplicationEngine::objectCreationFailed, &app, [] { QCoreApplication::exit(1); }, Qt::QueuedConnection);
    engine.loadFromModule("RoninHub", "Main");
    if (engine.rootObjects().isEmpty())
        return 1;
    auto *window = qobject_cast<QQuickWindow *>(engine.rootObjects().constFirst());

    if (!shot) {
        hub->start();  // loads the update lists in the background
        return app.exec();
    }

    hub->load();
    hub->refreshUpdateList();
    if (shot->page == QLatin1String("app")) {
        window->setProperty("currentApp", shot->app);
        window->setProperty("page", QStringLiteral("app"));
    } else {
        window->setProperty("page", shot->page);
    }
    // Give asynchronous icon loads a moment, then grab what is on screen.
    QTimer::singleShot(1500, &app, [&] {
        const QImage image = window->grabWindow();
        const bool ok = !image.isNull() && image.save(shot->file);
        if (!ok)
            std::fprintf(stderr, "Couldn't save the screenshot to %s\n", qPrintable(shot->file));
        QCoreApplication::exit(ok ? 0 : 1);
    });
    return app.exec();
}
