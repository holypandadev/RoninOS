#pragma once
#include <QHash>
#include <QList>
#include <QString>

#include "flatpakbackend.h"
#include "job.h"
#include "upgradeinfo.h"

// What the Hub needs from Flatpak and from the RoninOS repo; real ones and test fakes implement these.
struct IFlatpak {
    virtual ~IFlatpak() = default;
    virtual QString installationPath() const = 0;
    virtual QList<InstalledFlatpak> installedApps() const = 0;
    virtual QList<InstalledFlatpak> updates() const = 0;
    virtual Job *install(const QString &ref, const QString &remote, const QString &name) = 0;
    virtual Job *remove(const QString &ref, const QString &name) = 0;
    virtual Job *updateAll() = 0;
    virtual Job *refreshAppstream() = 0;
};

struct IDebs {
    virtual ~IDebs() = default;
    virtual QHash<QString, QString> installed() const = 0;  // every installed package -> version
    virtual Job *install(const QString &package, const QString &name) = 0;
    virtual Job *remove(const QString &package, const QString &name) = 0;
    virtual Job *refresh() = 0;
    virtual QList<UpgradeInfo> upgrades() = 0;
    virtual Job *downloadUpgrades() = 0;
    virtual bool staged() const = 0;  // a downloaded batch waits for the next restart
};
