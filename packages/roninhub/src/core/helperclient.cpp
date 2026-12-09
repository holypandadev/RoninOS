#include "helperclient.h"

#include <QDBusReply>
#include <QDBusServiceWatcher>
#include <utility>

#include <QDBusConnection>
#include <QDBusInterface>
#include <QDBusPendingCallWatcher>
#include <QDBusPendingReply>
#include <QFileInfo>

#include "dpkgstatus.h"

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
    // A helper that crashes or restarts mid-job never sends Finished; fail its jobs instead of waiting forever.
    auto *watcher = new QDBusServiceWatcher(service, m_bus, QDBusServiceWatcher::WatchForUnregistration, this);
    connect(watcher, &QDBusServiceWatcher::serviceUnregistered, this, &HelperClient::helperGone);
}

void HelperClient::helperGone()
{
    const auto jobs = std::exchange(m_jobs, {});
    m_early.clear();
    for (Job *j : jobs)
        j->finish(false, QStringLiteral("RoninHub's helper stopped. Try again."));
}

QHash<QString, QString> HelperClient::installed() const
{
    return installedDebs(qEnvironmentVariable("RONINHUB_DPKG_STATUS", QStringLiteral("/var/lib/dpkg/status")));
}

Job *HelperClient::call(const QString &method, const QVariantList &args)
{
    auto *job = new Job(this);
    QDBusMessage msg = QDBusMessage::createMethodCall(service, path, iface, method);
    msg.setArguments(args);
    // Installing can ask polkit; give the user time.
    auto *watcher = new QDBusPendingCallWatcher(m_bus.asyncCall(msg, 10 * 60 * 1000), this);
    connect(watcher, &QDBusPendingCallWatcher::finished, this, [this, job](QDBusPendingCallWatcher *w) {
        QDBusPendingReply<QString> reply = *w;
        w->deleteLater();
        if (reply.isError()) {
            const auto e = reply.error();
            const bool ours = e.name().startsWith(QLatin1String("org.roninos.Hub1.Error."));
            job->finish(false, ours ? e.message() : QStringLiteral("RoninHub's helper isn't available. Restart your computer and try again."));
            return;
        }
        if (m_early.contains(reply.value())) {
            const auto r = m_early.take(reply.value());
            job->finish(r.first, r.second);
            return;
        }
        m_jobs.insert(reply.value(), job);
    });
    return job;
}

Job *HelperClient::install(const QString &package, const QString &) { return call(QStringLiteral("InstallDeb"), {package}); }
Job *HelperClient::remove(const QString &package, const QString &) { return call(QStringLiteral("RemoveDeb"), {package}); }
Job *HelperClient::refresh() { return call(QStringLiteral("Refresh"), {}); }
Job *HelperClient::downloadUpgrades() { return call(QStringLiteral("DownloadUpgrades"), {}); }

QList<UpgradeInfo> HelperClient::upgrades()
{
    QDBusMessage msg = QDBusMessage::createMethodCall(service, path, iface, QStringLiteral("ListUpgrades"));
    QDBusReply<QList<UpgradeInfo>> reply = m_bus.call(msg, QDBus::Block, 120000);
    return reply.isValid() ? reply.value() : QList<UpgradeInfo>{};
}

bool HelperClient::staged() const
{
    return QFileInfo(stateDir() + QStringLiteral("/staged")).size() > 0;
}

void HelperClient::onProgress(const QString &job, int percent, const QString &phase)
{
    if (Job *j = m_jobs.value(job))
        j->reportProgress(percent, phase);
}

void HelperClient::onFinished(const QString &job, bool ok, const QString &message)
{
    if (Job *j = m_jobs.take(job))
        j->finish(ok, message);
    else
        m_early.insert(job, {ok, message});
}
