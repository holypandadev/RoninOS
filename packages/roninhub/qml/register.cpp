#include "register.h"

#include <QDir>
#include <QQmlEngine>
#include <QStandardPaths>
#include <memory>

#include "applistmodel.h"
#include "commands.h"
#include "defaultloader.h"
#include "desktopsettings.h"
#include "disklist.h"
#include "extras.h"
#include "hub.h"
#include "pcsettings.h"
#include "systeminfo.h"

void registerHub(Hub *hub, DesktopSettings *desktop, PcSettings *pc, DiskList *disks, SystemInfo *system, Extras *extras)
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
    if (!extras) {
        auto *commands = new ProcessCommands;
        extras = new Extras(commands, desktop, QDir::homePath(), QStandardPaths::writableLocation(QStandardPaths::GenericCacheLocation) + QStringLiteral("/roninhub/extras"),
                            registryFetch(hub), hub);
        extras->setPackages({[hub] { return hub->installedPackages(); },
                             [hub](const QStringList &packages, std::function<void(bool)> done) { hub->installPrograms(packages, std::move(done)); },
                             [hub] { return hub->removablePrograms(); },
                             [hub](const QStringList &packages, std::function<void(const QStringList &)> done) { hub->removePrograms(packages, std::move(done)); },
                             [hub] { return hub->lastWasCancelled(); }});
        QObject::connect(hub, &Hub::installedChanged, extras, &Extras::look);
        QObject::connect(extras, &QObject::destroyed, [commands] { delete commands; });
    }
    qmlRegisterSingletonInstance("RoninHub.Core", 1, 0, "Extras", extras);
    qmlRegisterSingletonInstance("RoninHub.Core", 1, 0, "Disks", disks);
    if (!system) {
        // shared: a reading still on its way when RoninHub closes keeps what it reads from
        const std::shared_ptr<IMachine> machine(makeLocalMachine());
        system = new SystemInfo([machine] { return readSystem(machine.get()); }, hub);
    }
    qmlRegisterSingletonInstance("RoninHub.Core", 1, 0, "SystemInfo", system);
}
