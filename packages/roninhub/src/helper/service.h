#pragma once
#include <QDBusConnection>
#include <QDBusContext>
#include <QDBusMessage>
#include <functional>
#include <QHash>
#include <QObject>
#include <QTimer>

#include "aptrunner.h"
#include "catalog.h"
#include "upgradeinfo.h"

struct HelperJob {
    bool finished = false;
    bool ok = false;
    QString message;
};

// org.roninos.Hub1 on the system bus: RoninHub's fixed apt actions.
class HubService : public QObject, protected QDBusContext
{
    Q_OBJECT
    Q_CLASSINFO("D-Bus Interface", "org.roninos.Hub1")
public:
    explicit HubService(QObject *parent = nullptr);
    // Root callers need no polkit check; tests that run as root turn this off.
    void setTrustRoot(bool trust) { m_trustRoot = trust; }

public slots:
    QString InstallDeb(const QString &name);
    QString RemoveDeb(const QString &name);
    QString InstallFile(const QString &path);  // a downloaded .deb; asks for the admin password
    QString InstallDriver(const QString &driver);  // "nvidia" or "nvidia-legacy"
    QString Refresh();
    QString DownloadUpgrades();
    // Deletes an apt source added by software from outside RoninOS (and its keyring when nothing
    // else owns it); asks for the admin password.
    QString RemoveSource(const QString &file);
    QList<UpgradeInfo> ListUpgrades();
    bool JobStatus(const QString &job, bool &ok, QString &message);

signals:
    void Progress(const QString &job, int percent, const QString &phase);
    void Finished(const QString &job, bool ok, const QString &message);

private:
    QString authorize(const QString &action, bool interactive, const std::function<QString()> &next);
    bool reject(const QString &error, const QString &message);
    QString startJob(const QStringList &args, AptMode mode, const QString &failure, std::function<void()> after = {},
                     std::function<void()> always = {}, std::function<bool(bool, const QString &)> verdict = {});
    uint callerUid();
    void loadCatalog();
    QString appName(const QString &package) const;
    void touch();

    AptRunner m_apt;
    Catalog m_catalog;
    QHash<QString, HelperJob> m_jobs;
    QString m_current;
    quint64 m_next = 1;
    QString m_upgradesStamp;
    QList<UpgradeInfo> m_upgrades;
    QTimer m_idle;
    bool m_trustRoot = true;
    struct Deferred {
        QDBusConnection bus;
        QDBusMessage call;
        bool answered;
    };
    Deferred *m_deferred = nullptr;  // set while answering a call that waited for polkit
};
