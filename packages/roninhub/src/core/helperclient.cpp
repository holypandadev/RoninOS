#include "helperclient.h"

#include <QDateTime>
#include <QElapsedTimer>
#include <QFileInfo>
#include <QPointer>
#include <QProcess>
#include <QTimer>

#include <QDBusReply>
#include <QDBusServiceWatcher>
#include <utility>

#include <QDBusConnection>
#include <QDBusConnectionInterface>
#include <QDBusInterface>
#include <QDBusPendingCallWatcher>
#include <QDBusPendingReply>
#include <QDir>
#include <QFile>
#include <QFileInfo>

#include "dpkgstatus.h"
#include "vendorapps.h"

namespace {
const QString service = QStringLiteral("org.roninos.Hub1");
const QString path = QStringLiteral("/org/roninos/Hub1");
const QString iface = QStringLiteral("org.roninos.Hub1");
QString stateDir() { return qEnvironmentVariable("RONINHUB_STATE_DIR", QStringLiteral("/var/lib/roninhub")); }
} // namespace

HelperClient::HelperClient(QObject *parent) : HelperClient(QDBusConnection::systemBus(), parent) {}

HelperClient::HelperClient(const QDBusConnection &bus, QObject *parent) : QObject(parent), m_bus(bus)
{
    registerUpgradeInfo();
    m_bus.connect(service, path, iface, QStringLiteral("Progress"), this, SLOT(onProgress(QString, int, QString)));
    m_bus.connect(service, path, iface, QStringLiteral("Finished"), this, SLOT(onFinished(QString, bool, QString)));
    m_bus.connect(service, path, iface, QStringLiteral("Cancellable"), this, SLOT(onCancellable(QString, bool)));
    // A helper that crashes or restarts mid-job never sends Finished; fail its jobs instead of waiting forever.
    auto *watcher = new QDBusServiceWatcher(service, m_bus, QDBusServiceWatcher::WatchForUnregistration, this);
    connect(watcher, &QDBusServiceWatcher::serviceUnregistered, this, &HelperClient::helperGone);
}

void HelperClient::helperGone()
{
    const auto jobs = std::exchange(m_jobs, {});
    m_early.clear();
    m_earlyCancellable.clear();
    for (Job *j : jobs)
        j->finish(false, QStringLiteral("RoninHub's helper stopped. Try again."));
}

QHash<QString, QString> HelperClient::installed() const
{
    return installedDebs(qEnvironmentVariable("RONINHUB_DPKG_STATUS", QStringLiteral("/var/lib/dpkg/status")));
}

Job *HelperClient::call(const QString &method, const QVariantList &args, IfBusy ifBusy)
{
    auto *job = new Job(this);
    // A call on a bus that isn't there would never end.
    if (!m_bus.isConnected()) {
        job->finish(false, QStringLiteral("RoninHub's helper isn't available. Restart your computer and try again."));
        return job;
    }
    if (ifBusy == IfBusy::Refuse) {
        ask(job, method, args, 0);
        return job;
    }
    // the helper asks for the password before it says that it is busy: look first, or it would be asked for twice
    const qint64 waitUntil = QDateTime::currentMSecsSinceEpoch() + m_longestWait;
    auto *watcher = new QDBusPendingCallWatcher(m_bus.asyncCall(QDBusMessage::createMethodCall(service, path, iface, QStringLiteral("Busy"))), job);
    connect(watcher, &QDBusPendingCallWatcher::finished, job, [=, this](QDBusPendingCallWatcher *w) {
        const QDBusPendingReply<bool> busy = *w;
        w->deleteLater();
        if (!busy.isError() && busy.value())
            waitForTurn(job, method, args, waitUntil, nullptr);
        else
            ask(job, method, args, waitUntil);
    });
    return job;
}

void HelperClient::ask(Job *job, const QString &method, const QVariantList &args, qint64 waitUntil)
{
    QDBusMessage msg = QDBusMessage::createMethodCall(service, path, iface, method);
    msg.setArguments(args);
    // Installing can ask polkit; give the user time.
    auto *watcher = new QDBusPendingCallWatcher(m_bus.asyncCall(msg, 10 * 60 * 1000), this);
    connect(watcher, &QDBusPendingCallWatcher::finished, this, [this, job, method, args, waitUntil](QDBusPendingCallWatcher *w) {
        QDBusPendingReply<QString> reply = *w;
        w->deleteLater();
        if (reply.isError()) {
            const auto e = reply.error();
            const bool ours = e.name().startsWith(QLatin1String("org.roninos.Hub1.Error."));
            if (e.name() == QLatin1String("org.roninos.Hub1.Error.Busy") && QDateTime::currentMSecsSinceEpoch() < waitUntil) {
                waitForTurn(job, method, args, waitUntil, nullptr);
                return;
            }
            job->finish(false, ours ? e.message() : QStringLiteral("RoninHub's helper isn't available. Restart your computer and try again."),
                        ours ? e.name().mid(int(qstrlen("org.roninos.Hub1.Error."))) : QString());
            return;
        }
        if (m_early.contains(reply.value())) {
            const auto r = m_early.take(reply.value());
            job->finish(r.first, r.second);
            return;
        }
        m_jobs.insert(reply.value(), job);
        if (m_earlyCancellable.remove(reply.value()))
            setCancellable(job, reply.value(), true);
    });
}

