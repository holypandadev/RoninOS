#include "localfiles.h"

#include <limits>
#include <QStandardPaths>

#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QHash>
#include <QProcess>
#include <QTemporaryDir>
#include <QThread>

#include "appimages.h"
#include "dpkgstatus.h"
#include "flatpakbackend.h"
#include "boundedrun.h"

namespace {

// What inspecting a downloaded .deb may read: every program it runs has a time limit and a cap on
// its output, and one that passes either counts as failed.
constexpr qint64 kFieldsCap = 1 << 20;         // dpkg-deb --field
constexpr qint64 kListingCap = qint64(64) << 20;  // dpkg-deb --contents: the paths of every file
constexpr qint64 kScriptCap = 1 << 20;         // each install script; past it, only its start is read
constexpr qint64 kSimulationCap = 16 << 20;    // apt-get -s

QString run(const QString &program, const QStringList &args, int timeoutMs, qint64 cap, int *exitCode = nullptr, bool merged = false)
{
    return QString::fromUtf8(boundedRun(program, args, timeoutMs, cap, exitCode, merged));
}

QStringList dpkgArchitectures()
{
    QStringList out{run(QStringLiteral("dpkg"), {QStringLiteral("--print-architecture")}, 10000, 4096).trimmed()};
    out += run(QStringLiteral("dpkg"), {QStringLiteral("--print-foreign-architectures")}, 10000, 4096).split(QLatin1Char('\n'), Qt::SkipEmptyParts);
    return out;
}

} // namespace

