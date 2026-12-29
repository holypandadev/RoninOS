#pragma once
#include <QProcess>
#include <QSet>
#include <QDBusConnection>
#include <QDBusContext>
#include <QDBusMessage>
#include <functional>
#include <vector>
#include <sys/types.h>
#include <QHash>
#include <QObject>
#include <QTimer>

#include "aptrunner.h"
#include "diskjobs.h"
#include "catalog.h"
#include "upgradeinfo.h"
#include "vendorapps.h"
#include "extrapackages.h"

struct HelperJob {
    bool finished = false;
    bool ok = false;
    QString message;
    // who asked for it: its Progress and Finished go to that bus connection only
    QString bus;
    QString owner;
};

// org.roninos.Hub1 on the system bus: RoninHub's fixed apt actions.
// The caller's file permissions on this thread while it lives (see service.cpp).
class CallerFiles
{
public:
    explicit CallerFiles(uint uid);
    ~CallerFiles();
    CallerFiles(const CallerFiles &) = delete;
    CallerFiles &operator=(const CallerFiles &) = delete;
    bool ok() const { return m_ok; }

private:
    bool m_ok = false;
    bool m_changed = false;
    std::vector<gid_t> m_groups;   // the helper's own, put back after
};

class HubService : public QObject, protected QDBusContext
{
    Q_OBJECT
    Q_CLASSINFO("D-Bus Interface", "org.roninos.Hub1")
public:
    void startRepair();     // finishes what a power cut or a kill left half installed
    bool repairing() const;
    explicit HubService(QObject *parent = nullptr);
    void setExtraPackagesFile(const QString &file) { m_extraPackagesFile = file; }   // the tests'
    // Root callers need no polkit check; tests that run as root turn this off.
    void setTrustRoot(bool trust) { m_trustRoot = trust; }
    // Puts the helper on `bus` as the system has it: its calls, and no signal for everyone (each
    // job's Progress and Finished go only to whoever asked for it).
    bool exportOn(QDBusConnection &bus);
    // At shutdown (SIGTERM): `quit` runs once no apt work is running, so dpkg is never cut off halfway.
    void stopWhenIdle(std::function<void()> quit);

public slots:
    QString InstallDeb(const QString &name);
    QString RemoveDeb(const QString &name);
    QString InstallFile(const QString &path);  // a downloaded .deb; asks for the admin password
    QString InstallDriver(const QString &driver);  // "nvidia" or "nvidia-legacy"
    QString Refresh();
    // packages: the chosen updates (apt adds what they need); empty: the whole batch.
    QString DownloadUpgrades(const QStringList &packages);
    QString RestartToUpdate();  // the staged batch installs at this restart, with no desktop running
    // Deletes an apt source added by software from outside RoninOS (and its keyring when nothing
    // else owns it); asks for the admin password.
    QString RemoveSource(const QString &file);
    QList<UpgradeInfo> ListUpgrades();
    // What installing only these updates really takes: them and every package they need.
    QList<UpgradeInfo> PlanUpgrades(const QStringList &packages);
    // Log in without a password (greetd's initial_session for the caller), or stop doing so.
    QString SetAutologin(bool on);
    // Disks, by their file system's UUID; never one RoninOS uses (diskjobs.h).
    QString MountDisk(const QString &uuid);
    QString UnmountDisk(const QString &uuid);
    QString SetDiskAtStart(const QString &uuid, bool on);
    QString SetAppsDisk(const QString &uuid);  // where new apps install; empty: the main disk
    // Stops the caller's own install while it only downloads; false once it has begun to install, or for any other job.
    bool Cancel(const QString &job);
    bool JobStatus(const QString &job, bool &ok, QString &message);
    // Whether apt runs for some program right now; anyone may ask, with no password.
    bool Busy();

signals:
    void Progress(const QString &job, int percent, const QString &phase);
    void Finished(const QString &job, bool ok, const QString &message);
    void Cancellable(const QString &job, bool can);   // whether Cancel would stop it

private:
    QList<UpgradeInfo> upgrades(bool *ok);
    // false: rejected (the error is sent) because a name is not a package or apt can't do it alone.
    bool plan(const QStringList &packages, QList<UpgradeInfo> *out, QStringList *options = nullptr);
    QString authorize(const QString &action, bool interactive, const std::function<QString()> &next);
    bool allowThen(const QString &action, bool interactive, const std::function<QVariant()> &next, QVariant *now);
    bool reject(const QString &error, const QString &message);
    bool rejectUnknown(const QString &name);
    void runDriverStep(const QString &id, const QString &driver, const QList<QStringList> &steps, int step, bool puttingBack, bool canPutBack);
    void takeOutDriver(const QString &id, const QStringList &packages, bool built);
    void finishDriverJob(const QString &id, bool ok, const QString &message);
    void markDriverFailed(const QString &package, bool failed);
    QString m_driverJobPackage;   // the driver package the running driver job installs
    std::optional<ExtraPackage> extraPackageFor(const QString &name) const;
    QString installExtra(const ExtraPackage &extra);
    void installNamed(const QString &id, const QStringList &options, const QStringList &names, bool recommended, const QString &shown,
                      const std::function<void()> &after = {}, const QString &note = {});
    QString removeExtra(const ExtraPackage &extra);
    QString m_extraPackagesFile = QLatin1String(kExtraPackagesFile);
    QString startJob(const QStringList &args, AptMode mode, const QString &failure, std::function<void()> after = {},
                     std::function<void()> always = {}, std::function<bool(bool, const QString &)> verdict = {},
                     std::function<QString(const QString &)> failureFor = {});
    // A job of several apt runs: beginJob, runJob for each (`next` starts the following one, when it
    // went well), finishJob. startJob is the job of one run.
    QString beginJob();
    void runJob(const QString &id, const QStringList &args, AptMode mode, std::function<void(bool, const QString &)> done, const QString &dir = {});
    void finishJob(const QString &id, bool ok, const QString &message);
    void setCancellable(const QString &id, bool can);
    bool m_canCancel = false;   // the current job only downloads: nothing has changed yet
    bool m_cancelled = false;   // and its owner said to stop
    void installDownloaded(const QString &id, const QStringList &options, const QStringList &names, bool recommended, const QString &shown,
                           const std::function<void()> &after, const QString &note);
    void fetchVendorApp(const QString &id, const VendorApp &app, bool haveLists);
    // The maker's key as it publishes it now, kept if it signs its source; what was fetched to know it stays in vendorDir().
    void renewKey(const QString &id, const VendorApp &app, const std::function<void(bool)> &done);
    void renewKeys(const QString &id, const QList<VendorApp> &apps, bool any, const std::function<void(bool)> &done);
    QProcess *m_keyFetch = nullptr;
    void refreshLists(const QString &id, bool mayRenew);
    void installVendorApp(const QString &id, const VendorApp &app);
    void installPrepared(const QString &id, const struct DebFile &file, const QString &failure, bool partly = false);
    void completeFromItsSources(const QString &id, const QString &package, const QString &copy, const QStringList &sources, bool partly);
    // The part of the job's progress its current run fills.
    int m_progressFrom = 0, m_progressTo = 100;
    uint callerUid();
    QString diskJob(const QString &action, const std::function<DiskJobs::Result(uid_t, gid_t)> &work);
    bool m_diskBusy = false;   // one of them runs, on its own thread
    HelperJob newJob(bool finished = false, bool ok = false) const;   // owned by whoever is asking now
    void sendFinished(const QString &id);
    void toOwner(const HelperJob &job, const QString &signal, const QVariantList &args);
    void loadCatalog();
    QString appName(const QString &package) const;
    void touch();
    void checkStop();
    std::function<void()> m_stop;   // set by stopWhenIdle: run once apt is done
    QTimer m_stopCheck;

    AptRunner m_apt;
    QProcess *m_repair = nullptr;
    Catalog m_catalog;
    QHash<QString, HelperJob> m_jobs;
    QString m_current;
    bool m_currentDownloadOnly = false;   // the current job only downloads (startJob)
    quint64 m_next = 1;
    QString m_upgradesStamp;
    QList<UpgradeInfo> m_upgrades;
    QTimer m_idle{this};
    bool m_driverNotBuilt = false;  // the last driver change failed because DKMS built no module
    QSet<QString> m_driverBefore;   // the packages installed when the driver change started
    QSet<QString> m_driverBrings;   // what apt said the driver change's installs bring
    bool m_driverGone = false;      // a run of this change got a 404: its server no longer has a package the list names
    bool m_driverNoRoom = false;    // ...or found the disk full
    QStringList m_driverHeld;       // ...or couldn't be planned: these must stay at their version (apt-mark hold)
    int m_asking = 0;   // polkit checks still waiting (someone typing their password)
    bool m_trustRoot = true;
    struct Deferred {
        QDBusConnection bus;
        QDBusMessage call;
        bool answered;
    };
    Deferred *m_deferred = nullptr;  // set while answering a call that waited for polkit
};