// One click is enough: the timer's check takes the helper for some seconds, and a click then was turned away
// (seen in the VM, 25 Dec). Asks only whether the helper is free, which needs no password, until it is.
void HelperClient::waitForTurn(Job *job, const QString &method, const QVariantList &args, qint64 waitUntil, std::shared_ptr<bool> stopped)
{
    if (!stopped) {
        stopped = std::make_shared<bool>(false);
        job->reportProgress(0, Job::waitingPhase());
        job->setCancelHandler([job, stopped] {
            *stopped = true;
            job->finish(false);
        }, true);
    }
    QTimer::singleShot(500, job, [=, this] {
        if (*stopped)
            return;
        auto *watcher = new QDBusPendingCallWatcher(m_bus.asyncCall(QDBusMessage::createMethodCall(service, path, iface, QStringLiteral("Busy"))), this);
        connect(watcher, &QDBusPendingCallWatcher::finished, this, [=, this](QDBusPendingCallWatcher *w) {
            const QDBusPendingReply<bool> busy = *w;
            w->deleteLater();
            if (*stopped)
                return;
            if (!busy.isError() && busy.value() && QDateTime::currentMSecsSinceEpoch() < waitUntil) {
                waitForTurn(job, method, args, waitUntil, stopped);
                return;
            }
            job->setCancelHandler({});
            job->reportProgress(0, {});
            ask(job, method, args, waitUntil);
        });
    });
}

Job *HelperClient::install(const QString &package, const QString &) { return call(QStringLiteral("InstallDeb"), {package}, IfBusy::Wait); }
Job *HelperClient::remove(const QString &package, const QString &) { return call(QStringLiteral("RemoveDeb"), {package}, IfBusy::Wait); }
Job *HelperClient::refresh() { return call(QStringLiteral("Refresh"), {}); }

bool HelperClient::systemAvailable() const
{
    return m_bus.isConnected();
}
Job *HelperClient::downloadUpgrades(const QStringList &packages) { return call(QStringLiteral("DownloadUpgrades"), {packages}, IfBusy::Wait); }

QList<UpgradeInfo> HelperClient::planUpgrades(const QStringList &packages, QString *error)
{
    QDBusMessage msg = QDBusMessage::createMethodCall(service, path, iface, QStringLiteral("PlanUpgrades"));
    msg << packages;
    QDBusReply<QList<UpgradeInfo>> reply = m_bus.call(msg, QDBus::Block, 120000);
    if (!reply.isValid()) {
        const bool ours = reply.error().name().startsWith(QLatin1String("org.roninos.Hub1.Error."));
        *error = ours ? reply.error().message() : QStringLiteral("RoninHub's helper isn't available. Restart your computer and try again.");
        return {};
    }
    error->clear();
    return reply.value();
}

QStringList HelperClient::stagedPackages() const
{
    QStringList out;
    QFile f(stateDir() + QStringLiteral("/staged"));
    if (f.open(QIODevice::ReadOnly))
        for (const QString &line : QString::fromUtf8(f.readAll()).split(QLatin1Char('\n'), Qt::SkipEmptyParts))
            out << line.section(QLatin1Char(' '), 0, 0);
    return out;
}

QList<UpgradeInfo> HelperClient::upgrades(QString *error)
{
    // No system bus at all is no RoninOS system (a build or test container): nothing to update
    // there. A helper that is there and fails is a failed check.
    if (!m_bus.isConnected()) {
        error->clear();
        return {};
    }
    QDBusMessage msg = QDBusMessage::createMethodCall(service, path, iface, QStringLiteral("ListUpgrades"));
    QDBusReply<QList<UpgradeInfo>> reply = m_bus.call(msg, QDBus::Block, 120000);
    if (!reply.isValid()) {
        qWarning("ListUpgrades: %s", qPrintable(reply.error().message()));
        *error = reply.error().message();
        return {};
    }
    error->clear();
    return reply.value();
}

bool HelperClient::staged() const
{
    return QFileInfo(stateDir() + QStringLiteral("/staged")).size() > 0;
}

