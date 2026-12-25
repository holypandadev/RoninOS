#pragma once
#include <QList>
#include <QObject>

#include "addons.h"
#include "appentry.h"
#include "job.h"
#include "localfile.h"

struct IFlatpak;

// The architecture Flatpak installs for (x86_64 on RoninOS).
QString flatpakArch();
// The message the user sees when installing <name> fails with Flatpak's error text <error>.
QString flatpakFailureMessage(const QString &error, const QString &name);

struct InstalledFlatpak {
    QString id;       // app id
    QString ref;      // app/<id>/<arch>/<branch>
    QString remote;
    QString version;  // from the app's AppStream data
    bool user = false;  // in the user's own installation (apps installed from downloaded files)
    bool updatable = true;  // false: its remote has no URL (a bundle that didn't say where it comes from)
    QString disk;       // the Flatpak installation on another disk that holds it; empty: the main disk
    QString diskName;
    bool available = true;  // false: that disk isn't connected
    QStringList asks;       // updates(): permissions the newer version has and this one hasn't
    QString name;           // what the app calls itself, and the icon it brought: for one the store has no more
    QString icon;
};

// What a store app's own remote says of it, before it is installed.
struct StoreDetails {
    bool known = false;
    qint64 download = 0;      // with the platform it runs on, when this PC hasn't got it
    QStringList permissions;  // in plain words
};

// An installed app its maker or the store gave up on.
struct EndOfLife {
    QString id;
    QString reason;       // their own words; may be empty
    QString replacement;  // the app it continues as
    bool operator==(const EndOfLife &) const = default;
};

// Where new apps from the store go.
struct AppsTarget {
    QString disk;      // the Flatpak installation; empty: the main disk
    QString name;      // the disk's
    bool ready = true; // false: that disk isn't connected or mounted
};

// `roninhub --flatpak-disk <what> <installation> ...`: one action on another disk's installation, in
// a process of its own. libflatpak reads the list of installations once per process, so RoninHub
// itself doesn't know a disk chosen after it opened. Says how it goes on standard output.
int runFlatpakDiskWorker(const QStringList &args);

// Reading a downloaded .flatpak bundle (offline) or .flatpakref (asks its server for the app's
// permissions). knownRemoteUrls: the remotes already set up, so a new source can be pointed out.
FileInfo inspectFlatpakBundle(const QString &path, const QStringList &knownRemoteUrls);
FileInfo inspectFlatpakRef(const QString &path, const QStringList &knownRemoteUrls);

// Flatpak apps through libflatpak: the system installation (or one at $RONINHUB_FLATPAK_INSTALLATION
// in tests), plus the user's own installation ($RONINHUB_FLATPAK_USER_INSTALLATION in tests), where
// downloaded Flatpak files go. Long actions run on a worker thread.
class FlatpakBackend : public QObject
{
    Q_OBJECT
public:
    explicit FlatpakBackend(QObject *parent = nullptr);
    ~FlatpakBackend() override;

    QString installationPath() const;
    QList<InstalledFlatpak> installedApps() const;
    QString appVariable(const QString &appId, const QString &name) const;
    void setAppVariable(const QString &appId, const QString &name, const QString &value);
    QList<FlatpakAddon> addons(const InstalledFlatpak &app, bool games) const;
    // From the lists the remotes left on this PC, asking for them only when they aren't there.
    StoreDetails details(const QString &ref, const QString &remote) const;
    QList<EndOfLife> endOfLife() const;
    QList<InstalledFlatpak> updates() const;  // installed apps with a newer commit on their remote

    // name is used in messages ("Couldn't download Krita. ...").
    // disk: a Flatpak installation on another disk (AppsTarget); empty: the main one.
    Job *install(const QString &ref, const QString &remote, const QString &name, const QString &disk = {});
    Job *remove(const QString &ref, const QString &name);
    Job *updateAll();
    AppsTarget appsTarget() const;
    Job *update(const QString &ref, bool user, const QString &disk = {});  // one app; flatpak updates its runtime with it when needed
    Job *removeUnused();
    Job *refreshAppstream();
    Job *installBundle(const QString &path, const QString &name);
    Job *installRef(const QString &path, const QString &name);
    QStringList remoteUrls() const;  // of both installations

private:
    Job *onDisk(const QStringList &args, const QString &failure);
    struct Private;
    Private *d;
};
