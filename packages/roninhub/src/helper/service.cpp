#include "service.h"

#include <QCoreApplication>
#include <QDBusConnection>
#include <QDBusConnectionInterface>
#include <QDBusMessage>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QProcess>
#include <QRegularExpression>

#include <polkitqt1-authority.h>
#include <polkitqt1-subject.h>

#include "dpkgstatus.h"
#include "sources.h"

namespace {

const QString errorPrefix = QStringLiteral("org.roninos.Hub1.Error.");

QString stateDir() { return qEnvironmentVariable("RONINHUB_STATE_DIR", QStringLiteral("/var/lib/roninhub")); }
QString listsDir() { return qEnvironmentVariable("RONINHUB_APT_LISTS", QStringLiteral("/var/lib/apt/lists")); }
QString statusFile() { return qEnvironmentVariable("RONINHUB_DPKG_STATUS", QStringLiteral("/var/lib/dpkg/status")); }

// The RoninOS icons tarball apt downloaded, unpacked where the app's catalogue looks for icons.
void unpackIcons()
{
    QDir lists(listsDir());
    const QStringList catalogues = roninosComponentFiles(listsDir());
    if (catalogues.isEmpty())
        return;
    const QString prefix = QFileInfo(catalogues.first()).fileName().section(QLatin1Char('_'), 0, -2) + QLatin1Char('_');
    const QStringList tars = lists.entryList({prefix + QStringLiteral("icons-64x64.tar*")}, QDir::Files);
    if (tars.isEmpty())
        return;
    const QString target = stateDir() + QStringLiteral("/icons/64x64");
    const QString fresh = target + QStringLiteral(".new");
    QDir(fresh).removeRecursively();
    QDir().mkpath(fresh);
    if (QProcess::execute(QStringLiteral("/usr/bin/tar"), {QStringLiteral("-xf"), lists.filePath(tars.first()), QStringLiteral("-C"), fresh,
                                                           QStringLiteral("--no-same-owner"), QStringLiteral("--no-same-permissions")}) != 0) {
        QDir(fresh).removeRecursively();
        return;
    }
    QDir(target).removeRecursively();
    QDir().rename(fresh, target);
}

} // namespace

HubService::HubService(QObject *parent) : QObject(parent)
{
    registerUpgradeInfo();
    // Started on demand by D-Bus; gone again a minute after the last job.
    m_idle.setSingleShot(true);
    m_idle.setInterval(60000);
    connect(&m_idle, &QTimer::timeout, this, [this] {
        if (!m_apt.isRunning())
            QCoreApplication::quit();
    });
    m_idle.start();
    connect(&m_apt, &AptRunner::progress, this, [this](int percent, const QString &phase) {
        if (!m_current.isEmpty())
            emit Progress(m_current, percent, phase);
    });
}

void HubService::touch() { m_idle.start(); }

bool HubService::reject(const QString &error, const QString &message)
{
    sendErrorReply(errorPrefix + error, message);
    return false;
}

bool HubService::authorized(const QString &action)
{
    const QString sender = message().service();
    const auto uid = connection().interface()->serviceUid(sender);
    if (uid.isValid() && uid.value() == 0)
        return true;
    const auto result = PolkitQt1::Authority::instance()->checkAuthorizationSync(
        action, PolkitQt1::SystemBusNameSubject(sender), PolkitQt1::Authority::AllowUserInteraction);
    if (result == PolkitQt1::Authority::Yes)
        return true;
    return reject(QStringLiteral("NotAllowed"), QStringLiteral("You are not allowed to do this."));
}

void HubService::loadCatalog()
{
    const CatalogDirs dirs = prepareCatalog(qEnvironmentVariable("RONINHUB_CATALOG_CACHE", QStringLiteral("/var/cache/roninhub/catalog")),
                                            listsDir(), stateDir() + QStringLiteral("/icons"), QStringLiteral("/nonexistent"), QString());
    if (!m_catalog.load({}, dirs.roninos))
        qWarning("catalogue: %s", qPrintable(m_catalog.error()));
}

QString HubService::appName(const QString &package) const
{
    for (const auto &a : m_catalog.apps())
        if (auto *d = a.package(AppPackage::Deb); d && d->ref == package)
            return a.name;
    return package;
}

QString HubService::startJob(const QStringList &args, AptMode mode, const QString &failure, std::function<void()> after)
{
    const QString id = jobId(helperInstance(), m_next++);
    m_jobs.insert(id, HelperJob{});
    m_current = id;
    m_idle.stop();
    disconnect(&m_apt, &AptRunner::finished, this, nullptr);
    connect(&m_apt, &AptRunner::finished, this, [this, id, failure, after](bool ok, const QString &output) {
        if (!ok)
            qWarning("apt failed:\n%s", qPrintable(output.right(2000)));
        if (ok && after)
            after();
        HelperJob &j = m_jobs[id];
        j.finished = true;
        j.ok = ok;
        j.message = ok ? QString() : failure;
        m_current.clear();
        emit Finished(id, ok, j.message);
        touch();
    });
    m_apt.start(args, mode);
    return id;
}