Job *HelperClient::installFile(const QString &path, const QString &) { return call(QStringLiteral("InstallFile"), {path}, IfBusy::Wait); }
Job *HelperClient::installDriver(const QString &flavour) { return call(QStringLiteral("InstallDriver"), {flavour}, IfBusy::Wait); }
bool HelperClient::systemBusy() const
{
    // a helper that isn't running has nothing running: never start it only to ask
    if (!m_bus.isConnected() || !m_bus.interface() || !m_bus.interface()->isServiceRegistered(service))
        return false;
    const QDBusReply<bool> r = m_bus.call(QDBusMessage::createMethodCall(service, path, iface, QStringLiteral("Busy")), QDBus::Block, 3000);
    return r.isValid() && r.value();
}

QString HelperClient::candidate(const QString &package) const
{
    QProcess p;
    // apt translates "Candidate:" (a PC in Spanish lost every driver version, 19 Dec)
    QProcessEnvironment env = QProcessEnvironment::systemEnvironment();
    env.insert(QStringLiteral("LC_ALL"), QStringLiteral("C.UTF-8"));
    env.remove(QStringLiteral("LANGUAGE"));  // gettext reads it before C.UTF-8 (review 20 Dec)
    env.insert(QStringLiteral("TMPDIR"), QStringLiteral("/var/tmp"));  // apt fails with a full /tmp, which is in memory
    p.setProcessEnvironment(env);
    p.start(QStringLiteral("apt-cache"), {QStringLiteral("policy"), QStringLiteral("--"), package});
    if (!p.waitForFinished(5000))
        return {};
    for (const QString &line : QString::fromUtf8(p.readAllStandardOutput()).split(QLatin1Char('\n'))) {
        const QString t = line.trimmed();
        if (t.startsWith(QLatin1String("Candidate:"))) {
            const QString v = t.mid(10).trimmed();
            return v == QLatin1String("(none)") ? QString() : v;
        }
    }
    return {};
}

PackageSize HelperClient::packageSize(const QString &package, const std::atomic<bool> &stop) const
{
    for (const VendorApp &v : vendorApps())
        if (v.package == package)
            return sizeFromMaker(v, stop);
    const auto said = [&stop](const QString &program, const QStringList &args) {
        QProcess p;
        QProcessEnvironment env = QProcessEnvironment::systemEnvironment();
        env.insert(QStringLiteral("TMPDIR"), QStringLiteral("/var/tmp"));
        p.setProcessEnvironment(env);
        p.start(program, args);
        QElapsedTimer since;
        since.start();
        while (!p.waitForFinished(50) && p.state() != QProcess::NotRunning)
            if (stop || since.hasExpired(10000)) {
                p.kill();
                p.waitForFinished();
                return QByteArray();
            }
        return p.error() != QProcess::FailedToStart && p.exitStatus() == QProcess::NormalExit && p.exitCode() == 0 ? p.readAllStandardOutput() : QByteArray();
    };
    // with all it brings, what it recommends too, as the helper installs it
    const QHash<QString, qint64> downloads = downloadsIn(said(QStringLiteral("apt-get"), {QStringLiteral("-qq"), QStringLiteral("--print-uris"),
        QStringLiteral("--install-recommends"), QStringLiteral("install"), QStringLiteral("--"), package}));
    PackageSize out;
    QStringList more;   // the ones only updated take no more disk than they did
    const QHash<QString, QString> have = installed();
    for (auto it = downloads.cbegin(); it != downloads.cend(); ++it) {
        out.download += it.value();
        if (!have.contains(it.key()))
            more << it.key();
    }
    if (!more.isEmpty())
        out.disk = diskIn(said(QStringLiteral("apt-cache"), QStringList{QStringLiteral("show"), QStringLiteral("--no-all-versions"), QStringLiteral("--")} + more));
    return out;
}

Job *HelperClient::setAutologin(bool on) { return call(QStringLiteral("SetAutologin"), {on}); }
Job *HelperClient::restartToUpdate() { return call(QStringLiteral("RestartToUpdate"), {}); }

// Written by the helper: one file per package installed from a downloaded .deb, listing the apt
// source files it added.
QHash<QString, QStringList> HelperClient::installedFromFiles() const { return records(QStringLiteral("/files")); }
QHash<QString, QStringList> HelperClient::addedPrograms() const { return records(QStringLiteral("/added")); }
QSet<QString> HelperClient::installedByArch() const
{
    return ::installedByArch(qEnvironmentVariable("RONINHUB_DPKG_STATUS", QStringLiteral("/var/lib/dpkg/status")));
}
QHash<QString, QStringList> HelperClient::records(const QString &kind) const
{
    QHash<QString, QStringList> out;
    const QDir dir(stateDir() + kind);
    for (const QString &name : dir.entryList(QDir::Files)) {
        QFile f(dir.filePath(name));
        QStringList sources;
        if (f.open(QIODevice::ReadOnly))
            sources = QString::fromUtf8(f.read(1 << 16)).split(QLatin1Char('\n'), Qt::SkipEmptyParts);
        out.insert(name, sources);
    }
    return out;
}

