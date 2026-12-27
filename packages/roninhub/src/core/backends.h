#pragma once
#include <QHash>
#include <QList>
#include <QSet>
#include <QString>
#include <atomic>

#include "addons.h"
#include "firmware.h"
#include "flatpakbackend.h"
#include "aptsources.h"
#include "job.h"
#include "localfile.h"
#include "packagesize.h"
#include "upgradeinfo.h"

// What the Hub needs from Flatpak and from the RoninOS repo; real ones and test fakes implement these.
struct IFlatpak {
    virtual ~IFlatpak() = default;
    virtual QString installationPath() const = 0;
    virtual QList<InstalledFlatpak> installedApps() const = 0;
    virtual QList<InstalledFlatpak> updates() const = 0;
    // disk: the Flatpak installation on another disk (appsTarget().disk); empty: the main disk
    virtual Job *install(const QString &ref, const QString &remote, const QString &name, const QString &disk) = 0;
    virtual AppsTarget appsTarget() const { return {}; }  // where new apps go
    // The add-ons that work with an installed app, each in the version it needs. games: a game launcher,
    // which takes its runtime's too. Reads the remotes' lists, so it runs off the UI thread.
    virtual QList<FlatpakAddon> addons(const InstalledFlatpak &app, bool games) const { Q_UNUSED(app) Q_UNUSED(games) return {}; }
    // What the app's page says before installing it, and the installed apps nobody maintains any more.
    // Both read the remotes' lists, so they run off the UI thread.
    virtual StoreDetails details(const QString &ref, const QString &remote) const { Q_UNUSED(ref) Q_UNUSED(remote) return {}; }
    virtual QList<EndOfLife> endOfLife() const { return {}; }
    // One of an app's environment variables, in the person's own settings for it; an empty value takes it out.
    virtual QString appVariable(const QString &appId, const QString &name) const { Q_UNUSED(appId) Q_UNUSED(name) return {}; }
    virtual void setAppVariable(const QString &appId, const QString &name, const QString &value) { Q_UNUSED(appId) Q_UNUSED(name) Q_UNUSED(value) }
    virtual Job *remove(const QString &ref, const QString &name) = 0;
    virtual Job *updateAll() = 0;
    virtual Job *update(const QString &ref, bool user, const QString &disk) = 0;  // one app, in its own installation
    virtual Job *removeUnused() = 0;  // runtimes no installed app uses any more
    virtual Job *refreshAppstream() = 0;
    // Downloaded files, into the user's own installation (no password; a new remote is the user's only).
    virtual Job *installBundle(const QString &path, const QString &name) = 0;
    virtual Job *installRef(const QString &path, const QString &name) = 0;
};

struct IDebs {
    virtual ~IDebs() = default;
    virtual QHash<QString, QString> installed() const = 0;  // every installed package -> version
    virtual Job *install(const QString &package, const QString &name) = 0;
    virtual Job *remove(const QString &package, const QString &name) = 0;
    virtual Job *refresh() = 0;
    virtual QList<UpgradeInfo> upgrades(QString *error) = 0;  // error: set when the list could not be read
    // Downloads for the next restart: these updates and what they need, or (empty) the whole batch.
    virtual Job *downloadUpgrades(const QStringList &packages) = 0;
    // What installing only these updates takes, apt's answer; blocks, so never on the UI thread.
    // error: set, in plain words, when they can't be installed on their own.
    virtual QList<UpgradeInfo> planUpgrades(const QStringList &packages, QString *error) = 0;
    virtual bool staged() const = 0;  // a downloaded batch waits for the next restart
    // The system helper is running apt right now, for this program or another one.
    virtual bool systemBusy() const { return false; }
    // There is a system to look at: false with no system bus at all (a build or test container).
    virtual bool systemAvailable() const { return true; }
    virtual QStringList stagedPackages() const = 0;  // the packages in it
    virtual Job *installFile(const QString &path, const QString &name) = 0;  // a downloaded .deb; asks for the password
    // Packages installed that way, each with the apt source files it added (none: no updates).
    virtual QHash<QString, QStringList> installedFromFiles() const = 0;
    // Add-ons installed from an app's page (extrapackages.h) and what came with each: those can be removed.
    virtual QHash<QString, QStringList> addedPrograms() const { return {}; }
    virtual QSet<QString> installedByArch() const { return {}; }   // "vkbasalt", "vkbasalt:i386"
    virtual QList<SkippedSource> skippedSources() const = 0;  // left out of the last staged batch
    // when the system last fetched apt's lists (seconds since the epoch; 0: unknown)
    virtual qint64 listsFetchedAt() const { return 0; }
    virtual QList<AptSource> externalSources() const = 0;     // apt sources from outside RoninOS
    virtual Job *removeSource(const QString &file) = 0;       // asks for the password
    // A RoninOS graphics driver: "nvidia" (Turing and newer) or "nvidia-legacy" (Maxwell to Volta).
    virtual Job *installDriver(const QString &flavour) = 0;
    // greetd starts the caller's desktop at boot without asking for the password (or stops doing so).
    virtual Job *setAutologin(bool on) = 0;
    // Restarts the PC into installing the staged batch (systemd offline update); asks first.
    virtual Job *restartToUpdate() = 0;
    // The version apt would install; empty when no source has the package.
    virtual QString candidate(const QString &package) const = 0;
    // What installing it takes. Asks its maker's server or apt, so it runs off the UI thread; it ends soon once `stop` is set.
    virtual PackageSize packageSize(const QString &package, const std::atomic<bool> &stop) const { Q_UNUSED(package) Q_UNUSED(stop) return {}; }
};

// The PC itself: its graphics cards and whether Secure Boot is on.
struct IMachine {
    virtual ~IMachine() = default;
    virtual QString lspci() = 0;                  // `lspci -nnk`
    virtual QByteArray secureBootVariable() = 0;  // the SecureBoot EFI variable; empty when missing
    virtual QString nvidiaVersion() = 0;          // /sys/module/nvidia/version; empty when it isn't loaded
    // the package went in after this boot (dpkg's file list is newer than the boot): a driver's
    // module can't run before a restart. For every user, the installer's install too.
    virtual bool installedThisBoot(const QString &package) { Q_UNUSED(package); return false; }
};

struct InstalledAppImage {
    QString id;  // the slug: file stem in ~/Applications
    QString name, path, icon, version;
    bool updatable = false;  // carries update information RoninHub can use
};

// Downloaded files: reading them, and the AppImages added to the user's apps.
struct IFiles {
    virtual ~IFiles() = default;
    virtual FileInfo inspect(const QString &path) = 0;  // may be slow (network for a .flatpakref); runs off the UI thread
    virtual QList<InstalledAppImage> appImages() const = 0;
    virtual Job *addAppImage(const QString &path) = 0;
    virtual Job *removeAppImage(const QString &id) = 0;
    virtual QStringList appImageUpdates() = 0;  // ids with a newer version; asks the network
    virtual Job *updateAppImage(const QString &id) = 0;
    virtual void cancelChecks() = 0;  // appImageUpdates() stops soon; from any thread
};
