#include "defaultloader.h"

#include <QDir>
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
    return hub;
}
