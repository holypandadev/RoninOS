#include "register.h"

#include <QDir>
#include <QQmlEngine>
#include <QStandardPaths>

#include "applistmodel.h"
#include "commands.h"
#include "desktopsettings.h"
#include "disklist.h"
#include "hub.h"
#include "pcsettings.h"

void registerHub(Hub *hub, DesktopSettings *desktop, PcSettings *pc, DiskList *disks)
{
    qmlRegisterUncreatableType<AppListModel>("RoninHub.Core", 1, 0, "AppListModel", QStringLiteral("Comes from Hub"));
    qmlRegisterSingletonInstance("RoninHub.Core", 1, 0, "Hub", hub);
    if (!disks) {
        auto *commands = new ProcessCommands;
        disks = new DiskList(dynamic_cast<IDiskHelper *>(hub->debs()), commands, readDisks, hub);
        QObject::connect(disks, &QObject::destroyed, [commands] { delete commands; });
    }
    if (!desktop || !pc) {
        auto *commands = new ProcessCommands;
        QObject::connect(hub, &QObject::destroyed, [commands] { delete commands; });
        const QString home = QDir::homePath();
        if (!desktop)
            desktop = new DesktopSettings(commands, qEnvironmentVariable("RONINHUB_LOOKS", QStringLiteral("/usr/share/roninhub/looks")), home, hub);
            desktop->setThemesDir(qEnvironmentVariable("RONINHUB_THEMES", QStringLiteral("/usr/share/roninhub/themes")));
        if (!pc) {
            QStringList dataDirs = QStandardPaths::standardLocations(QStandardPaths::GenericDataLocation);
            for (const QString &flatpak : {QDir::homePath() + QStringLiteral("/.local/share/flatpak/exports/share"),
                                           QStringLiteral("/var/lib/flatpak/exports/share")})
                if (!dataDirs.contains(flatpak))
                    dataDirs << flatpak;
            pc = new PcSettings(commands, home, dataDirs, hub);
            pc->setDebs(hub->debs());
        }
    }
    qmlRegisterSingletonInstance("RoninHub.Core", 1, 0, "DesktopSettings", desktop);
    qmlRegisterSingletonInstance("RoninHub.Core", 1, 0, "PcSettings", pc);
    qmlRegisterSingletonInstance("RoninHub.Core", 1, 0, "Disks", disks);
}