FileInfo inspectDeb(const QString &path, int timeoutMs)
{
    FileInfo info;
    info.path = path;
    info.kind = FileKind::Deb;
    info.size = QFileInfo(path).size();
    int rc = 0;
    const QString deb = QFileInfo(path).absoluteFilePath();
    const auto fields = parseControl(run(QStringLiteral("dpkg-deb"), {QStringLiteral("--field"), deb}, timeoutMs, kFieldsCap, &rc));
    info.id = fields.value(QStringLiteral("Package"));
    if (rc != 0 || info.id.isEmpty()) {
        info.error = QStringLiteral("This file isn't a valid package.");
        return info;
    }
    info.name = info.id;
    info.version = fields.value(QStringLiteral("Version"));
    info.summary = fields.value(QStringLiteral("Description")).section(QLatin1Char('\n'), 0, 0);
    info.publisher = fields.value(QStringLiteral("Maintainer")).section(QLatin1Char('<'), 0, 0).trimmed();
    const QString arch = fields.value(QStringLiteral("Architecture"));
    if (arch != QLatin1String("all") && !dpkgArchitectures().contains(arch)) {
        info.error = QStringLiteral("This package is for another kind of computer (%1).").arg(arch);
        return info;
    }
    // Its files and its install scripts: a new apt source shows up in either.
    QStringList paths;
    QHash<QString, qint64> sizes;   // each file's size: an oversized launcher or icon is never read
    int contentsRc = 0;
    const QString contents = run(QStringLiteral("dpkg-deb"), {QStringLiteral("--contents"), deb}, timeoutMs, kListingCap, &contentsRc);
    if (contentsRc != 0) {  // a download cut short: its header still reads, its files don't
        info.error = QStringLiteral("This file is damaged or incomplete. Download it again.");
        return info;
    }
    for (const QString &line : contents.split(QLatin1Char('\n'))) {
        QString p = line.section(QLatin1Char(' '), 5, -1, QString::SectionSkipEmpty);
        if (p.contains(QLatin1String(" -> ")))
            p = p.section(QStringLiteral(" -> "), 0, 0);
        if (!p.isEmpty()) {
            paths << p;
            // a name the archive holds twice is never read: tar would write out every copy, the
            // size checked being only one of them
            sizes.insert(p, sizes.contains(p) ? std::numeric_limits<qint64>::max()
                                              : line.section(QLatin1Char(' '), 2, 2, QString::SectionSkipEmpty).toLongLong());
        }
    }
    // the name and icon on its launcher, when it has one ("Steam" rather than "steam-launcher")
    QString iconName;
    for (const QString &p : paths)
        if (p.startsWith(QLatin1String("./usr/share/applications/")) && p.endsWith(QLatin1String(".desktop")) && sizes.value(p) <= (1 << 20)) {
            const QByteArray launcher = boundedPipe(QStringLiteral("dpkg-deb"), {QStringLiteral("--fsys-tarfile"), deb}, QStringLiteral("tar"),
                                                    {QStringLiteral("-xOf"), QStringLiteral("-"), QStringLiteral("--"), p}, timeoutMs, 1 << 20);
            for (const QString &line : QString::fromUtf8(launcher).split(QLatin1Char('\n')))
                if (line.startsWith(QLatin1String("Name=")) && line.size() > 5 && info.name == info.id)
                    info.name = line.mid(5).trimmed();
                else if (line.startsWith(QLatin1String("Icon=")) && iconName.isEmpty())
                    iconName = line.mid(5).trimmed();
            break;
        }
    if (const QString member = debIconMember(paths, iconName, info.id); !member.isEmpty() && sizes.value(member) <= 512 * 1024) {
        int iconRc = -1;
        const QByteArray icon = boundedPipe(QStringLiteral("dpkg-deb"), {QStringLiteral("--fsys-tarfile"), deb}, QStringLiteral("tar"),
                                            {QStringLiteral("-xOf"), QStringLiteral("-"), QStringLiteral("--"), member}, timeoutMs, 512 * 1024, &iconRc);
        if (iconRc == 0)
            info.iconPath = keepIcon(icon, info.id);
    }
    // each script read on its own, never the whole control part unpacked to disk
    QHash<QString, QByteArray> scripts;
    for (const char *name : {"preinst", "postinst", "config"}) {
        const QByteArray script = boundedRun(QStringLiteral("dpkg-deb"), {QStringLiteral("--info"), deb, QLatin1String(name)}, timeoutMs, kScriptCap);
        if (!script.isEmpty())
            scripts.insert(QLatin1String(name), script);
    }
    info.addsSource = addsAptSource(paths, scripts);
    // What apt would pull in with it; a simulation, run as the user. First the app alone: what it only
    // recommends never decides whether it can be installed.
    const QString sim = run(QStringLiteral("apt-get"), {QStringLiteral("-s"), QStringLiteral("-q"), QStringLiteral("install"), QStringLiteral("--no-install-recommends"),
                                                        QStringLiteral("--"), deb},
                            timeoutMs, kSimulationCap, &rc, true);
    QStringList lost;
    if (rc == 0)
        info.replaces = simulatedRemovals(sim);
    if (!info.replaces.isEmpty()) {
        // it removes something: fine when it takes its place (the helper checks the same again)
        const QString status = qEnvironmentVariable("RONINHUB_DPKG_STATUS", QStringLiteral("/var/lib/dpkg/status"));
        lost = lostWith(info.replaces, fields, protectedPackageList() + preinstalledPackageList() + importantInstalledPackages(status) + roninosPackages(status));
        if (!lost.isEmpty())
            rc = -1;
    }
    if (rc != 0) {
        const QStringList missing = missingFromSimulation(sim);
        if (!missing.isEmpty())
            info.error = QStringLiteral("This app needs software RoninOS doesn't have: %1.").arg(missing.join(QStringLiteral(", ")));
        else if (!lost.isEmpty())
            info.error = QStringLiteral("Installing this would remove %1, so RoninHub won't.").arg(nameList(lost));
        else
            qWarning("apt simulation: %s", qPrintable(sim.right(2000)));
        return info;
    }
    if (const QString installed = downgradedFrom(sim, info.id); !installed.isEmpty()) {
        info.error = QStringLiteral("A newer version of %1 (%2) is already installed.").arg(info.name.isEmpty() ? info.id : info.name, installed);
        return info;
    }
    // The helper takes what its maker recommends too, unless that would take something else away.
    const QString full = run(QStringLiteral("apt-get"), {QStringLiteral("-s"), QStringLiteral("-q"), QStringLiteral("install"), QStringLiteral("--install-recommends"),
                                                         QStringLiteral("--"), deb}, timeoutMs, kSimulationCap, &rc, true);
    info.pullsIn = simulatedInstalls(rc == 0 && simulatedRemovals(full) == info.replaces ? full : sim, info.id);
    return info;
}

