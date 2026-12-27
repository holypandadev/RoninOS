#pragma once
#include <QDBusConnection>
#include <QObject>
#include <memory>

#include "backends.h"
#include "disks.h"

// IDebs over D-Bus: RoninHub's root helper (org.roninos.Hub1) on the system bus.
class HelperClient : public QObject, public IDebs, public IDiskHelper
{
    Q_OBJECT
public:
    explicit HelperClient(QObject *parent = nullptr);
    explicit HelperClient(const QDBusConnection &bus, QObject *parent = nullptr);  // tests use a private bus
    QHash<QString, QString> installed() const override;
    Job *install(const QString &package, const QString &name) override;
    Job *remove(const QString &package, const QString &name) override;
    Job *refresh() override;
    QList<UpgradeInfo> upgrades(QString *error) override;
    Job *downloadUpgrades(const QStringList &packages) override;
    QList<UpgradeInfo> planUpgrades(const QStringList &packages, QString *error) override;
    QStringList stagedPackages() const override;
    bool staged() const override;
    bool systemBusy() const override;
    bool systemAvailable() const override;
    Job *restartToUpdate() override;
    Job *installFile(const QString &path, const QString &name) override;
    Job *installDriver(const QString &flavour) override;
    Job *setAutologin(bool on) override;
    QString candidate(const QString &package) const override;
    PackageSize packageSize(const QString &package, const std::atomic<bool> &stop) const override;
    QHash<QString, QStringList> installedFromFiles() const override;
    QHash<QString, QStringList> addedPrograms() const override;
    QSet<QString> installedByArch() const override;
    void setLongestWait(int ms) { m_longestWait = ms; }  // for tests
    QHash<QString, QStringList> records(const QString &kind) const;
    QList<SkippedSource> skippedSources() const override;
    qint64 listsFetchedAt() const override;
    QList<AptSource> externalSources() const override;
    Job *removeSource(const QString &file) override;
    Job *mountDisk(const QString &uuid) override;
    Job *unmountDisk(const QString &uuid) override;
    Job *setDiskAtStart(const QString &uuid, bool on) override;
    Job *setAppsDisk(const QString &uuid) override;

private slots:
    void onProgress(const QString &job, int percent, const QString &phase);
    void onFinished(const QString &job, bool ok, const QString &message);
    void onCancellable(const QString &job, bool can);

private:
    // Wait: with the helper busy (the timer's check, another person's install), waits and asks again
    enum class IfBusy { Refuse, Wait };
    Job *call(const QString &method, const QVariantList &args, IfBusy ifBusy = IfBusy::Refuse);
    void ask(Job *job, const QString &method, const QVariantList &args, qint64 waitUntil);
    void waitForTurn(Job *job, const QString &method, const QVariantList &args, qint64 waitUntil, std::shared_ptr<bool> stopped);
    void helperGone();
    void setCancellable(Job *job, const QString &id, bool can);
    QDBusConnection m_bus;
    int m_longestWait = 10 * 60 * 1000;   // for a busy helper; then it says that RoninHub is busy
    QHash<QString, Job *> m_jobs;
    QHash<QString, QPair<bool, QString>> m_early;  // Finished seen before the call's reply
    QSet<QString> m_earlyCancellable;              // and Cancellable
};
