#include "sources.h"

#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QRegularExpression>

namespace {

bool isRoninosRelease(const QString &path)
{
    QFile f(path);
    if (!f.open(QIODevice::ReadOnly | QIODevice::Text))
        return false;
    // Only the header matters; Origin comes before the file lists.
    for (int i = 0; i < 40 && !f.atEnd(); ++i) {
        const QByteArray line = f.readLine().trimmed();
        if (line.startsWith("Origin:"))
            return line.mid(7).trimmed() == "RoninOS";
    }
    return false;
}

} // namespace

QStringList roninosComponentFiles(const QString &aptListsDir)
{
    QDir dir(aptListsDir);
    if (!dir.exists())
        return {};
    QStringList prefixes;
    for (const auto &name : dir.entryList({QStringLiteral("*_InRelease"), QStringLiteral("*_Release")}, QDir::Files)) {
        const QString prefix = name.left(name.lastIndexOf(QLatin1Char('_')) + 1);
        if (isRoninosRelease(dir.filePath(name)) && !prefixes.contains(prefix))
            prefixes << prefix;
    }
    static const QRegularExpression components(QStringLiteral("Components-[a-z0-9_]+\\.(yml|xml)(\\.gz)?$"));
    QStringList out;
    for (const auto &name : dir.entryList(QDir::Files, QDir::Name)) {
        if (!components.match(name).hasMatch())
            continue;
        for (const auto &prefix : prefixes)
            if (name.startsWith(prefix)) {
                out << dir.filePath(name);
                break;
            }
    }
    return out;
}

QMap<QString, QString> flatpakAppstreamDirs(const QString &installationPath, const QString &arch)
{
    QMap<QString, QString> out;
    QDir root(installationPath + QStringLiteral("/appstream"));
    for (const auto &remote : root.entryList(QDir::Dirs | QDir::NoDotAndDotDot)) {
        const QString active = root.filePath(remote + QLatin1Char('/') + arch + QStringLiteral("/active"));
        if (QFileInfo::exists(active + QStringLiteral("/appstream.xml")) || QFileInfo::exists(active + QStringLiteral("/appstream.xml.gz")))
            out.insert(remote, active);
    }
    return out;
}

QString prepareCatalogDir(const QString &dir, const QStringList &files, const QString &iconsOrigin, const QString &iconsDir)
{
    QDir(dir).removeRecursively();
    QDir().mkpath(dir + QStringLiteral("/xml"));
    QDir().mkpath(dir + QStringLiteral("/yaml"));
    int n = 0;
    for (const auto &file : files) {
        const QString name = QFileInfo(file).fileName();
        const bool yaml = name.contains(QLatin1String(".yml"));
        QFile::link(file, QStringLiteral("%1/%2/%3-%4").arg(dir, yaml ? QStringLiteral("yaml") : QStringLiteral("xml")).arg(n++).arg(name));
    }
    if (!iconsOrigin.isEmpty() && !iconsDir.isEmpty() && QFileInfo(iconsDir).isDir()) {
        QDir().mkpath(dir + QStringLiteral("/icons"));
        QFile::link(iconsDir, dir + QStringLiteral("/icons/") + iconsOrigin);
    }
    return dir;
}

CatalogDirs prepareCatalog(const QString &cacheRoot, const QString &aptListsDir, const QString &roninosIconsDir,
                           const QString &flatpakInstallation, const QString &arch)
{
    CatalogDirs out;
    // Remove what earlier runs prepared for remotes that are gone.
    QDir root(cacheRoot);
    for (const auto &old : root.entryList({QStringLiteral("flatpak-*")}, QDir::Dirs))
        QDir(root.filePath(old)).removeRecursively();

    const QStringList roninos = roninosComponentFiles(aptListsDir);
    if (!roninos.isEmpty())
        out.roninos << prepareCatalogDir(cacheRoot + QStringLiteral("/roninos"), roninos, QStringLiteral("roninos"), roninosIconsDir);

    const auto remotes = flatpakAppstreamDirs(flatpakInstallation, arch);
    for (auto it = remotes.cbegin(); it != remotes.cend(); ++it) {
        QString file = it.value() + QStringLiteral("/appstream.xml");
        if (!QFileInfo::exists(file))
            file += QStringLiteral(".gz");
        // Flatpak writes origin="flatpak" into every remote's data; icons follow that origin.
        out.flatpak << prepareCatalogDir(cacheRoot + QStringLiteral("/flatpak-") + it.key(), {file}, QStringLiteral("flatpak"),
                                         it.value() + QStringLiteral("/icons"));
    }
    return out;
}
