#include "appsdisks.h"

#include <QDir>
#include <QDirIterator>
#include <QFile>
#include <QFileInfo>
#include <QHash>
#include <QMutex>

#include "disks.h"

const QString kAppsFolder = QStringLiteral("/RoninOS-apps/flatpak");

QString AppsDisk::mountPoint() const { return path.endsWith(kAppsFolder) ? path.chopped(kAppsFolder.size()) : QString(); }
bool AppsDisk::ready() const { return isMountPoint(mountPoint()); }

QString installationsDir() { return qEnvironmentVariable("RONINHUB_INSTALLATIONS_D", QStringLiteral("/etc/flatpak/installations.d")); }
QString appsDiskId(const QString &uuid) { return QStringLiteral("roninhub-") + uuid; }
QString appsDiskFile(const QString &uuid) { return installationsDir() + QLatin1Char('/') + appsDiskId(uuid) + QStringLiteral(".conf"); }

QString appsDiskConf(const AppsDisk &disk)
{
    return QStringLiteral("# Made by RoninHub: apps on the disk %1.\n[Installation \"%2\"]\nPath=%3\nDisplayName=%1\nStorageType=harddisk\n")
        .arg(disk.name.simplified(), disk.id, disk.path);
}

QList<AppsDisk> appsDisks()
{
    QList<AppsDisk> out;
    const QDir dir(installationsDir());
    for (const QString &file : dir.entryList({QStringLiteral("roninhub-*.conf")}, QDir::Files, QDir::Name)) {
        QFile f(dir.filePath(file));
        if (!f.open(QIODevice::ReadOnly))
            continue;
        AppsDisk d;
        d.id = file.chopped(5);
        d.uuid = d.id.mid(9);
        for (const QString &line : QString::fromUtf8(f.read(1 << 16)).split(QLatin1Char('\n'))) {
            if (line.startsWith(QLatin1String("Path=")))
                d.path = line.mid(5);
            else if (line.startsWith(QLatin1String("DisplayName=")))
                d.name = line.mid(12);
        }
        if (!d.mountPoint().isEmpty())
            out << d;
    }
    return out;
}

QString appsDiskChoiceFile()
{
    return qEnvironmentVariable("RONINHUB_STATE_DIR", QStringLiteral("/var/lib/roninhub")) + QStringLiteral("/apps-disk");
}

QString chosenAppsDisk()
{
    QFile f(appsDiskChoiceFile());
    return f.open(QIODevice::ReadOnly) ? QString::fromUtf8(f.read(256)).trimmed() : QString();
}

QStringList appsIn(const QString &installationPath)
{
    QStringList out;
    const QDir apps(installationPath + QStringLiteral("/app"));
    for (const QString &id : apps.entryList(QDir::Dirs | QDir::NoDotAndDotDot, QDir::Name))
        if (QFile::exists(apps.filePath(id) + QStringLiteral("/current")))
            out << id;
    return out;
}

void shareDiskLaunchers(const QString &dataHome)
{
    // whether each disk was there the last time: the app menu hears of a link made again, not of a
    // disk that came or went under it
    static QMutex mutex;
    static QHash<QString, bool> last;
    const QMutexLocker lock(&mutex);
    for (const AppsDisk &disk : appsDisks()) {
        const QString exports = disk.path + QStringLiteral("/exports/share");
        const bool ready = disk.ready();
        const bool changed = last.contains(disk.uuid) && last.value(disk.uuid) != ready;
        last.insert(disk.uuid, ready);
        for (const char *sub : {"/applications", "/icons", "/dbus-1/services"}) {
            const QString mine = dataHome + QLatin1String(sub), theirs = exports + QLatin1String(sub);
            for (QDirIterator it(mine, QDir::Files | QDir::System | QDir::Hidden, QDirIterator::Subdirectories); it.hasNext();) {
                const QFileInfo link(it.next());
                const QString target = link.isSymLink() ? link.symLinkTarget() : QString();
                if (!target.startsWith(exports + QLatin1Char('/')))
                    continue;
                const bool gone = ready && !QFileInfo::exists(target);
                if (!gone && !changed)
                    continue;
                QFile::remove(link.filePath());
                if (!gone)
                    QFile::link(target, link.filePath());
            }
            if (!ready)
                continue;
            for (QDirIterator it(theirs, QDir::Files | QDir::System, QDirIterator::Subdirectories); it.hasNext();) {
                const QString file = it.next();
                const QString name = QFileInfo(file).fileName();
                if (name == QLatin1String("mimeinfo.cache") || name == QLatin1String("index.theme") || name == QLatin1String("icon-theme.cache"))
                    continue;
                const QString link = mine + file.mid(theirs.size());
                const QFileInfo there(link);
                if (there.exists() || there.isSymLink())
                    continue;
                QDir().mkpath(there.path());
                QFile::link(file, link);
            }
        }
    }
}