// The system's lists date from their last good refresh: the helper's (anyone's, through RoninHub)
// or apt's own daily one, marked by roninos-desktop when RoninOS's and Debian's sources answered (audit of
// lab/roninhub-audit8: without it, the bar of anyone who isn't an administrator warned after a day).
qint64 HelperClient::listsFetchedAt() const
{
    qint64 at = 0;
    for (const QString &path : {stateDir() + QStringLiteral("/refreshed"),
                                qEnvironmentVariable("RONINHUB_APT_SUCCESS_STAMP", QStringLiteral("/var/lib/apt/periodic/update-success-stamp"))}) {
        const QFileInfo stamp(path);
        if (stamp.exists())
            at = qMax(at, stamp.lastModified().toSecsSinceEpoch());
    }
    return at;
}

QList<SkippedSource> HelperClient::skippedSources() const
{
    QList<SkippedSource> out;
    QFile f(stateDir() + QStringLiteral("/skipped"));
    if (!f.open(QIODevice::ReadOnly))
        return out;
    const QList<AptSource> sources = externalSources();
    for (const QString &line : QString::fromUtf8(f.read(1 << 16)).split(QLatin1Char('\n'), Qt::SkipEmptyParts)) {
        SkippedSource s{line.section(QLatin1Char('\t'), 0, 0), {}, line.section(QLatin1Char('\t'), 1)};
        for (const auto &a : sources)
            if (a.file == s.file)
                s.url = a.url;
        out << s;
    }
    return out;
}

QList<AptSource> HelperClient::externalSources() const
{
    QList<AptSource> out;
    const QDir dir(qEnvironmentVariable("RONINHUB_SOURCES_DIR", QStringLiteral("/etc/apt/sources.list.d")));
    for (const QString &name : dir.entryList({QStringLiteral("*.list"), QStringLiteral("*.sources")}, QDir::Files, QDir::Name)) {
        if (!isExternalSourceFile(name))
            continue;
        QFile f(dir.filePath(name));
        if (!f.open(QIODevice::ReadOnly))
            continue;
        const QList<AptSource> s = parseSourceFile(dir.filePath(name), QString::fromUtf8(f.read(1 << 20)));
        if (!s.isEmpty())
            out << s.first();
    }
    return out;
}

Job *HelperClient::removeSource(const QString &file) { return call(QStringLiteral("RemoveSource"), {file}, IfBusy::Wait); }

Job *HelperClient::mountDisk(const QString &uuid) { return call(QStringLiteral("MountDisk"), {uuid}); }
Job *HelperClient::unmountDisk(const QString &uuid) { return call(QStringLiteral("UnmountDisk"), {uuid}); }
Job *HelperClient::setDiskAtStart(const QString &uuid, bool on) { return call(QStringLiteral("SetDiskAtStart"), {uuid, on}); }
Job *HelperClient::setAppsDisk(const QString &uuid) { return call(QStringLiteral("SetAppsDisk"), {uuid}); }

void HelperClient::onProgress(const QString &job, int percent, const QString &phase)
{
    if (Job *j = m_jobs.value(job))
        j->reportProgress(percent, phase);
}

void HelperClient::onFinished(const QString &job, bool ok, const QString &message)
{
    m_earlyCancellable.remove(job);
    if (Job *j = m_jobs.take(job))
        j->finish(ok, message);
    else
        m_early.insert(job, {ok, message});
}

// The helper says when a job can be cancelled (while it only downloads) and when it no longer can.
void HelperClient::onCancellable(const QString &job, bool can)
{
    if (Job *j = m_jobs.value(job))
        setCancellable(j, job, can);
    else if (can)
        m_earlyCancellable.insert(job);
    else
        m_earlyCancellable.remove(job);
}

void HelperClient::setCancellable(Job *job, const QString &id, bool can)
{
    if (!can) {
        job->setCancelHandler({});
        return;
    }
    job->setCancelHandler([this, id, job = QPointer<Job>(job)] {
        QDBusMessage msg = QDBusMessage::createMethodCall(service, path, iface, QStringLiteral("Cancel"));
        msg << id;
        auto *watcher = new QDBusPendingCallWatcher(m_bus.asyncCall(msg), this);
        connect(watcher, &QDBusPendingCallWatcher::finished, this, [job](QDBusPendingCallWatcher *w) {
            const QDBusPendingReply<bool> reply = *w;
            w->deleteLater();
            if (job && (reply.isError() || !reply.value()))
                job->refuseCancel();
        });
    }, true);
}