QString HubService::InstallDeb(const QString &name)
{
    touch();
    if (!validPackageName(name))
        return reject(QStringLiteral("InvalidName"), QStringLiteral("%1 is not a valid package name.").arg(name)), QString();
    loadCatalog();
    if (!m_catalog.debAppPackages().contains(name))
        return reject(QStringLiteral("NotAnApp"), QStringLiteral("%1 isn't a RoninOS app.").arg(name)), QString();
    if (!authorized(QStringLiteral("org.roninos.hub.install")))
        return {};
    if (m_apt.isRunning())
        return reject(QStringLiteral("Busy"), QStringLiteral("RoninHub is busy with another task.")), QString();
    return startJob(aptInstallArgs(name), AptMode::Install,
                    QStringLiteral("Couldn't install %1. Check your internet connection and try again.").arg(appName(name)));
}

QString HubService::RemoveDeb(const QString &name)
{
    touch();
    if (!validPackageName(name))
        return reject(QStringLiteral("InvalidName"), QStringLiteral("%1 is not a valid package name.").arg(name)), QString();
    loadCatalog();
    if (!m_catalog.debAppPackages().contains(name))
        return reject(QStringLiteral("NotAnApp"), QStringLiteral("%1 isn't a RoninOS app.").arg(name)), QString();
    if (!authorized(QStringLiteral("org.roninos.hub.remove")))
        return {};
    if (m_apt.isRunning())
        return reject(QStringLiteral("Busy"), QStringLiteral("RoninHub is busy with another task.")), QString();
    const RemovalVerdict verdict = checkRemoval(AptRunner::simulate({QStringLiteral("remove"), QStringLiteral("--"), name}),
                                                protectedPackages(), importantInstalledPackages(statusFile()));
    if (!verdict.allowed)
        return reject(QStringLiteral("WouldRemoveSystem"), verdict.message), QString();
    return startJob({QStringLiteral("-y"), QStringLiteral("remove"), QStringLiteral("--"), name}, AptMode::Remove,
                    QStringLiteral("Couldn't remove %1. Try again later.").arg(appName(name)));
}

QString HubService::Refresh()
{
    touch();
    if (!authorized(QStringLiteral("org.roninos.hub.refresh")))
        return {};
    if (m_apt.isRunning())
        return reject(QStringLiteral("Busy"), QStringLiteral("RoninHub is busy with another task.")), QString();
    return startJob({QStringLiteral("update")}, AptMode::DownloadOnly,
                    QStringLiteral("Couldn't check for updates. Check your internet connection."), [] { unpackIcons(); });
}

QList<UpgradeInfo> HubService::ListUpgrades()
{
    touch();
    // Anyone may ask; answer from cache until apt's lists or dpkg's status change.
    const QString stamp = upgradesStamp(listsDir(), statusFile());
    if (stamp == m_upgradesStamp)
        return m_upgrades;
    QList<UpgradeInfo> out;
    // "Inst name [old] (new suite [arch])"
    static const QRegularExpression inst(QStringLiteral("^Inst (\\S+) \\[([^\\]]+)\\] \\((\\S+)"));
    const QString sim = AptRunner::simulate({QStringLiteral("full-upgrade")});
    for (const auto &line : sim.split(QLatin1Char('\n'))) {
        const auto m = inst.match(line);
        if (m.hasMatch())
            out << UpgradeInfo{m.captured(1), m.captured(2), m.captured(3), 0};
    }
    // Download sizes: "'url' name_version_arch.deb size hash"
    QProcess p;
    p.start(qEnvironmentVariable("RONINHUB_APT_GET", QStringLiteral("/usr/bin/apt-get")),
            {QStringLiteral("-qq"), QStringLiteral("--print-uris"), QStringLiteral("full-upgrade")});
    p.waitForFinished(120000);
    for (const auto &line : QString::fromUtf8(p.readAllStandardOutput()).split(QLatin1Char('\n'))) {
        const QStringList f = line.split(QLatin1Char(' '), Qt::SkipEmptyParts);
        if (f.size() < 3)
            continue;
        const QString pkg = f.at(1).section(QLatin1Char('_'), 0, 0);
        for (auto &u : out)
            if (u.name == pkg)
                u.size = f.at(2).toLongLong();
    }
    m_upgradesStamp = stamp;
    m_upgrades = out;
    return out;
}

QString HubService::DownloadUpgrades()
{
    touch();
    if (!authorized(QStringLiteral("org.roninos.hub.update")))
        return {};
    if (m_apt.isRunning())
        return reject(QStringLiteral("Busy"), QStringLiteral("RoninHub is busy with another task.")), QString();
    const QList<UpgradeInfo> batch = ListUpgrades();
    return startJob({QStringLiteral("-y"), QStringLiteral("-d"), QStringLiteral("full-upgrade")}, AptMode::DownloadOnly,
                    QStringLiteral("Couldn't download the RoninOS update. Check your internet connection."), [batch] {
        // What milestone 2 installs at the next restart.
        QDir().mkpath(stateDir());
        QFile f(stateDir() + QStringLiteral("/staged"));
        if (f.open(QIODevice::WriteOnly | QIODevice::Truncate))
            for (const auto &u : batch)
                f.write((u.name + QLatin1Char(' ') + u.to + QLatin1Char('\n')).toUtf8());
    });
}

bool HubService::JobStatus(const QString &job, bool &ok, QString &message)
{
    touch();
    const auto it = m_jobs.constFind(job);
    if (it == m_jobs.constEnd()) {
        ok = false;
        message = QStringLiteral("No such job.");
        return true;
    }
    ok = it->ok;
    message = it->message;
    return it->finished;
}