LocalFiles::LocalFiles() : m_flatpak(new FlatpakBackend) {}
LocalFiles::~LocalFiles() { delete m_flatpak; }

FileInfo LocalFiles::inspect(const QString &path)
{
    FileInfo info;
    info.path = path;
    const QFileInfo fi(path);
    if (!fi.isFile()) {
        info.error = QStringLiteral("RoninHub can't find this file.");
        return info;
    }
    switch (detectKind(path)) {
    case FileKind::Deb:
        return inspectDeb(path);
    case FileKind::FlatpakBundle:
        return inspectFlatpakBundle(path, m_flatpak->remoteUrls());
    case FileKind::FlatpakRef:
        return inspectFlatpakRef(path, m_flatpak->remoteUrls());
    case FileKind::AppImage:
        return AppImages::inspect(path);
    case FileKind::OldAppImage:
        info.kind = FileKind::OldAppImage;
        info.error = QStringLiteral("This is an older kind of AppImage that RoninHub can't add.");
        return info;
    case FileKind::Unknown:
        break;
    }
    info.size = fi.size();
    if (path.endsWith(QLatin1String(".deb"), Qt::CaseInsensitive))
        info.error = QStringLiteral("This file isn't a valid package.");
    else if (path.endsWith(QLatin1String(".appimage"), Qt::CaseInsensitive))
        info.error = QStringLiteral("This AppImage is damaged or isn't an AppImage.");
    else
        info.error = QStringLiteral("RoninHub can't install this kind of file.");
    return info;
}

QList<InstalledAppImage> LocalFiles::appImages() const { return AppImages::list(); }

Job *LocalFiles::addAppImage(const QString &path)
{
    auto *job = new Job;
    QThread *thread = QThread::create([job, path] {
        job->reportProgress(0, QStringLiteral("Adding"));
        QString error;
        const bool ok = !AppImages::add(path, &error).isEmpty();
        job->finish(ok, error);
    });
    QObject::connect(thread, &QThread::finished, thread, &QObject::deleteLater);
    thread->start();
    return job;
}

// Called from a thread-pool thread. QNetworkAccessManager hangs when it is used again on a
// reused pool thread, so the network work gets a thread of its own each time.
QStringList LocalFiles::appImageUpdates()
{
    QStringList out;
    AppImages::cancelChecks(false);
    QThread *thread = QThread::create([&out] {
        for (const auto &a : AppImages::list()) {
            QString why;
            if (!a.updatable || AppImages::checksCancelled())
                continue;
            if (AppImages::hasUpdate(a, &why))
                out << a.id;
            else if (!why.isEmpty())
                qWarning("appimage %s: couldn't check for updates: %s", qPrintable(a.id), qPrintable(why));
        }
    });
    thread->start();
    thread->wait();
    delete thread;
    return out;
}

void LocalFiles::cancelChecks() { AppImages::cancelChecks(true); }

Job *LocalFiles::updateAppImage(const QString &id)
{
    auto *job = new Job;
    QThread *thread = QThread::create([job, id] {
        job->reportProgress(0, QStringLiteral("Downloading"));
        QString error;
        const bool ok = AppImages::update(id, &error, [job](int percent) { job->reportProgress(percent, QStringLiteral("Downloading")); });
        job->finish(ok, error);
    });
    QObject::connect(thread, &QThread::finished, thread, &QObject::deleteLater);
    thread->start();
    return job;
}

Job *LocalFiles::removeAppImage(const QString &id)
{
    auto *job = new Job;
    QString error;
    const bool ok = AppImages::remove(id, &error);
    job->finish(ok, error);
    return job;
}
