#include "defaultloader.h"

#include <QDir>
#include <QFile>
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

// The real PC: lspci (pciutils) and the SecureBoot EFI variable. RONINHUB_LSPCI / RONINHUB_SECUREBOOT
// name files to read instead, for screenshots and tests.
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
};
} // namespace

Hub::Loader defaultLoader(IFlatpak *flatpak)
{
    return [flatpak](Catalog &catalog) {
        const QString cache = QStandardPaths::writableLocation(QStandardPaths::GenericCacheLocation) + QStringLiteral("/roninhub/catalog");
        QDir().mkpath(cache);
        const CatalogDirs dirs = prepareCatalog(cache, env("RONINHUB_APT_LISTS", QStringLiteral("/var/lib/apt/lists")),
                                                env("RONINHUB_STATE_DIR", QStringLiteral("/var/lib/roninhub")) + QStringLiteral("/icons"),
                                                flatpak->installationPath(), flatpakArch());
        return catalog.load(dirs.flatpak, dirs.roninos);
    };
}

Hub *makeHub(QObject *parent)
{
    auto *flatpak = new FlatpakAdapter;
    auto *hub = new Hub(flatpak, new HelperClient, defaultLoader(flatpak), parent);
    hub->setFiles(new LocalFiles);
    hub->setMachine(new LocalMachine);
    return hub;
}
