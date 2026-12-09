#include <QGuiApplication>
#include <QQmlApplicationEngine>
#include <QtQml/qqmlextensionplugin.h>
#include <cstdio>
#include <cstring>

#include "version.h"

Q_IMPORT_QML_PLUGIN(RoninHubPlugin)

int main(int argc, char *argv[])
{
    for (int i = 1; i < argc; ++i) {
        if (std::strcmp(argv[i], "--version") == 0) {
            std::printf("roninhub %s\n", qPrintable(roninhubVersion()));
            return 0;
        }
    }
    QGuiApplication app(argc, argv);
    app.setApplicationName(QStringLiteral("RoninHub"));
    app.setDesktopFileName(QStringLiteral("org.roninos.Hub"));
    QQmlApplicationEngine engine;
    QObject::connect(&engine, &QQmlApplicationEngine::objectCreationFailed, &app, [] { QCoreApplication::exit(1); }, Qt::QueuedConnection);
    engine.loadFromModule("RoninHub", "Main");
    return app.exec();
}
