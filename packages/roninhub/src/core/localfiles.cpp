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
#include "flatpakbackend.h"

namespace {

QString run(const QString &program, const QStringList &args, int *exitCode = nullptr, bool merged = false)
{
    QProcess p;
    if (merged)
        p.setProcessChannelMode(QProcess::MergedChannels);
    QProcessEnvironment env = QProcessEnvironment::systemEnvironment();
    env.insert(QStringLiteral("LC_ALL"), QStringLiteral("C.UTF-8"));  // apt's messages are parsed
    p.setProcessEnvironment(env);
    p.start(program, args);
    if (!p.waitForFinished(120000))
        p.kill();
    if (exitCode)
        *exitCode = p.exitStatus() == QProcess::NormalExit ? p.exitCode() : -1;
    return QString::fromUtf8(p.readAllStandardOutput());
}

QStringList dpkgArchitectures()
{
    QStringList out{run(QStringLiteral("dpkg"), {QStringLiteral("--print-architecture")}).trimmed()};
    out += run(QStringLiteral("dpkg"), {QStringLiteral("--print-foreign-architectures")}).split(QLatin1Char('\n'), Qt::SkipEmptyParts);
    return out;
}

} // namespace

FileInfo inspectDeb(const QString &path)
{
    FileInfo info;
    info.path = path;
    info.kind = FileKind::Deb;
    info.size = QFileInfo(path).size();
    int rc = 0;
    const auto fields = parseControl(run(QStringLiteral("dpkg-deb"), {QStringLiteral("--field"), QFileInfo(path).absoluteFilePath()}, &rc));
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
    const QString contents = run(QStringLiteral("dpkg-deb"), {QStringLiteral("--contents"), QFileInfo(path).absoluteFilePath()}, &contentsRc);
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
            QProcess deb, tar;
            deb.setStandardOutputProcess(&tar);
            deb.start(QStringLiteral("dpkg-deb"), {QStringLiteral("--fsys-tarfile"), QFileInfo(path).absoluteFilePath()});
            tar.start(QStringLiteral("tar"), {QStringLiteral("-xOf"), QStringLiteral("-"), QStringLiteral("--"), p});
            deb.waitForFinished(60000);
            tar.waitForFinished(60000);
            for (const QString &line : QString::fromUtf8(tar.readAllStandardOutput().left(1 << 20)).split(QLatin1Char('\n')))
                if (line.startsWith(QLatin1String("Name=")) && line.size() > 5 && info.name == info.id)
                    info.name = line.mid(5).trimmed();
                else if (line.startsWith(QLatin1String("Icon=")) && iconName.isEmpty())
                    iconName = line.mid(5).trimmed();
            break;
        }
    if (const QString member = debIconMember(paths, iconName, info.id); !member.isEmpty() && sizes.value(member) <= 512 * 1024) {
        QProcess deb, tar;
        deb.setStandardOutputProcess(&tar);
        deb.start(QStringLiteral("dpkg-deb"), {QStringLiteral("--fsys-tarfile"), QFileInfo(path).absoluteFilePath()});
        tar.start(QStringLiteral("tar"), {QStringLiteral("-xOf"), QStringLiteral("-"), QStringLiteral("--"), member});
        deb.waitForFinished(60000);
        tar.waitForFinished(60000);
        if (tar.exitCode() == 0)
            info.iconPath = keepIcon(tar.readAllStandardOutput(), info.id);
    }
    QHash<QString, QByteArray> scripts;
    QTemporaryDir control;
    if (control.isValid()
        && QProcess::execute(QStringLiteral("dpkg-deb"), {QStringLiteral("--control"), QFileInfo(path).absoluteFilePath(), control.path() + QStringLiteral("/c")}) == 0) {
        for (const char *name : {"preinst", "postinst", "config"}) {
            QFile f(control.path() + QStringLiteral("/c/") + QLatin1String(name));
            if (f.open(QIODevice::ReadOnly))
                scripts.insert(QLatin1String(name), f.read(1 << 20));
        }
    }
    info.addsSource = addsAptSource(paths, scripts);
    // What apt would pull in with it; a simulation, run as the user.
    const QString sim = run(QStringLiteral("apt-get"), {QStringLiteral("-s"), QStringLiteral("-q"), QStringLiteral("install"), QStringLiteral("--no-remove"),
                                                        QStringLiteral("--"), QFileInfo(path).absoluteFilePath()},
                            &rc, true);
    if (rc != 0) {
        const QStringList missing = missingFromSimulation(sim);
        if (!missing.isEmpty())
            info.error = QStringLiteral("This app needs software RoninOS doesn't have: %1.").arg(missing.join(QStringLiteral(", ")));
        else if (sim.contains(QLatin1String("remove is disabled")))
            info.error = QStringLiteral("Installing this would remove other software, so RoninHub won't.");
        else
            qWarning("apt simulation: %s", qPrintable(sim.right(2000)));
        return info;
    }
    if (const QString installed = downgradedFrom(sim, info.id); !installed.isEmpty()) {
        info.error = QStringLiteral("A newer version of %1 (%2) is already installed.").arg(info.name.isEmpty() ? info.id : info.name, installed);
        return info;
    }
    info.pullsIn = simulatedInstalls(sim, info.id);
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
