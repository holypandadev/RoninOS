#include "defaultloader.h"
#include "timing.h"

#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QProcess>
#include <QStandardPaths>

#include "flatpakadapter.h"
#include "helperclient.h"
#include "localfiles.h"
#include "sources.h"

namespace {
QString env(const char *name, const QString &fallback)
{
    const QString v = qEnvironmentVariable(name);
    return v.isEmpty() ? fallback : v;
}

// The real PC: lspci (pciutils), the SecureBoot EFI variable and the loaded NVIDIA module's version.
// RONINHUB_LSPCI / RONINHUB_SECUREBOOT / RONINHUB_NVIDIA_VERSION name files to read instead, for
// screenshots and tests.
struct LocalMachine : IMachine {
    QString lspci() override
    {
        const QString file = qEnvironmentVariable("RONINHUB_LSPCI");
        if (!file.isEmpty()) {
            QFile f(file);
            return f.open(QIODevice::ReadOnly) ? QString::fromUtf8(f.readAll()) : QString();
        }
        QProcess p;
        p.start(QStringLiteral("lspci"), {QStringLiteral("-nnk")});
        if (!p.waitForFinished(3000)) {
            p.kill();
            p.waitForFinished();
            return {};
        }
        return QString::fromUtf8(p.readAllStandardOutput());
    }
    QByteArray secureBootVariable() override
    {
        QFile f(env("RONINHUB_SECUREBOOT", QStringLiteral("/sys/firmware/efi/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c")));
        return f.open(QIODevice::ReadOnly) ? f.readAll() : QByteArray();
    }
    QString nvidiaVersion() override
    {
        QFile f(env("RONINHUB_NVIDIA_VERSION", QStringLiteral("/sys/module/nvidia/version")));
        return f.open(QIODevice::ReadOnly) ? QString::fromUtf8(f.read(64)).trimmed() : QString();
    }
    bool installedThisBoot(const QString &package) override
    {
        const QFileInfo list(env("RONINHUB_DPKG_INFO", QStringLiteral("/var/lib/dpkg/info")) + QLatin1Char('/') + package + QStringLiteral(".list"));
        QFile stat(env("RONINHUB_PROC_STAT", QStringLiteral("/proc/stat")));
        if (!list.exists() || !stat.open(QIODevice::ReadOnly))
            return false;
        for (const QByteArray &line : stat.readAll().split('\n'))
            if (line.startsWith("btime "))
                return list.lastModified().toSecsSinceEpoch() >= line.mid(6).trimmed().toLongLong();
        return false;
    }
};
} // namespace

IMachine *makeLocalMachine() { return new LocalMachine; }

Hub::Loader defaultLoader(IFlatpak *flatpak)
{
    return [flatpak](Catalog &catalog) {
        const QString cache = QStandardPaths::writableLocation(QStandardPaths::GenericCacheLocation) + QStringLiteral("/roninhub/catalog");
        QDir().mkpath(cache);
        timingMark(QStringLiteral("catalogue: preparing"));
        const CatalogDirs dirs = prepareCatalog(cache, env("RONINHUB_APT_LISTS", QStringLiteral("/var/lib/apt/lists")),
                                                env("RONINHUB_STATE_DIR", QStringLiteral("/var/lib/roninhub")) + QStringLiteral("/icons"),
                                                flatpak->installationPath(), flatpakArch());
        timingMark(QStringLiteral("catalogue: prepared"));
        const bool ok = catalog.load(dirs.flatpak, dirs.roninos, cache + QStringLiteral("/apps.cache"));
        timingMark(catalog.loadedFromCache() ? QStringLiteral("catalogue: loaded from cache") : QStringLiteral("catalogue: parsed"));
        return ok;
    };
}

// After an update at restart: how it went, said once (by the window, or by the background check).
void sayOfflineResult(Hub *hub, bool background)
{
    hub->setOfflineResult(QStringLiteral("/var/lib/roninhub/offline-result"),
                          QStandardPaths::writableLocation(QStandardPaths::GenericStateLocation) + QStringLiteral("/roninhub/offline-seen"),
                          background);
}

Hub *makeHub(QObject *parent)
{
    auto *flatpak = new FlatpakAdapter;
    auto *hub = new Hub(flatpak, new HelperClient, defaultLoader(flatpak), parent);
    hub->setFiles(new LocalFiles);
    hub->setMachine(makeLocalMachine());
    hub->setFirmware(new FwupdFirmware);
    hub->setNotifier(new DesktopNotifier);
    hub->setCommands(new ProcessCommands);
    QFile boot(QStringLiteral("/proc/sys/kernel/random/boot_id"));
    const QString bootId = boot.open(QIODevice::ReadOnly) ? QString::fromLatin1(boot.readAll()).trimmed() : QString();
    hub->setRestartState(QStandardPaths::writableLocation(QStandardPaths::GenericStateLocation) + QStringLiteral("/roninhub/restart"), bootId);
    hub->setDriverFailedFile(QStringLiteral("/var/lib/roninhub/driver-failed"));   // the helper's, for every user
    hub->setStatusFile(QStandardPaths::writableLocation(QStandardPaths::GenericStateLocation) + QStringLiteral("/roninhub/updates.json"));
    hub->setSweepFile(QStandardPaths::writableLocation(QStandardPaths::GenericStateLocation) + QStringLiteral("/roninhub/sweep"));
    return hub;
}
