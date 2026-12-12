#include <QCoreApplication>
#include <QDBusConnection>
#include <QDBusError>
#include <cstdio>

#include "service.h"

int main(int argc, char *argv[])
{
    QCoreApplication app(argc, argv);
    auto bus = QDBusConnection::systemBus();
    if (!bus.isConnected()) {
        std::fprintf(stderr, "roninhub-helper: no system bus\n");
        return 1;
    }
    HubService service;
    service.startRepair();
    if (!bus.registerObject(QStringLiteral("/org/roninos/Hub1"), &service,
                            QDBusConnection::ExportAllSlots | QDBusConnection::ExportAllSignals)) {
        std::fprintf(stderr, "roninhub-helper: cannot export the object\n");
        return 1;
    }
    if (!bus.registerService(QStringLiteral("org.roninos.Hub1"))) {
        std::fprintf(stderr, "roninhub-helper: %s\n", qPrintable(bus.lastError().message()));
        return 1;
    }
    return app.exec();
}
